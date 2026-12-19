defmodule RevixWeb.PersonRegistrationControllerTest do
  use RevixWeb.ConnCase, async: true

  import Ecto.Query
  import Revix.PeopleFixtures
  import RevixWeb.AltchaHelpers

  alias Revix.People.Person
  alias Revix.People.PersonToken
  alias Revix.Repo

  describe "GET /people/register" do
    test "renders registration page", %{conn: conn} do
      conn = get(conn, ~p"/people/register")
      response = html_response(conn, 200)
      assert response =~ "Register"
      assert response =~ ~p"/people/signin"
      assert response =~ ~p"/people/register"
    end

    test "embeds a signed proof-of-work challenge and an absolute worker URL", %{conn: conn} do
      html = conn |> get(~p"/people/register") |> html_response(200) |> LazyHTML.from_document()
      [widget] = html |> LazyHTML.query("form altcha-widget[name=altcha]") |> Enum.to_list()

      challenge = widget |> LazyHTML.attribute("challengejson") |> hd() |> Jason.decode!()
      assert %{"algorithm" => "SHA-256", "salt" => _, "signature" => _} = challenge

      assert LazyHTML.attribute(widget, "workerurl") ==
               [RevixWeb.CanonicalRoutes.absolute_url("/assets/js/altcha_worker.js")]

      assert LazyHTML.attribute(widget, "auto") == ["onload"]

      strings = widget |> LazyHTML.attribute("strings") |> hd() |> Jason.decode!()

      assert strings |> Map.keys() |> Enum.sort() ==
               ~w(error expired label loading reload verificationRequired verified verifying waitAlert)

      assert widget
             |> LazyHTML.attribute("strings")
             |> hd()
             |> Jason.decode!()
             |> Map.fetch!("label") ==
               "I'm not a robot"
    end

    test "hides a honeypot field from people", %{conn: conn} do
      html = conn |> get(~p"/people/register") |> html_response(200) |> LazyHTML.from_document()

      assert [_] =
               html
               |> LazyHTML.query(
                 ~s([aria-hidden=true].sr-only input[name="person[website]"][tabindex="-1"][autocomplete=off])
               )
               |> Enum.to_list()
    end

    test "redirects if already logged in", %{conn: conn} do
      conn = conn |> log_in_person(person_fixture()) |> get(~p"/people/register")

      assert redirected_to(conn) == ~p"/"
    end
  end

  describe "POST /people/register" do
    @tag :capture_log
    test "creates account but does not sign in", %{conn: conn} do
      email = unique_person_email()

      conn =
        sign_up(conn, valid_person_attributes(email: email))

      refute get_session(conn, :person_token)
      assert redirected_to(conn) == ~p"/people/signin"

      assert sent_notice(conn) ==
               "A link is on its way to #{email}. Use it to confirm your account or sign in."
    end

    test "render errors for invalid data", %{conn: conn} do
      conn =
        sign_up(conn, %{"email" => "with spaces"})

      response = html_response(conn, 200)
      assert response =~ "Register"
      assert response =~ "must have the @ sign and no spaces"
    end
  end

  describe "POST /people/register bot checks" do
    defp people_with(email), do: Repo.aggregate(where(Person, email: ^email), :count)

    test "a filled honeypot looks like success but creates and sends nothing", %{conn: conn} do
      email = unique_person_email()

      conn = sign_up(conn, %{"email" => email, "website" => "https://spam.example"})

      assert redirected_to(conn) == ~p"/people/signin"
      assert sent_notice(conn) =~ "A link is on its way to #{email}."
      assert people_with(email) == 0
      refute_received {:email, _}
    end

    test "an empty honeypot, as browsers send it, signs up as usual", %{conn: conn} do
      email = unique_person_email()

      conn = sign_up(conn, %{"email" => email, "website" => ""})

      assert redirected_to(conn) == ~p"/people/signin"
      assert people_with(email) == 1
      assert_received {:email, %Swoosh.Email{to: [{_, ^email}]}}
    end

    test "ignores fields other than the email", %{conn: conn} do
      email = unique_person_email()
      sign_up(conn, %{"email" => email, "role" => "owner", "username" => "taken-over"})

      assert %Person{role: :user, username: username} = Repo.get_by!(Person, email: email)
      refute username == "taken-over"
    end

    test "a form without an email re-renders instead of crashing", %{conn: conn} do
      conn = sign_up(conn, %{})
      assert html_response(conn, 200) =~ "altcha-widget"
      refute_received {:email, _}
    end

    test "a missing proof of work re-renders the form and sends nothing", %{conn: conn} do
      email = unique_person_email()

      conn = post(conn, ~p"/people/register", %{"person" => %{"email" => email}})

      assert html_response(conn, 422) =~ ~s(value="#{email}")
      assert html_response(conn, 422) =~ "altcha-widget"
      assert conn.assigns.flash["error"] == "Couldn't verify you're not a bot. Please try again."
      assert people_with(email) == 0
      refute_received {:email, _}
    end

    test "a proof of work works only once", %{conn: conn} do
      payload = solved_payload()
      first = unique_person_email()
      second = unique_person_email()

      post(conn, ~p"/people/register", %{"person" => %{"email" => first}, "altcha" => payload})

      conn =
        post(conn, ~p"/people/register", %{"person" => %{"email" => second}, "altcha" => payload})

      assert conn.status == 422
      assert people_with(first) == 1
      assert people_with(second) == 0
    end

    test "a domain that can't receive mail gets an error and no account", %{conn: conn} do
      conn = sign_up(conn, %{"email" => "someone@nxdomain.test"})

      response = html_response(conn, 200)
      assert response =~ "This domain can&#39;t receive email. Check the address."
      assert response =~ ~s(value="someone@nxdomain.test")
      assert people_with("someone@nxdomain.test") == 0
      refute_received {:email, _}
    end
  end

  describe "POST /people/register with an email that is already registered" do
    defp login_tokens(person) do
      Repo.aggregate(where(PersonToken, person_id: ^person.id, context: "login"), :count)
    end

    defp register(conn, email), do: sign_up(conn, %{"email" => email})

    test "responds exactly as it does for a new email", %{conn: conn} do
      person = person_fixture()
      conn = register(conn, person.email)

      assert redirected_to(conn) == ~p"/people/signin"

      assert sent_notice(conn) ==
               "A link is on its way to #{person.email}. Use it to confirm your account or sign in."
    end

    test "emails the existing person a sign-in link instead", %{conn: conn} do
      person = person_fixture()
      before = login_tokens(person)

      register(conn, person.email)

      assert login_tokens(person) == before + 1
    end

    test "echoes the email as typed, not as stored", %{conn: conn} do
      person = person_fixture()
      typed = String.upcase(person.email)

      conn = register(conn, typed)

      assert sent_notice(conn) =~ "on its way to #{typed}."
      assert Repo.aggregate(where(Person, email: ^person.email), :count) == 1
    end
  end

  describe "POST /people/register rate limits" do
    test "stops sending email to one address after three requests", %{conn: conn} do
      person = person_fixture()
      before = Repo.aggregate(where(PersonToken, person_id: ^person.id, context: "login"), :count)

      for _ <- 1..3 do
        assert redirected_to(sign_up(conn, %{"email" => person.email}))
      end

      conn = sign_up(conn, %{"email" => person.email})

      assert html_response(conn, 429) =~ "Register"
      refute html_response(conn, 429) =~ "already been taken"
      assert html_response(conn, 429) =~ ~s(value="#{person.email}")
      assert conn.assigns.flash["error"] =~ "Too many"

      assert Repo.aggregate(where(PersonToken, person_id: ^person.id, context: "login"), :count) ==
               before + 3
    end

    test "shares the per-email count with magic-link sign-in requests", %{conn: conn} do
      person = person_fixture()

      for _ <- 1..3 do
        post(conn, ~p"/people/signin", %{"person" => %{"email" => person.email}})
      end

      conn = sign_up(conn, %{"email" => person.email})
      assert conn.status == 429
    end
  end

  defp sign_up(conn, person_params) do
    post(conn, ~p"/people/register", %{"person" => person_params, "altcha" => solved_payload()})
  end

  # The notice the sign-in page shows after the registration redirect.
  defp sent_notice(conn) do
    conn
    |> recycle()
    |> get(redirected_to(conn))
    |> html_response(200)
    |> LazyHTML.from_document()
    |> LazyHTML.query("#sign-in-link-sent p")
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end
end
