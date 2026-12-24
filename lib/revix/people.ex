defmodule Revix.People do
  @moduledoc """
  Local and remote people: accounts, sign-in tokens, roles, and email
  confirmation. Purging remote actors is `People.RemoteActors`.
  """

  import Ecto.Query, warn: false
  alias Revix.Ecto.LikePattern
  alias Revix.Ecto.Role
  alias Revix.Repo
  alias Revix.Workers.DeliverUpdateActorWorker

  alias Revix.People.{Person, PersonNotifier, PersonToken, Scope}

  ## Database getters

  @doc """
  Gets a person by email.

  ## Examples

      iex> get_person_by_email("foo@example.com")
      %Person{}

      iex> get_person_by_email("unknown@example.com")
      nil

  """
  def get_person_by_email(email) when is_binary(email) do
    Repo.get_by(Person, email: email)
  end

  @doc """
  Gets a person by email and password.

  ## Examples

      iex> get_person_by_email_and_password("foo@example.com", "correct_password")
      %Person{}

      iex> get_person_by_email_and_password("foo@example.com", "invalid_password")
      nil

  """
  def get_person_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    person = Repo.get_by(Person, email: email)
    if Person.valid_password?(person, password), do: person
  end

  @doc """
  Gets a single person.

  Raises `Ecto.NoResultsError` if the Person does not exist.

  ## Examples

      iex> get_person!(123)
      %Person{}

      iex> get_person!(456)
      ** (Ecto.NoResultsError)

  """
  def get_person!(id), do: Repo.get!(Person, id)

  def get_person(id) do
    person_ok_or_not_found(Repo.get(Person, id))
  rescue
    Ecto.Query.CastError -> {:error, :not_found}
  end

  def get_local_person(id) do
    person_ok_or_not_found(Repo.get_by(Person, id: id, origin: :local))
  rescue
    Ecto.Query.CastError -> {:error, :not_found}
  end

  @doc """
  Counts local people. Used for the NodeInfo `usage.users.total` figure.
  """
  def count_local_people do
    Person
    |> where([p], p.origin == :local)
    |> Repo.aggregate(:count)
  end

  @doc "The local person with `email`; remote people's placeholder emails never match."
  def get_local_person_by_email(email) when is_binary(email) do
    person_ok_or_not_found(Repo.get_by(Person, email: email, origin: :local))
  end

  def get_local_person_by_username(username) do
    person_ok_or_not_found(Repo.get_by(Person, username: username, origin: :local))
  end

  def get_local_person_by_uri(uri) do
    person_ok_or_not_found(Repo.get_by(Person, uri: uri, origin: :local))
  end

  def get_person_by_uri(uri) do
    person_ok_or_not_found(Repo.get_by(Person, uri: uri))
  end

  def get_people_by_uris(uris) when is_list(uris) do
    Person
    |> where([p], p.uri in ^uris)
    |> Repo.all()
    |> Map.new(&{&1.uri, &1})
  end

  defp person_ok_or_not_found(%Person{} = person), do: {:ok, person}

  defp person_ok_or_not_found(nil), do: {:error, :not_found}

  @doc """
  Searches for people by display name or URI, excluding a given URI.

  Returns up to 10 people whose display_name matches the query (case-insensitive),
  or whose URI starts with the query. The exclude_uri person is never returned,
  which is used to prevent a user from searching for themselves.
  """
  def search_people(query, exclude_uri) when is_binary(query) and is_binary(exclude_uri) do
    pattern = LikePattern.contains(query)

    Repo.all(
      from p in Person,
        where:
          p.uri != ^exclude_uri and
            (ilike(p.display_name, ^pattern) or ilike(p.uri, ^pattern) or
               ilike(p.username, ^pattern)),
        order_by: [asc: p.display_name],
        limit: 10
    )
  end

  # Backslash is Postgres's default LIKE escape, so it goes first.
  ## Person registration

  @doc """
  Registers a person.

  ## Examples

      iex> register_person(%{field: value})
      {:ok, %Person{}}

      iex> register_person(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def register_person(attrs, uri_fn, url_fn) do
    %Person{}
    |> Person.email_changeset(attrs, uri_fn: uri_fn, url_fn: url_fn)
    |> Repo.insert()
  end

  @doc """
  Signs up a person by email without revealing whether the email is taken.

  Returns `{:ok, person}` for a new account, `{:existing, person}` when the
  email already belongs to someone (so the caller can send them a sign-in link
  and respond as it would for a new account), or `{:error, changeset}` for any
  other problem.
  """
  def sign_up(attrs, uri_fn, url_fn) do
    attrs
    |> register_person(uri_fn, url_fn)
    |> existing_if_taken()
  end

  defp existing_if_taken(
         {:error,
          %Ecto.Changeset{errors: [email: {_msg, [validation: :unsafe_unique, fields: [:email]]}]} =
            changeset} = error
       ) do
    changeset
    |> Ecto.Changeset.get_field(:email)
    |> get_person_by_email()
    |> existing_or(error)
  end

  defp existing_if_taken(result), do: result

  # Remote actors carry a placeholder email nobody can receive; treat it as taken.
  defp existing_or(%Person{origin: :remote}, error), do: error
  defp existing_or(%Person{} = person, _error), do: {:existing, person}
  defp existing_or(nil, error), do: error

  ## Settings

  @doc """
  Checks whether the person is in sudo mode.

  The person is in sudo mode when the last authentication was done no further
  than 20 minutes ago. The limit can be given as second argument in minutes.
  """
  def sudo_mode?(person, minutes \\ -20)

  def sudo_mode?(%Person{authenticated_at: ts}, minutes) when is_struct(ts, DateTime) do
    DateTime.after?(ts, DateTime.utc_now() |> DateTime.add(minutes, :minute))
  end

  def sudo_mode?(_person, _minutes), do: false

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the person email.

  See `Revix.People.Person.email_changeset/3` for a list of supported options.

  ## Examples

      iex> change_person_email(person)
      %Ecto.Changeset{data: %Person{}}

  """
  def change_person_email(person, attrs \\ %{}, opts \\ []) do
    Person.email_changeset(person, attrs, opts)
  end

  @doc """
  Updates the person email using the given token.

  If the token matches, the person email is updated and the token is deleted.
  """
  def update_person_email(person, token) do
    context = "change:#{person.email}"

    Repo.transact(fn ->
      with {:ok, query} <- PersonToken.verify_change_email_token_query(token, context),
           %PersonToken{sent_to: email} <- Repo.one(query),
           {:ok, person} <- Repo.update(Person.email_changeset(person, %{email: email})),
           {_count, _result} <-
             Repo.delete_all(from(PersonToken, where: [person_id: ^person.id, context: ^context])) do
        {:ok, person}
      else
        _ -> {:error, :transaction_aborted}
      end
    end)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the person password.

  See `Revix.People.Person.password_changeset/3` for a list of supported options.

  ## Examples

      iex> change_person_password(person)
      %Ecto.Changeset{data: %Person{}}

  """
  def change_person_password(person, attrs \\ %{}, opts \\ []) do
    Person.password_changeset(person, attrs, opts)
  end

  @doc """
  Updates the person password.

  Returns a tuple with the updated person, as well as a list of expired tokens.

  ## Examples

      iex> update_person_password(person, %{password: ...})
      {:ok, {%Person{}, [...]}}

      iex> update_person_password(person, %{password: "too short"})
      {:error, %Ecto.Changeset{}}

  """
  def update_person_password(person, attrs) do
    person
    |> Person.password_changeset(attrs)
    |> update_person_and_delete_all_tokens()
  end

  ## Session

  @doc """
  Generates a session token.
  """
  def generate_person_session_token(person) do
    {token, person_token} = PersonToken.build_session_token(person)
    Repo.insert!(person_token)
    token
  end

  @doc """
  Gets the person with the given signed token.

  If the token is valid `{person, token_inserted_at}` is returned, otherwise `nil` is returned.
  """
  def get_person_by_session_token(token) do
    {:ok, query} = PersonToken.verify_session_token_query(token)
    Repo.one(query)
  end

  @doc """
  Gets the person with the given magic link token.
  """
  def get_person_by_magic_link_token(token) do
    with {:ok, query} <- PersonToken.verify_magic_link_token_query(token),
         {person, _token} <- Repo.one(query) do
      person
    else
      _ -> nil
    end
  end

  def change_person_display_name(person, attrs \\ %{}) do
    Person.display_name_changeset(person, attrs)
  end

  def update_person_display_name(person, attrs) do
    person
    |> Person.display_name_changeset(attrs)
    |> Repo.update()
  end

  def change_person_summary(person, attrs \\ %{}) do
    Person.summary_changeset(person, attrs)
  end

  @doc """
  Updates the person tagline (`summary`, with `summary_html` rendered from it).

  When the person is local, an `Update{Person}` activity is enqueued for
  delivery to their followers so the new tagline federates.
  """
  def update_person_summary(%Person{origin: :local} = person, attrs) do
    changeset = Person.summary_changeset(person, attrs)

    changeset
    |> Repo.update()
    |> tap_ok(&maybe_enqueue_deliver_update_actor(&1, changeset.changes))
  end

  def update_person_summary(person, attrs) do
    person
    |> Person.summary_changeset(attrs)
    |> Repo.update()
  end

  # Only a changed tagline federates; clearing it (`summary: nil`) is a change.
  defp maybe_enqueue_deliver_update_actor(person, %{summary: _}),
    do: enqueue_deliver_update_actor(person)

  defp maybe_enqueue_deliver_update_actor(_person, _changes), do: :ok

  defp enqueue_deliver_update_actor(person) do
    %{"person_id" => person.id}
    |> DeliverUpdateActorWorker.new()
    |> Oban.insert()
  end

  defp tap_ok({:ok, value} = result, fun) do
    fun.(value)
    result
  end

  defp tap_ok(result, _fun), do: result

  def change_person_avatar(person, attrs \\ %{}) do
    Person.avatar_changeset(person, attrs)
  end

  def update_person_avatar(person, attrs \\ %{}) do
    person
    |> Person.avatar_changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Logs the person in by magic link.

  There are three cases to consider:

  1. The person has already confirmed their email. They are logged in
     and the magic link is expired.

  2. The person has not confirmed their email and no password is set.
     In this case, the person gets confirmed, logged in, and all tokens -
     including session ones - are expired. In theory, no other tokens
     exist but we delete all of them for best security practices.

  3. The person has not confirmed their email but a password is set.
     This cannot happen in the default implementation but may be the
     source of security pitfalls. See the "Mixing magic link and password registration" section of
     `mix help phx.gen.auth`.
  """
  def login_person_by_magic_link(token) do
    token
    |> PersonToken.verify_magic_link_token_query()
    |> find_magic_link_person()
    |> login_magic_link_person()
  end

  @doc """
  Logs the person in by the six-digit code from their login email, like
  `login_person_by_magic_link/1`. Spaces in the code are ignored.
  """
  def login_person_by_code(email, code) when is_binary(email) and is_binary(code) do
    email
    |> get_person_by_email()
    |> login_code_token(String.replace(code, ~r/\s/, ""))
    |> login_magic_link_person()
  end

  def login_person_by_code(_email, _code), do: {:error, :not_found}

  defp login_code_token(%Person{} = person, code),
    do: person |> PersonToken.verify_login_code_query(code) |> Repo.one()

  defp login_code_token(nil, _code), do: nil

  defp find_magic_link_person({:ok, query}), do: Repo.one(query)
  defp find_magic_link_person(:error), do: nil

  # Prevent session fixation attacks by disallowing magic links for unconfirmed users with password
  defp login_magic_link_person({%Person{confirmed_at: nil, hashed_password: hash}, _token})
       when not is_nil(hash) do
    raise """
    magic link sign in is not allowed for unconfirmed users with a password set!

    This cannot happen with the default implementation, which indicates that you
    might have adapted the code to a different use case. Please make sure to read the
    "Mixing magic link and password registration" section of `mix help phx.gen.auth`.
    """
  end

  defp login_magic_link_person({%Person{confirmed_at: nil} = person, _token}) do
    person
    |> Person.confirm_changeset()
    |> update_person_and_delete_all_tokens()
    |> notify_registration()
  end

  defp login_magic_link_person({person, token}) do
    Repo.delete!(token)
    {:ok, {person, []}}
  end

  defp login_magic_link_person(nil), do: {:error, :not_found}

  @doc ~S"""
  Delivers the update email instructions to the given person.

  ## Examples

      iex> deliver_person_update_email_instructions(person, current_email, &url(~p"/people/settings/confirm/#{&1}"))
      {:ok, %{to: ..., body: ...}}

  """
  def deliver_person_update_email_instructions(
        %Person{} = person,
        current_email,
        update_email_url_fun,
        opts \\ []
      )
      when is_function(update_email_url_fun, 1) do
    {encoded_token, person_token} =
      PersonToken.build_email_token(person, "change:#{current_email}")

    Repo.insert!(person_token)

    PersonNotifier.deliver_update_email_instructions(
      person,
      update_email_url_fun.(encoded_token),
      opts
    )
  end

  @doc """
  Delivers the magic link login instructions to the given person.

  The email also carries a six-digit code for `login_person_by_code/2`.
  `opts` is forwarded to `PersonNotifier` (accepts `:endpoint` for subject
  branding and `:now`).
  """
  def deliver_login_instructions(%Person{} = person, magic_link_url_fun, opts \\ [])
      when is_function(magic_link_url_fun, 1) do
    {encoded_token, code, person_token} = PersonToken.build_login_token(person)
    Repo.insert!(person_token)

    PersonNotifier.deliver_login_instructions(
      person,
      magic_link_url_fun.(encoded_token),
      Keyword.put(opts, :code, code)
    )
  end

  @doc """
  Deletes the signed token with the given context.
  """
  def delete_person_session_token(token) do
    Repo.delete_all(from(PersonToken, where: [token: ^token, context: "session"]))
    :ok
  end

  ## Roles

  @doc """
  Sets the role for a person.

  Callable from `iex`:

      person = Revix.People.get_person_by_email("owner@example.com")
      Revix.People.set_person_role(person, :owner)

  """
  def set_person_role(%Person{} = person, role) when is_atom(role) do
    Repo.transact(fn ->
      current = Repo.one!(from p in Person, where: p.id == ^person.id, lock: "FOR UPDATE")

      with {:ok, updated} <- current |> Person.role_changeset(%{role: role}) |> Repo.update() do
        maybe_revoke_owner_tokens(current, updated)
        {:ok, updated}
      end
    end)
  end

  @doc """
  Sets another local person's role on an owner's behalf, returning
  `{:ok, {person, session_tokens}}` so the caller can close the person's open
  LiveViews. Owners can't change their own role. The actor's stored role is
  checked under a row lock, so two owners demoting each other can't both
  succeed and at least one owner always remains.
  """
  def change_role(%Scope{person: actor}, %Person{} = person, role) do
    cond do
      role not in Role.values() -> {:error, :invalid_role}
      person.origin != :local -> {:error, :remote_person}
      person.id == actor.id -> {:error, :self}
      true -> Repo.transact(fn -> change_role_locked(actor, person, role) end)
    end
  end

  # Locks both rows in id order, so concurrent changes can't deadlock or both
  # pass the owner check.
  defp change_role_locked(actor, person, role) do
    roles =
      Repo.all(
        from p in Person,
          where: p.id in ^[actor.id, person.id],
          order_by: p.id,
          lock: "FOR UPDATE",
          select: {p.id, p.role}
      )
      |> Map.new()

    role_as_owner(roles[actor.id], person, role)
  end

  defp role_as_owner(:owner, person, role) do
    with {:ok, updated} <- set_person_role(person, role) do
      {:ok, {updated, Repo.all_by(PersonToken, person_id: person.id, context: "session")}}
    end
  end

  defp role_as_owner(_actor_role, _person, _role), do: {:error, :forbidden}

  @doc "Local people, confirmed or not: owners, then contributors, then users, each by name."
  def list_local_people do
    Repo.all(
      from p in Person,
        where: p.origin == :local,
        order_by: [
          asc:
            fragment(
              "CASE ? WHEN 'owner' THEN 0 WHEN 'contributor' THEN 1 ELSE 2 END",
              p.role
            ),
          asc: fragment("lower(coalesce(?, ?, ?))", p.display_name, p.username, p.email),
          asc: p.inserted_at
        ]
    )
  end

  @doc """
  Remote people whose display name, username or URI contains `term`, most
  recently updated first. A blank term matches everyone. Option `:limit`
  (default 50).
  """
  def search_remote_people(term, opts \\ []) when is_binary(term) do
    Person
    |> where([p], p.origin == :remote)
    |> matching(String.trim(term))
    |> order_by([p], desc: p.updated_at)
    |> limit(^Keyword.get(opts, :limit, 50))
    |> Repo.all()
  end

  defp matching(query, ""), do: query

  defp matching(query, term) do
    pattern = LikePattern.contains(term)

    where(
      query,
      [p],
      ilike(p.display_name, ^pattern) or ilike(p.username, ^pattern) or ilike(p.uri, ^pattern)
    )
  end

  @doc """
  Confirms a local person's email on an owner's behalf. Unlike signing in by
  magic link, it keeps their tokens and sends no registration notice.
  """
  def confirm_person_email(%Person{origin: :remote}), do: {:error, :remote_person}

  def confirm_person_email(%Person{confirmed_at: nil} = person),
    do: person |> Person.confirm_changeset() |> Repo.update()

  def confirm_person_email(%Person{}), do: {:error, :already_confirmed}

  # Leaving the owner role revokes the person's owner-only API tokens.
  defp maybe_revoke_owner_tokens(%Person{role: :owner} = current, %Person{role: role})
       when role != :owner,
       do: Revix.ApiTokens.revoke_person_tokens(current.id)

  defp maybe_revoke_owner_tokens(_current, _updated), do: :ok

  ## Token helper

  # Fires an owner-facing notification when a person completes email verification.
  defp notify_registration({:ok, {%Person{} = person, _expired_tokens}} = result) do
    notifications().notify_registration(person)
    result
  end

  defp notify_registration(result), do: result

  defp notifications, do: Application.get_env(:revix, :notifications_impl, Revix.Notifications)

  defp update_person_and_delete_all_tokens(changeset) do
    Repo.transact(fn ->
      with {:ok, person} <- Repo.update(changeset) do
        tokens_to_expire = Repo.all_by(PersonToken, person_id: person.id)

        Repo.delete_all(
          from(t in PersonToken, where: t.id in ^Enum.map(tokens_to_expire, & &1.id))
        )

        Revix.AppAuth.revoke_person_grants(person.id)

        {:ok, {person, tokens_to_expire}}
      end
    end)
  end

  ## Purge workers

  def purge_unverified_local_people(grace_period_days)
      when is_integer(grace_period_days) and grace_period_days > 0 do
    cutoff = DateTime.add(DateTime.utc_now(), -grace_period_days * 86_400, :second)

    {count, _} =
      Person
      |> where([p], p.origin == :local)
      |> where([p], is_nil(p.confirmed_at))
      |> where([p], p.inserted_at < ^cutoff)
      |> Repo.delete_all()

    {:ok, count}
  end
end
