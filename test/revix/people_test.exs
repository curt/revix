defmodule Revix.PeopleTest do
  use Revix.DataCase

  alias Revix.People

  import Revix.PeopleFixtures
  alias Revix.People.{Person, PersonToken}

  describe "get_person_by_email/1" do
    test "does not return the person if the email does not exist" do
      refute People.get_person_by_email("unknown@example.com")
    end

    test "returns the person if the email exists" do
      %{id: id} = person = person_fixture()
      assert %Person{id: ^id} = People.get_person_by_email(person.email)
    end
  end

  describe "search_people/2" do
    defp named(display_name) do
      person = person_fixture()

      Repo.update_all(from(p in Person, where: p.id == ^person.id),
        set: [display_name: display_name, username: "u#{System.unique_integer([:positive])}"]
      )

      Repo.get!(Person, person.id)
    end

    defp names(query, exclude_uri \\ "https://nobody.example/people/0") do
      query |> People.search_people(exclude_uri) |> Enum.map(& &1.display_name) |> Enum.sort()
    end

    test "matches display names case-insensitively" do
      named("Alice Example")
      named("Bob Example")
      assert names("alice") == ["Alice Example"]
    end

    test "matches usernames" do
      person = named("Carol")
      assert Enum.map(People.search_people(person.username, "x"), & &1.id) == [person.id]
    end

    test "never returns the excluded person" do
      dave = named("Dave Unique")
      assert names("Dave Unique", dave.uri) == []
    end

    test "treats % in the query as a literal character" do
      named("50% off")
      named("500 club")
      assert names("50%") == ["50% off"]
    end

    test "treats _ in the query as a literal character" do
      named("snake_case")
      named("snakexcase")
      assert names("snake_case") == ["snake_case"]
    end

    test "treats a backslash in the query as a literal character" do
      named("back\\slash")
      named("backslash")
      assert names("k\\s") == ["back\\slash"]
    end
  end

  describe "get_person_by_email_and_password/2" do
    test "does not return the person if the email does not exist" do
      refute People.get_person_by_email_and_password("unknown@example.com", "hello world!")
    end

    test "does not return the person if the password is not valid" do
      person = person_fixture() |> set_password()
      refute People.get_person_by_email_and_password(person.email, "invalid")
    end

    test "returns the person if the email and password are valid" do
      %{id: id} = person = person_fixture() |> set_password()

      assert %Person{id: ^id} =
               People.get_person_by_email_and_password(person.email, valid_person_password())
    end
  end

  describe "get_person!/1" do
    test "raises if id is invalid" do
      assert_raise Ecto.NoResultsError, fn ->
        # out of bounds for random 64-bit value
        People.get_person!("zzzzzzzzzzz")
      end
    end

    test "returns the person with the given id" do
      %{id: id} = person = person_fixture()
      assert %Person{id: ^id} = People.get_person!(person.id)
    end
  end

  describe "get_person/1" do
    test "returns {:error, :not_found} if id does not exist" do
      assert People.get_person("zzzzzzzzzzz") == {:error, :not_found}
    end

    test "returns {:error, :not_found} if id is malformed" do
      assert People.get_person("not-valid-id") == {:error, :not_found}
    end

    test "returns {:ok, person} for a local person" do
      %{id: id} = person = person_fixture()
      assert {:ok, %Person{id: ^id}} = People.get_person(person.id)
    end
  end

  describe "count_local_people/0" do
    test "counts local people and excludes remotes" do
      person_fixture()
      person_fixture()

      {:ok, _remote} =
        Revix.Federation.Actors.upsert_remote_person(%{
          uri: "https://remote.example/users/x",
          url: "https://remote.example/users/x",
          username: "x"
        })

      assert People.count_local_people() == 2
    end
  end

  describe "sign_up/3" do
    setup do
      uri_fn = fn id -> "http://localhost:4000/people/#{id}" end
      url_fn = fn id, _username -> "http://localhost:4000/people/#{id}" end
      %{uri_fn: uri_fn, url_fn: url_fn}
    end

    test "registers a new email", %{uri_fn: uri_fn, url_fn: url_fn} do
      email = unique_person_email()
      assert {:ok, %Person{email: ^email}} = People.sign_up(%{"email" => email}, uri_fn, url_fn)
    end

    test "returns the existing person for a registered email", %{uri_fn: uri_fn, url_fn: url_fn} do
      %{id: id, email: email} = person_fixture()

      assert {:existing, %Person{id: ^id}} =
               People.sign_up(%{"email" => email}, uri_fn, url_fn)
    end

    test "matches a registered email regardless of case", %{uri_fn: uri_fn, url_fn: url_fn} do
      %{id: id, email: email} = person_fixture()

      assert {:existing, %Person{id: ^id}} =
               People.sign_up(%{"email" => String.upcase(email)}, uri_fn, url_fn)
    end

    test "does not treat a remote actor's placeholder email as an account", %{
      uri_fn: uri_fn,
      url_fn: url_fn
    } do
      {:ok, remote} =
        Revix.Federation.Actors.upsert_remote_person(%{
          uri: "https://remote.example.com/users/zed",
          username: "zed"
        })

      assert {:error, _changeset} = People.sign_up(%{"email" => remote.email}, uri_fn, url_fn)
    end

    test "returns other validation errors", %{uri_fn: uri_fn, url_fn: url_fn} do
      assert {:error, changeset} = People.sign_up(%{"email" => "not valid"}, uri_fn, url_fn)
      assert %{email: ["must have the @ sign and no spaces"]} = errors_on(changeset)
    end
  end

  describe "register_person/3" do
    setup do
      uri_fn = fn id -> "http://localhost:4000/people/#{id}" end
      url_fn = fn id, _username -> "http://localhost:4000/people/#{id}" end
      %{uri_fn: uri_fn, url_fn: url_fn}
    end

    test "requires email to be set", %{uri_fn: uri_fn, url_fn: url_fn} do
      {:error, changeset} = People.register_person(%{}, uri_fn, url_fn)

      assert %{email: ["can't be blank"]} = errors_on(changeset)
    end

    test "validates email when given", %{uri_fn: uri_fn, url_fn: url_fn} do
      {:error, changeset} = People.register_person(%{email: "not valid"}, uri_fn, url_fn)

      assert %{email: ["must have the @ sign and no spaces"]} = errors_on(changeset)
    end

    test "validates maximum values for email for security", %{uri_fn: uri_fn, url_fn: url_fn} do
      too_long = String.duplicate("db", 100)
      {:error, changeset} = People.register_person(%{email: too_long}, uri_fn, url_fn)
      assert "should be at most 160 character(s)" in errors_on(changeset).email
    end

    test "validates email uniqueness", %{uri_fn: uri_fn, url_fn: url_fn} do
      %{email: email} = person_fixture()
      {:error, changeset} = People.register_person(%{email: email}, uri_fn, url_fn)
      assert "has already been taken" in errors_on(changeset).email

      # Now try with the uppercased email too, to check that email case is ignored.
      {:error, changeset} = People.register_person(%{email: String.upcase(email)}, uri_fn, url_fn)
      assert "has already been taken" in errors_on(changeset).email
    end

    test "registers people without password", %{uri_fn: uri_fn, url_fn: url_fn} do
      email = unique_person_email()

      {:ok, person} =
        People.register_person(valid_person_attributes(email: email), uri_fn, url_fn)

      assert person.email == email
      assert is_nil(person.hashed_password)
      assert is_nil(person.confirmed_at)
      assert is_nil(person.password)
    end

    test "encrypts the private key at rest", %{uri_fn: uri_fn, url_fn: url_fn} do
      {:ok, person} =
        People.register_person(valid_person_attributes(), uri_fn, url_fn)

      # The schema field decrypts transparently — value is a PEM string
      assert String.starts_with?(person.private_key, "-----BEGIN RSA PRIVATE KEY-----") or
               String.starts_with?(person.private_key, "-----BEGIN PRIVATE KEY-----")

      # The raw DB column is binary ciphertext, not PEM text
      %{rows: [[raw]]} =
        Revix.Repo.query!("SELECT private_key FROM people WHERE id = $1", [person.id])

      refute is_nil(raw)
      refute String.starts_with?(raw, "-----")
    end

    test "private key round-trips through the database", %{uri_fn: uri_fn, url_fn: url_fn} do
      {:ok, person} =
        People.register_person(valid_person_attributes(), uri_fn, url_fn)

      reloaded = People.get_person!(person.id)
      assert reloaded.private_key == person.private_key
    end

    test "decrypts private key to known plaintext", %{uri_fn: uri_fn, url_fn: url_fn} do
      # A minimal RSA private key in PEM format used as a known sentinel value.
      # X509 emits PKCS#8 ("BEGIN PRIVATE KEY") format for RSA keys.
      known_pem = X509.PrivateKey.new_rsa(512) |> X509.PrivateKey.to_pem()

      {:ok, person} =
        People.register_person(valid_person_attributes(), uri_fn, url_fn)

      person
      |> Ecto.Changeset.change(%{private_key: known_pem})
      |> Revix.Repo.update!()

      reloaded = People.get_person!(person.id)
      assert reloaded.private_key == known_pem
    end
  end

  describe "sudo_mode?/2" do
    test "validates the authenticated_at time" do
      now = DateTime.utc_now()

      assert People.sudo_mode?(%Person{authenticated_at: DateTime.utc_now()})
      assert People.sudo_mode?(%Person{authenticated_at: DateTime.add(now, -19, :minute)})
      refute People.sudo_mode?(%Person{authenticated_at: DateTime.add(now, -21, :minute)})

      # minute override
      refute People.sudo_mode?(
               %Person{authenticated_at: DateTime.add(now, -11, :minute)},
               -10
             )

      # not authenticated
      refute People.sudo_mode?(%Person{})
    end
  end

  describe "change_person_email/3" do
    test "returns a person changeset" do
      assert %Ecto.Changeset{} = changeset = People.change_person_email(%Person{})
      assert changeset.required == [:email]
    end
  end

  describe "deliver_person_update_email_instructions/3" do
    setup do
      %{person: person_fixture()}
    end

    test "sends token through notification", %{person: person} do
      token =
        extract_person_token(fn url ->
          People.deliver_person_update_email_instructions(person, "current@example.com", url)
        end)

      {:ok, token} = Base.url_decode64(token, padding: false)
      assert person_token = Repo.get_by(PersonToken, token: :crypto.hash(:sha256, token))
      assert person_token.person_id == person.id
      assert person_token.sent_to == person.email
      assert person_token.context == "change:current@example.com"
    end
  end

  describe "update_person_email/2" do
    setup do
      person = unconfirmed_person_fixture()
      email = unique_person_email()

      token =
        extract_person_token(fn url ->
          People.deliver_person_update_email_instructions(
            %{person | email: email},
            person.email,
            url
          )
        end)

      %{person: person, token: token, email: email}
    end

    test "updates the email with a valid token", %{person: person, token: token, email: email} do
      assert {:ok, %{email: ^email}} = People.update_person_email(person, token)
      changed_person = Repo.get!(Person, person.id)
      assert changed_person.email != person.email
      assert changed_person.email == email
      refute Repo.get_by(PersonToken, person_id: person.id)
    end

    test "does not update email with invalid token", %{person: person} do
      assert People.update_person_email(person, "oops") ==
               {:error, :transaction_aborted}

      assert Repo.get!(Person, person.id).email == person.email
      assert Repo.get_by(PersonToken, person_id: person.id)
    end

    test "does not update email if person email changed", %{person: person, token: token} do
      assert People.update_person_email(%{person | email: "current@example.com"}, token) ==
               {:error, :transaction_aborted}

      assert Repo.get!(Person, person.id).email == person.email
      assert Repo.get_by(PersonToken, person_id: person.id)
    end

    test "does not update email if token expired", %{person: person, token: token} do
      {1, nil} = Repo.update_all(PersonToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])

      assert People.update_person_email(person, token) ==
               {:error, :transaction_aborted}

      assert Repo.get!(Person, person.id).email == person.email
      assert Repo.get_by(PersonToken, person_id: person.id)
    end
  end

  describe "change_person_password/3" do
    test "returns a person changeset" do
      assert %Ecto.Changeset{} = changeset = People.change_person_password(%Person{})
      assert changeset.required == [:password]
    end

    test "allows fields to be set" do
      changeset =
        People.change_person_password(
          %Person{},
          %{
            "password" => "NewValidPass123!"
          },
          hash_password: false
        )

      assert changeset.valid?
      assert get_change(changeset, :password) == "NewValidPass123!"
      assert is_nil(get_change(changeset, :hashed_password))
    end
  end

  describe "update_person_password/2" do
    setup do
      %{person: person_fixture()}
    end

    test "validates password", %{person: person} do
      {:error, changeset} =
        People.update_person_password(person, %{
          password: "not valid",
          password_confirmation: "another"
        })

      assert %{
               password: [
                 "at least one digit or punctuation character",
                 "at least one upper case character",
                 "should be at least 12 character(s)"
               ],
               password_confirmation: ["does not match password"]
             } = errors_on(changeset)
    end

    test "validates maximum values for password for security", %{person: person} do
      too_long = String.duplicate("db", 100)

      {:error, changeset} =
        People.update_person_password(person, %{password: too_long})

      assert "should be at most 72 character(s)" in errors_on(changeset).password
    end

    test "updates the password", %{person: person} do
      {:ok, {person, expired_tokens}} =
        People.update_person_password(person, %{
          password: "NewValidPass123!"
        })

      assert expired_tokens == []
      assert is_nil(person.password)
      assert People.get_person_by_email_and_password(person.email, "NewValidPass123!")
    end

    test "deletes all tokens for the given person", %{person: person} do
      _ = People.generate_person_session_token(person)

      {:ok, {_, _}} =
        People.update_person_password(person, %{
          password: "NewValidPass123!"
        })

      refute Repo.get_by(PersonToken, person_id: person.id)
    end
  end

  describe "generate_person_session_token/1" do
    setup do
      %{person: person_fixture()}
    end

    test "generates a token", %{person: person} do
      token = People.generate_person_session_token(person)
      assert person_token = Repo.get_by(PersonToken, token: token)
      assert person_token.context == "session"
      assert person_token.authenticated_at != nil

      # Creating the same token for another person should fail
      assert_raise Ecto.ConstraintError, fn ->
        Repo.insert!(%PersonToken{
          token: person_token.token,
          person_id: person_fixture().id,
          context: "session"
        })
      end
    end

    test "duplicates the authenticated_at of given person in new token", %{person: person} do
      person = %{person | authenticated_at: DateTime.add(DateTime.utc_now(:second), -3600)}
      token = People.generate_person_session_token(person)
      assert person_token = Repo.get_by(PersonToken, token: token)
      assert person_token.authenticated_at == person.authenticated_at
      assert DateTime.compare(person_token.inserted_at, person.authenticated_at) == :gt
    end
  end

  describe "get_person_by_session_token/1" do
    setup do
      person = person_fixture()
      token = People.generate_person_session_token(person)
      %{person: person, token: token}
    end

    test "returns person by token", %{person: person, token: token} do
      assert {session_person, token_inserted_at} = People.get_person_by_session_token(token)
      assert session_person.id == person.id
      assert session_person.authenticated_at != nil
      assert token_inserted_at != nil
    end

    test "does not return person for invalid token" do
      refute People.get_person_by_session_token("oops")
    end

    test "does not return person for expired token", %{token: token} do
      dt = ~N[2020-01-01 00:00:00]
      {1, nil} = Repo.update_all(PersonToken, set: [inserted_at: dt, authenticated_at: dt])
      refute People.get_person_by_session_token(token)
    end
  end

  describe "get_person_by_magic_link_token/1" do
    setup do
      person = person_fixture()
      {encoded_token, _hashed_token} = generate_person_magic_link_token(person)
      %{person: person, token: encoded_token}
    end

    test "returns person by token", %{person: person, token: token} do
      assert session_person = People.get_person_by_magic_link_token(token)
      assert session_person.id == person.id
    end

    test "does not return person for invalid token" do
      refute People.get_person_by_magic_link_token("oops")
    end

    test "does not return person for expired token", %{token: token} do
      {1, nil} = Repo.update_all(PersonToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])
      refute People.get_person_by_magic_link_token(token)
    end
  end

  describe "login_person_by_magic_link/1" do
    test "returns not found for a token that isn't base64" do
      assert {:error, :not_found} = People.login_person_by_magic_link("not*base64!")
    end

    test "confirms person and expires tokens" do
      person = unconfirmed_person_fixture()
      refute person.confirmed_at
      {encoded_token, hashed_token} = generate_person_magic_link_token(person)

      assert {:ok, {person, [%{token: ^hashed_token}]}} =
               People.login_person_by_magic_link(encoded_token)

      assert person.confirmed_at
    end

    test "returns person and (deleted) token for confirmed person" do
      person = person_fixture()
      assert person.confirmed_at
      {encoded_token, _hashed_token} = generate_person_magic_link_token(person)
      assert {:ok, {^person, []}} = People.login_person_by_magic_link(encoded_token)
      # one time use only
      assert {:error, :not_found} = People.login_person_by_magic_link(encoded_token)
    end

    test "raises when unconfirmed person has password set" do
      person = unconfirmed_person_fixture()
      {1, nil} = Repo.update_all(Person, set: [hashed_password: "hashed"])
      {encoded_token, _hashed_token} = generate_person_magic_link_token(person)

      assert_raise RuntimeError, ~r/magic link sign in is not allowed/, fn ->
        People.login_person_by_magic_link(encoded_token)
      end
    end
  end

  describe "delete_person_session_token/1" do
    test "deletes the token" do
      person = person_fixture()
      token = People.generate_person_session_token(person)
      assert People.delete_person_session_token(token) == :ok
      refute People.get_person_by_session_token(token)
    end
  end

  describe "deliver_login_instructions/2" do
    setup do
      %{person: unconfirmed_person_fixture()}
    end

    test "sends token through notification", %{person: person} do
      token =
        extract_person_token(fn url ->
          People.deliver_login_instructions(person, url)
        end)

      {:ok, token} = Base.url_decode64(token, padding: false)
      assert person_token = Repo.get_by(PersonToken, token: :crypto.hash(:sha256, token))
      assert person_token.person_id == person.id
      assert person_token.sent_to == person.email
      assert person_token.context == "login"
    end
  end

  describe "set_person_role/2" do
    setup do
      %{person: person_fixture()}
    end

    test "promotes a person to owner", %{person: person} do
      assert person.role == :user
      assert {:ok, updated} = People.set_person_role(person, :owner)
      assert updated.role == :owner
    end

    test "demotes a person back to user", %{person: person} do
      {:ok, owner} = People.set_person_role(person, :owner)
      assert {:ok, updated} = People.set_person_role(owner, :user)
      assert updated.role == :user
    end

    test "rejects invalid roles", %{person: person} do
      assert {:error, changeset} = People.set_person_role(person, :admin)
      assert %{role: ["is invalid"]} = errors_on(changeset)
    end
  end

  describe "list_local_people/0" do
    defp local_named(display_name, role) do
      person = person_fixture()

      Repo.update_all(from(p in Person, where: p.id == ^person.id),
        set: [display_name: display_name]
      )

      {:ok, person} = People.set_person_role(Repo.get!(Person, person.id), role)
      person
    end

    test "lists owners, then contributors, then users, each by name" do
      local_named("Zed", :user)
      local_named("Yan", :owner)
      local_named("Bea", :user)
      local_named("Xia", :contributor)
      local_named("Abe", :owner)
      remote_person!("https://remote.example/people/r1", "Aaron")

      assert Enum.map(People.list_local_people(), & &1.display_name) ==
               ["Abe", "Yan", "Xia", "Bea", "Zed"]
    end

    test "sorts people without a display name or username by email" do
      for email <- ["zed@example.com", "amy@example.com"], do: person_fixture(%{email: email})
      local_named("Mia", :user)

      assert Enum.map(People.list_local_people(), &(&1.display_name || &1.email)) ==
               ["amy@example.com", "Mia", "zed@example.com"]
    end

    test "includes unconfirmed people" do
      person = unconfirmed_person_fixture()
      assert Enum.map(People.list_local_people(), & &1.id) == [person.id]
    end
  end

  describe "search_remote_people/2" do
    test "matches display name, username or URI, case-insensitively, remote only" do
      by_name = remote_person!("https://a.example/people/1", "Grace Hopper", "gh")
      by_user = remote_person!("https://b.example/people/2", "Other", "hopperfan")
      by_uri = remote_person!("https://hopper.example/people/3", "Third", "t")
      remote_person!("https://c.example/people/4", "Nobody", "n")

      person_fixture()
      |> then(
        &Repo.update_all(from(p in Person, where: p.id == ^&1.id),
          set: [display_name: "Hopper Local"]
        )
      )

      ids = "HOPPER" |> People.search_remote_people() |> Enum.map(& &1.id) |> Enum.sort()
      assert ids == Enum.sort([by_name.id, by_user.id, by_uri.id])
    end

    test "treats LIKE wildcards literally" do
      hit = remote_person!("https://a.example/people/1", "100%_real")
      remote_person!("https://a.example/people/2", "1000 real")
      assert Enum.map(People.search_remote_people("0%_"), & &1.id) == [hit.id]
    end

    test "a blank term lists the most recently updated first, up to :limit" do
      old = remote_person!("https://a.example/people/1", "Old")
      new = remote_person!("https://a.example/people/2", "New")
      mid = remote_person!("https://a.example/people/3", "Mid")
      touch!(old, ~U[2026-01-01 00:00:00Z])
      touch!(mid, ~U[2026-02-01 00:00:00Z])
      touch!(new, ~U[2026-03-01 00:00:00Z])

      assert Enum.map(People.search_remote_people("  ", limit: 2), & &1.id) == [new.id, mid.id]
    end

    test "limits to 50 by default" do
      for i <- 1..51, do: remote_person!("https://a.example/people/#{i}", "P#{i}")
      assert length(People.search_remote_people("")) == 50
    end

    defp touch!(person, at) do
      Repo.update_all(from(p in Person, where: p.id == ^person.id), set: [updated_at: at])
    end
  end

  describe "confirm_person_email/1" do
    test "confirms an unconfirmed local person" do
      person = unconfirmed_person_fixture()
      assert {:ok, %Person{confirmed_at: %DateTime{}}} = People.confirm_person_email(person)
      assert Repo.get!(Person, person.id).confirmed_at
    end

    test "refuses an already confirmed person" do
      person = person_fixture()
      assert {:error, :already_confirmed} = People.confirm_person_email(person)
    end

    test "refuses a remote person" do
      person = remote_person!("https://a.example/people/1", "R")
      assert {:error, :remote_person} = People.confirm_person_email(person)
      refute Repo.get!(Person, person.id).confirmed_at
    end
  end

  describe "change_role/3" do
    setup do
      {:ok, owner} = People.set_person_role(person_fixture(), :owner)
      %{scope: Revix.People.Scope.for_person(owner), person: person_fixture()}
    end

    test "lets an owner change another local person's role", %{scope: scope, person: person} do
      assert {:ok, {%Person{role: :contributor}, []}} =
               People.change_role(scope, person, :contributor)

      assert Repo.get!(Person, person.id).role == :contributor
    end

    test "lets an owner demote another owner", %{scope: scope, person: person} do
      {:ok, other} = People.set_person_role(person, :owner)
      assert {:ok, {%Person{role: :user}, _tokens}} = People.change_role(scope, other, :user)
    end

    test "returns the person's session tokens so their sockets can be closed", %{
      scope: scope,
      person: person
    } do
      token = People.generate_person_session_token(person)
      People.generate_person_session_token(person_fixture())

      Repo.insert!(%PersonToken{
        token: "magic",
        context: "login",
        sent_to: person.email,
        person_id: person.id
      })

      assert {:ok, {_person, [%PersonToken{token: ^token, context: "session"}]}} =
               People.change_role(scope, person, :owner)
    end

    test "refuses a non-owner", %{person: person} do
      {:ok, contributor} = People.set_person_role(person_fixture(), :contributor)
      scope = Revix.People.Scope.for_person(contributor)
      assert {:error, :forbidden} = People.change_role(scope, person, :owner)
      assert Repo.get!(Person, person.id).role == :user
    end

    test "refuses an owner demoted since the scope was built", %{scope: scope, person: person} do
      {:ok, _} = People.set_person_role(person_fixture(), :owner)
      {:ok, _} = People.set_person_role(scope.person, :user)
      assert {:error, :forbidden} = People.change_role(scope, person, :owner)
      assert Repo.get!(Person, person.id).role == :user
    end

    test "refuses the owner's own role", %{scope: scope} do
      assert {:error, :self} = People.change_role(scope, scope.person, :user)
      assert Repo.get!(Person, scope.person.id).role == :owner
    end

    test "refuses a remote person", %{scope: scope} do
      remote = remote_person!("https://a.example/people/1", "R")
      assert {:error, :remote_person} = People.change_role(scope, remote, :owner)
      assert Repo.get!(Person, remote.id).role == :user
    end

    test "rejects an invalid role", %{scope: scope, person: person} do
      assert {:error, :invalid_role} = People.change_role(scope, person, :admin)
      assert Repo.get!(Person, person.id).role == :user
    end
  end

  defp remote_person!(uri, display_name, username \\ "someone") do
    {:ok, person} =
      Revix.Federation.Actors.upsert_remote_person(%{
        uri: uri,
        public_key: "fake-key",
        username: username,
        display_name: display_name
      })

    person
  end

  describe "inspect/2 for the Person module" do
    test "does not include password" do
      refute inspect(%Person{password: "123456"}) =~ "password: \"123456\""
    end
  end

  describe "update_person_summary/2" do
    setup do
      %{person: person_fixture()}
    end

    test "stores the Markdown source in summary and renders summary_html", %{person: person} do
      assert {:ok, updated} =
               People.update_person_summary(person, %{summary: "**Coffee** first."})

      assert updated.summary == "**Coffee** first."
      assert updated.summary_html =~ "<strong>Coffee</strong>"
      assert Repo.get!(Person, person.id).summary_html == updated.summary_html
    end

    test "sanitizes dangerous HTML in the Markdown source", %{person: person} do
      assert {:ok, updated} =
               People.update_person_summary(
                 person,
                 %{summary: "hi <script>alert(1)</script>"}
               )

      assert updated.summary_html
      refute updated.summary_html =~ "<script>"
    end

    test "keeps summary and summary_html when attrs omit summary", %{person: person} do
      {:ok, updated} = People.update_person_summary(person, %{summary: "Coffee first."})
      assert {:ok, kept} = People.update_person_summary(updated, %{})
      assert kept.summary == "Coffee first."
      assert kept.summary_html == updated.summary_html
      assert Repo.get!(Person, person.id).summary_html == updated.summary_html
    end

    test "clears summary and summary_html with an empty string", %{person: person} do
      {:ok, updated} = People.update_person_summary(person, %{summary: "Coffee first."})
      assert {:ok, cleared} = People.update_person_summary(updated, %{summary: ""})
      assert is_nil(cleared.summary)
      assert is_nil(cleared.summary_html)
    end

    test "rejects a summary longer than the configured maximum", %{person: person} do
      max = Application.get_env(:revix, :person)[:summary_max_length]

      assert {:error, changeset} =
               People.update_person_summary(person, %{summary: String.duplicate("a", max + 1)})

      assert %{summary: [msg]} = errors_on(changeset)
      assert msg =~ "should be at most #{max} character(s)"
    end

    test "enqueues a DeliverUpdateActorWorker for a local person", %{person: person} do
      assert {:ok, _} = People.update_person_summary(person, %{summary: "Coffee first."})

      assert_enqueued(
        worker: Revix.Workers.DeliverUpdateActorWorker,
        args: %{"person_id" => person.id}
      )
    end

    test "does not enqueue a delivery when the tagline is saved unchanged", %{person: person} do
      {:ok, person} = People.update_person_summary(person, %{summary: "Coffee first."})
      assert {:ok, _} = People.update_person_summary(person, %{summary: "Coffee first."})

      assert [_only_the_first] = all_enqueued(worker: Revix.Workers.DeliverUpdateActorWorker)
    end

    test "does not enqueue a delivery when attrs omit summary", %{person: person} do
      assert {:ok, _} = People.update_person_summary(person, %{})

      refute_enqueued(worker: Revix.Workers.DeliverUpdateActorWorker)
    end

    test "enqueues a delivery when the tagline is cleared", %{person: person} do
      {:ok, person} = People.update_person_summary(person, %{summary: "Coffee first."})
      assert {:ok, _} = People.update_person_summary(person, %{summary: ""})

      assert [_set, _cleared] = all_enqueued(worker: Revix.Workers.DeliverUpdateActorWorker)
    end

    test "does not enqueue a delivery when the changeset is invalid", %{person: person} do
      max = Application.get_env(:revix, :person)[:summary_max_length]

      assert {:error, _} =
               People.update_person_summary(person, %{summary: String.duplicate("a", max + 1)})

      refute_enqueued(worker: Revix.Workers.DeliverUpdateActorWorker)
    end
  end

  describe "upsert_remote_person/1" do
    test "creates the remote person with notification_schedule :none" do
      assert {:ok, person} =
               Revix.Federation.Actors.upsert_remote_person(%{
                 uri: "https://remote.example.com/users/bob",
                 public_key: "fake-key",
                 username: "bob",
                 display_name: "Bob"
               })

      assert person.origin == :remote
      assert person.notification_schedule == :none
    end

    test "does not fetch a remote avatar from a private address" do
      Req.Test.stub(:federation, fn _conn -> flunk("avatar request should not be sent") end)

      assert {:ok, person} =
               Revix.Federation.Actors.upsert_remote_person(%{
                 uri: "https://remote.example.com/users/dave",
                 public_key: "fake-key",
                 username: "dave",
                 display_name: "Dave",
                 icon_url: "https://127.0.0.1/avatar.png"
               })

      assert is_nil(person.avatar)
    end

    test "fetches the remote avatar without asking for a compressed response" do
      test_pid = self()

      Req.Test.stub(:federation, fn conn ->
        send(test_pid, {:avatar_request, Plug.Conn.get_req_header(conn, "accept-encoding")})
        Plug.Conn.send_resp(conn, 404, "not found")
      end)

      icon_url = "https://remote.example.com/users/carol/avatar.png"

      assert {:ok, person} =
               Revix.Federation.Actors.upsert_remote_person(%{
                 uri: "https://remote.example.com/users/carol",
                 public_key: "fake-key",
                 username: "carol",
                 display_name: "Carol",
                 icon_url: icon_url
               })

      assert {:error, {:http_status, 404}} =
               Revix.Federation.Actors.store_remote_avatar(person, icon_url)

      assert_received {:avatar_request, []}
    end
  end

  describe "delete_remote_person/1" do
    @remote_uri "https://remote.example.com/users/alice"

    defp insert_remote_person do
      {:ok, person} =
        Revix.Federation.Actors.upsert_remote_person(%{
          uri: @remote_uri,
          public_key: "fake-key",
          username: "alice",
          display_name: "Alice"
        })

      person
    end

    test "deletes the person record and returns :ok" do
      person = insert_remote_person()

      assert :ok = People.delete_remote_person(person)
      assert is_nil(Revix.Repo.get_by(Person, uri: @remote_uri))
    end

    test "cascades to entries authored by the person" do
      person = insert_remote_person()

      {:ok, entry} =
        Revix.Entries.Inbound.create_inbound_note(%{
          uri: "#{@remote_uri}/notes/1",
          url: "#{@remote_uri}/notes/1",
          author_uri: @remote_uri,
          content_html: "<p>Hi</p>",
          published_at_utc: ~U[2026-05-14 10:00:00Z]
        })

      assert :ok = People.delete_remote_person(person)
      assert is_nil(Revix.Repo.get_by(Revix.Entries.Entry, id: entry.id))
    end

    test "cascades to likes authored by the person" do
      person = insert_remote_person()

      Revix.Likes.upsert_inbound_like(%{
        author_uri: @remote_uri,
        object_uri: "https://example.com/entries/abc",
        like_uri: "#{@remote_uri}/likes/1"
      })

      assert :ok = People.delete_remote_person(person)
      refute Revix.Repo.exists?(from l in Revix.Likes.Like, where: l.author_uri == ^@remote_uri)
    end

    test "cascades to follows where person is follower" do
      person = insert_remote_person()

      Revix.Follows.upsert_inbound_follow(%{
        uri: "#{@remote_uri}/follows/1",
        follower_uri: @remote_uri,
        following_uri: "https://local.example.com/people/1"
      })

      assert :ok = People.delete_remote_person(person)

      refute Revix.Repo.exists?(
               from f in Revix.Follows.Follow, where: f.follower_uri == ^@remote_uri
             )
    end

    test "cascades to follows where person is being followed" do
      person = insert_remote_person()
      local = person_fixture()

      Revix.Follows.upsert_inbound_follow(%{
        uri: "#{local.uri}/follows/1",
        follower_uri: local.uri,
        following_uri: @remote_uri
      })

      assert :ok = People.delete_remote_person(person)

      refute Revix.Repo.exists?(
               from f in Revix.Follows.Follow, where: f.following_uri == ^@remote_uri
             )
    end

    test "cascades to entry_people rows for the person" do
      person = insert_remote_person()
      local = person_fixture()
      checkin = Revix.EntriesFixtures.checkin_fixture(%{author_uri: local.uri})

      Revix.Repo.insert!(%Revix.EntryPeople.EntryPerson{
        id: Revix.Ecto.Base58Id.autogenerate(),
        entry_uri: checkin.uri,
        person_uri: @remote_uri,
        type: :companion,
        origin: :remote
      })

      assert :ok = People.delete_remote_person(person)

      refute Revix.Repo.exists?(
               from ep in Revix.EntryPeople.EntryPerson, where: ep.person_uri == ^@remote_uri
             )
    end

    test "returns {:error, :local_person} for a local person" do
      local = person_fixture()
      assert {:error, :local_person} = People.delete_remote_person(local)
      assert Revix.Repo.get_by(Person, id: local.id)
    end
  end

  describe "remote_actor_uris/1" do
    test "returns the remote actor URIs that contain the term, from every source" do
      {:ok, _} =
        Revix.Federation.Actors.upsert_remote_person(%{
          uri: "https://Blocked.test/users/p",
          public_key: "k",
          username: "p"
        })

      Revix.Likes.upsert_inbound_like(%{
        author_uri: "https://a.blocked.test/users/l",
        object_uri: "https://example.com/entries/abc",
        like_uri: "https://a.blocked.test/likes/1"
      })

      Revix.Likes.upsert_inbound_like(%{
        author_uri: "https://ok.test/users/l",
        object_uri: "https://example.com/entries/abc",
        like_uri: "https://ok.test/likes/1"
      })

      assert Enum.sort(People.remote_actor_uris("blocked.test")) ==
               ["https://Blocked.test/users/p", "https://a.blocked.test/users/l"]
    end

    test "treats LIKE wildcards in the term literally" do
      Revix.Likes.upsert_inbound_like(%{
        author_uri: "https://ok.test/users/l",
        object_uri: "https://example.com/entries/abc",
        like_uri: "https://ok.test/likes/1"
      })

      assert People.remote_actor_uris("%") == []
      assert People.remote_actor_uris("ok_test") == []
    end
  end

  describe "purge_remote_actor/1" do
    @purge_uri "https://blocked.test/users/eve"

    defp remote_note(uri, n, attrs \\ %{}) do
      {:ok, entry} =
        Revix.Entries.Inbound.create_inbound_note(
          Map.merge(
            %{
              uri: "#{uri}/notes/#{n}",
              url: "#{uri}/notes/#{n}",
              author_uri: uri,
              content_html: "<p>Hi</p>",
              published_at_utc: ~U[2026-05-14 10:00:00Z]
            },
            attrs
          )
        )

      entry
    end

    test "purges an actor's data even when no person record exists" do
      entry = remote_note(@purge_uri, 1)

      Revix.Likes.upsert_inbound_like(%{
        author_uri: @purge_uri,
        object_uri: "https://example.com/entries/abc",
        like_uri: "#{@purge_uri}/likes/1"
      })

      assert :ok = People.purge_remote_actor(@purge_uri)
      refute Revix.Repo.get(Revix.Entries.Entry, entry.id)
      refute Revix.Repo.exists?(from l in Revix.Likes.Like, where: l.author_uri == ^@purge_uri)
    end

    test "deletes the person record when there is one" do
      {:ok, _} =
        Revix.Federation.Actors.upsert_remote_person(%{
          uri: @purge_uri,
          public_key: "fake-key",
          username: "eve",
          display_name: "Eve"
        })

      assert :ok = People.purge_remote_actor(@purge_uri)
      assert is_nil(Revix.Repo.get_by(Person, uri: @purge_uri))
    end

    test "deletes the images the actor sent" do
      entry = remote_note(@purge_uri, 1)
      image = Revix.MediaFixtures.image_fixture(%{author_uri: @purge_uri})

      Revix.MediaFixtures.entry_image_fixture(%{
        entry_id: entry.id,
        image_id: image.id,
        position: 0
      })

      other = Revix.MediaFixtures.image_fixture(%{author_uri: "https://ok.test/users/a"})

      assert :ok = People.purge_remote_actor(@purge_uri)
      refute Revix.Repo.get(Revix.Media.Image, image.id)
      assert Revix.Repo.get(Revix.Media.Image, other.id)
    end

    test "tells open conversations that each purged note is gone" do
      context = "https://example.com/contexts/1"
      entry = remote_note(@purge_uri, 1, %{context: context})
      Revix.Entries.subscribe_to_context(context)

      assert :ok = People.purge_remote_actor(@purge_uri)
      entry_id = entry.id
      assert_receive {:note_deleted, ^entry_id}
    end

    test "leaves other actors' data alone" do
      kept = remote_note("https://ok.test/users/a", 1)

      assert :ok = People.purge_remote_actor(@purge_uri)
      assert Revix.Repo.get(Revix.Entries.Entry, kept.id)
    end

    test "refuses a local person" do
      local = person_fixture()
      assert {:error, :local_person} = People.purge_remote_actor(local.uri)
      assert Revix.Repo.get_by(Person, id: local.id)
    end
  end

  describe "get_or_fetch_person_by_uri/2" do
    import Revix.FederationFixtures

    test "returns the local person without an HTTP fetch" do
      local = person_fixture()

      Req.Test.stub(:federation, fn _conn -> raise "unexpected federation HTTP call" end)

      assert {:ok, person} = Revix.Federation.Actors.get_or_fetch_person_by_uri(local.uri)
      assert person.id == local.id
    end

    test "fetches and stores a new remote person on cache miss" do
      uri = remote_actor_uri()
      stub_actor(uri)

      assert {:ok, person} = Revix.Federation.Actors.get_or_fetch_person_by_uri(uri)
      assert person.uri == uri
      assert person.origin == :remote
      assert person.notification_schedule == :none
    end

    test "uses the actor document's own id when it matches the fetch origin" do
      profile_url = "https://remote.example.com/@alice"
      canonical_uri = remote_actor_uri()
      stub_actor(profile_url, %{"id" => canonical_uri})

      assert {:ok, person} = Revix.Federation.Actors.get_or_fetch_person_by_uri(profile_url)
      assert person.uri == canonical_uri
    end

    test "rejects an actor document whose id is a different origin" do
      profile_url = "https://remote.example.com/@alice"
      stub_actor(profile_url, %{"id" => "https://evil.example.com/users/alice"})

      assert {:error, :actor_id_origin_mismatch} =
               Revix.Federation.Actors.get_or_fetch_person_by_uri(profile_url)

      refute Revix.Repo.get_by(Person, uri: "https://evil.example.com/users/alice")
    end

    test "returns the cached person without refetching when not stale" do
      uri = remote_actor_uri()
      stub_actor(uri)
      {:ok, cached} = Revix.Federation.Actors.get_or_fetch_person_by_uri(uri)

      Req.Test.stub(:federation, fn _conn -> raise "unexpected federation HTTP call" end)

      assert {:ok, person} = Revix.Federation.Actors.get_or_fetch_person_by_uri(uri)
      assert person.id == cached.id
    end

    test "force_refresh: true refetches even when not stale" do
      uri = remote_actor_uri()
      stub_actor(uri)
      {:ok, _cached} = Revix.Federation.Actors.get_or_fetch_person_by_uri(uri)

      stub_actor(uri, %{"name" => "Alice Updated"})

      assert {:ok, person} =
               Revix.Federation.Actors.get_or_fetch_person_by_uri(uri, force_refresh: true)

      assert person.display_name == "Alice Updated"
    end
  end
end
