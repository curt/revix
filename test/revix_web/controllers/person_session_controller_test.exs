defmodule RevixWeb.PersonSessionControllerTest do
  use RevixWeb.ConnCase, async: true

  import Ecto.Query

  import Revix.PeopleFixtures
  alias Revix.People

  setup do
    %{unconfirmed_person: unconfirmed_person_fixture(), person: person_fixture()}
  end

  test "titles the page in the request's language", %{conn: conn} do
    title =
      conn
      |> get("/fr/people/signin")
      |> html_response(200)
      |> LazyHTML.from_document()
      |> LazyHTML.query("title")
      |> LazyHTML.text()

    assert title =~ "Se connecter ·"
  end

  describe "sign-in password reveal" do
    test "the password field can be revealed", %{conn: conn} do
      doc = conn |> get(~p"/people/signin") |> html_response(200) |> LazyHTML.from_document()

      [input_id] =
        doc |> LazyHTML.query(~s(#login_form input[type="password"])) |> LazyHTML.attribute("id")

      button = LazyHTML.query(doc, ~s(button[data-password-reveal][aria-controls="#{input_id}"]))

      assert button |> LazyHTML.query("[data-password-reveal-label]") |> LazyHTML.text() ==
               "Show password"

      assert LazyHTML.attribute(button, "type") == ["button"]
    end
  end

  describe "GET /people/signin" do
    test "renders login page", %{conn: conn} do
      conn = get(conn, ~p"/people/signin")
      response = html_response(conn, 200)
      assert response =~ "Sign in"
      assert response =~ ~p"/people/register"
      assert response =~ "Email me a sign-in link"
    end

    test "renders login page with email filled in (sudo mode)", %{conn: conn, person: person} do
      html =
        conn
        |> log_in_person(person)
        |> get(~p"/people/signin")
        |> html_response(200)

      assert html =~ "You need to reauthenticate"
      refute html =~ "Register"
      assert html =~ "Email me a sign-in link"

      assert html =~
               ~s(<input type="email" name="person[email]" id="login_form_email" value="#{person.email}")
    end

    test "renders login page (email + password)", %{conn: conn} do
      conn = get(conn, ~p"/people/signin?mode=password")
      response = html_response(conn, 200)
      assert response =~ "Sign in"
      assert response =~ ~p"/people/register"
      assert response =~ "Email me a sign-in link"
    end
  end

  describe "GET /people/signin form" do
    test "asks for the email once, in a field password managers recognize", %{conn: conn} do
      doc = conn |> get(~p"/people/signin") |> html_response(200) |> LazyHTML.from_document()

      assert doc |> LazyHTML.query("main input[type=email]") |> LazyHTML.attribute("autocomplete") ==
               ["username"]

      assert doc
             |> LazyHTML.query("#login_form input[type=password]")
             |> LazyHTML.attribute("autocomplete") ==
               ["current-password"]

      assert doc
             |> LazyHTML.query("#login_form button[name='person[via]'][value=magic_link]")
             |> LazyHTML.text() =~ "Email me a sign-in link"
    end

    test "Enter submits with a password button, so a typed password signs in", %{conn: conn} do
      doc = conn |> get(~p"/people/signin") |> html_response(200) |> LazyHTML.from_document()
      [first | _] = doc |> LazyHTML.query("#login_form button") |> LazyHTML.attribute("name")

      assert first == "person[remember_me]"
    end
  end

  describe "GET /people/signin remembers where to return" do
    defp return_to_after(conn) do
      conn |> get(~p"/people/signin") |> get_session(:person_return_to)
    end

    test "stores a local return_to path", %{conn: conn} do
      conn = get(conn, ~p"/people/signin?return_to=/checkins/abc/cafe")
      assert get_session(conn, :person_return_to) == "/checkins/abc/cafe"
    end

    test "keeps the query string of the return path", %{conn: conn} do
      conn = get(conn, ~p"/people/signin?#{[return_to: "/places?near=1"]}")
      assert get_session(conn, :person_return_to) == "/places?near=1"
    end

    for unsafe <- [
          "//evil.example/x",
          "https://evil.example/x",
          "/\\evil.example/x",
          "/\t/evil.example",
          "/\n/evil.example",
          "javascript:alert(1)",
          "checkins/abc",
          ""
        ] do
      test "ignores a return_to that isn't a plain local path: #{inspect(unsafe)}", %{conn: conn} do
        conn = get(conn, ~p"/people/signin?#{[return_to: unquote(unsafe)]}")
        assert get_session(conn, :person_return_to) == nil
      end
    end

    test "an explicit return_to replaces one already in the session", %{conn: conn} do
      conn =
        conn
        |> init_test_session(person_return_to: "/old")
        |> get(~p"/people/signin?return_to=/new")

      assert get_session(conn, :person_return_to) == "/new"
    end

    test "a stale return path doesn't stop a fresh Referer being used", %{conn: conn} do
      conn =
        conn
        |> init_test_session(
          person_return_to: "/checkins/old",
          person_return_to_at: System.system_time(:second) - 3600
        )
        |> put_req_header("referer", RevixWeb.Endpoint.url() <> "/checkins/new-place")

      assert return_to_after(conn) == "/checkins/new-place"
    end

    test "falls back to a same-site Referer", %{conn: conn} do
      conn = put_req_header(conn, "referer", RevixWeb.Endpoint.url() <> "/checkins/abc?x=1")
      assert return_to_after(conn) == "/checkins/abc?x=1"
    end

    test "ignores a Referer from another site", %{conn: conn} do
      conn = put_req_header(conn, "referer", "https://evil.example/checkins/abc")
      assert return_to_after(conn) == nil
    end

    test "ignores a Referer from another host with the same scheme and port", %{conn: conn} do
      site = URI.parse(RevixWeb.Endpoint.url())
      other = "#{site.scheme}://evil.example:#{site.port}/checkins/abc"

      assert return_to_after(put_req_header(conn, "referer", other)) == nil
    end

    test "ignores a Referer from another port on the same host", %{conn: conn} do
      site = URI.parse(RevixWeb.Endpoint.url())
      other = URI.to_string(%{site | port: site.port + 1, path: "/checkins/abc"})

      assert return_to_after(put_req_header(conn, "referer", other)) == nil
    end

    test "ignores a Referer with another scheme on the same host", %{conn: conn} do
      site = URI.parse(RevixWeb.Endpoint.url())
      scheme = if site.scheme == "https", do: "http", else: "https"
      other = URI.to_string(%{site | scheme: scheme, path: "/checkins/abc"})

      assert return_to_after(put_req_header(conn, "referer", other)) == nil
    end

    test "ignores a same-site Referer that is the sign-in page itself", %{conn: conn} do
      conn = put_req_header(conn, "referer", RevixWeb.Endpoint.url() <> "/people/signin")
      assert return_to_after(conn) == nil
    end

    for page <- ["/fr/people/signin", "/fr/people/signin/sometoken", "/fr/people/signin?x=1"] do
      test "ignores a sign-in page in another locale as the return path: #{page}", %{conn: conn} do
        conn = put_req_header(conn, "referer", RevixWeb.Endpoint.url() <> unquote(page))
        assert return_to_after(conn) == nil

        assert get_session(
                 get(build_conn(), ~p"/people/signin?#{[return_to: unquote(page)]}"),
                 :person_return_to
               ) == nil
      end
    end

    test "keeps a localized page as the return path", %{conn: conn} do
      conn = put_req_header(conn, "referer", RevixWeb.Endpoint.url() <> "/fr/checkins/abc")
      assert return_to_after(conn) == "/fr/checkins/abc"
    end

    test "a Referer does not replace a return path already in the session", %{conn: conn} do
      # A protected page bounced here: the browser keeps the earlier page's Referer.
      conn =
        conn
        |> init_test_session(
          person_return_to: "/checkins/abc/edit",
          person_return_to_at: System.system_time(:second)
        )
        |> put_req_header("referer", RevixWeb.Endpoint.url() <> "/checkins/abc")

      assert return_to_after(conn) == "/checkins/abc/edit"
    end

    test "signing in after visiting with return_to goes back there", %{conn: conn, person: person} do
      person = set_password(person)
      conn = get(conn, ~p"/people/signin?return_to=/checkins/abc/cafe")

      conn =
        post(recycle(conn), ~p"/people/signin", %{
          "person" => %{"email" => person.email, "password" => valid_person_password()}
        })

      assert redirected_to(conn) == "/checkins/abc/cafe"
    end
  end

  describe "GET /people/signin/:token" do
    test "renders confirmation page for unconfirmed person", %{
      conn: conn,
      unconfirmed_person: person
    } do
      token =
        extract_person_token(fn url ->
          People.deliver_login_instructions(person, url)
        end)

      conn = get(conn, ~p"/people/signin/#{token}")
      assert html_response(conn, 200) =~ "Confirm and stay logged in"
    end

    test "renders login page for confirmed person", %{conn: conn, person: person} do
      token =
        extract_person_token(fn url ->
          People.deliver_login_instructions(person, url)
        end)

      conn = get(conn, ~p"/people/signin/#{token}")
      html = html_response(conn, 200)
      refute html =~ "Confirm my account"
      assert html =~ "Sign in"
    end

    test "raises error for invalid token", %{conn: conn} do
      conn = get(conn, ~p"/people/signin/invalid-token")
      assert redirected_to(conn) == ~p"/people/signin"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Magic link is invalid or it has expired."
    end
  end

  describe "POST /people/signin - email and password" do
    test "logs the person in", %{conn: conn, person: person} do
      person = set_password(person)

      conn =
        post(conn, ~p"/people/signin", %{
          "person" => %{"email" => person.email, "password" => valid_person_password()}
        })

      assert get_session(conn, :person_token)
      assert redirected_to(conn) == ~p"/"

      # Now do a logged in request and assert on the menu
      conn = get(conn, ~p"/")
      response = html_response(conn, 200)
      # Signed in: the menu offers Sign out (the header no longer shows the email).
      assert response =~ ~s(href="/people/signout")
      assert response =~ ~p"/people/settings"
      assert response =~ ~p"/people/signout"
    end

    test "logs the person in with remember me", %{conn: conn, person: person} do
      person = set_password(person)

      conn =
        post(conn, ~p"/people/signin", %{
          "person" => %{
            "email" => person.email,
            "password" => valid_person_password(),
            "remember_me" => "true"
          }
        })

      assert conn.resp_cookies["_revix_web_person_remember_me"]
      assert redirected_to(conn) == ~p"/"
    end

    test "logs the person in with return to", %{conn: conn, person: person} do
      person = set_password(person)

      conn =
        conn
        |> init_test_session(
          person_return_to: "/foo/bar",
          person_return_to_at: System.system_time(:second)
        )
        |> post(~p"/people/signin", %{
          "person" => %{
            "email" => person.email,
            "password" => valid_person_password()
          }
        })

      assert redirected_to(conn) == "/foo/bar"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Welcome back!"
    end

    test "ignores a return path left from a sign-in abandoned long ago", %{
      conn: conn,
      person: person
    } do
      person = set_password(person)

      conn =
        conn
        |> init_test_session(
          person_return_to: "/checkins/old",
          person_return_to_at: System.system_time(:second) - 3600
        )
        |> post(~p"/people/signin", %{
          "person" => %{"email" => person.email, "password" => valid_person_password()}
        })

      assert redirected_to(conn) == ~p"/"
    end

    test "ignores a return path with no time recorded", %{conn: conn, person: person} do
      person = set_password(person)

      conn =
        conn
        |> init_test_session(person_return_to: "/checkins/old")
        |> post(~p"/people/signin", %{
          "person" => %{"email" => person.email, "password" => valid_person_password()}
        })

      assert redirected_to(conn) == ~p"/"
    end

    test "emits error message with invalid credentials", %{conn: conn, person: person} do
      conn =
        post(conn, ~p"/people/signin?mode=password", %{
          "person" => %{"email" => person.email, "password" => "invalid_password"}
        })

      response = html_response(conn, 200)
      assert response =~ "Sign in"
      assert response =~ "Invalid email or password"
    end
  end

  describe "POST /people/signin - magic link" do
    test "sends magic link email when person exists", %{conn: conn, person: person} do
      conn =
        post(conn, ~p"/people/signin", %{
          "person" => %{"email" => person.email}
        })

      assert redirected_to(conn) == ~p"/people/signin"
      assert Revix.Repo.get_by!(People.PersonToken, person_id: person.id).context == "login"
    end

    test "sends nothing for a remote person's placeholder email", %{conn: conn} do
      remote =
        %People.Person{}
        |> People.Person.remote_changeset(%{
          id: Revix.Ecto.Base58Id.autogenerate(),
          uri: "https://remote.example.com/users/bob"
        })
        |> Revix.Repo.insert!()

      conn = post(conn, ~p"/people/signin", %{"person" => %{"email" => remote.email}})

      assert redirected_to(conn) == ~p"/people/signin"
      refute Revix.Repo.get_by(People.PersonToken, person_id: remote.id)
      remote_email = remote.email
      refute_received {:email, %Swoosh.Email{to: [{_, ^remote_email}]}}
    end

    test "the link button sends a link even when a password manager filled the password", %{
      conn: conn,
      person: person
    } do
      conn =
        post(conn, ~p"/people/signin", %{
          "person" => %{
            "email" => person.email,
            "password" => "autofilled",
            "via" => "magic_link"
          }
        })

      assert redirected_to(conn) == ~p"/people/signin"
      refute get_session(conn, :person_token)
      assert Revix.Repo.get_by!(People.PersonToken, person_id: person.id).context == "login"
    end

    test "Enter with the password left blank asks for a link instead", %{
      conn: conn,
      person: person
    } do
      conn =
        post(conn, ~p"/people/signin", %{
          "person" => %{"email" => person.email, "password" => "", "remember_me" => "true"}
        })

      assert redirected_to(conn) == ~p"/people/signin"
      refute get_session(conn, :person_token)
      assert Revix.Repo.get_by!(People.PersonToken, person_id: person.id).context == "login"
    end

    test "says on the page that a link is on its way, the same for any address", %{
      conn: conn,
      person: person
    } do
      known = conn |> request_link(person.email) |> follow_to_sign_in()
      unknown = conn |> request_link("nobody@example.com") |> follow_to_sign_in()

      assert notice_text(known) ==
               "If #{person.email} has an account here, a sign-in link is on its way. " <>
                 "It works once and expires soon. Use a different email"

      assert notice_text(unknown) ==
               String.replace(notice_text(known), person.email, "nobody@example.com")
    end

    test "keeps the address in the email field after asking for a link", %{
      conn: conn,
      person: person
    } do
      doc = conn |> request_link(person.email) |> follow_to_sign_in()

      assert doc
             |> LazyHTML.query("input[type=email]")
             |> LazyHTML.attribute("value")
             |> Enum.uniq() ==
               [person.email]

      assert doc |> LazyHTML.query("#sign-in-link-sent a") |> LazyHTML.attribute("href") == [
               ~p"/people/signin"
             ]
    end

    test "a fresh visit to the sign-in page shows no link notice", %{conn: conn} do
      doc = conn |> get(~p"/people/signin") |> html_response(200) |> LazyHTML.from_document()
      assert doc |> LazyHTML.query("#sign-in-link-sent") |> Enum.empty?()
    end

    test "logs the person in", %{conn: conn, person: person} do
      {token, _hashed_token} = generate_person_magic_link_token(person)

      conn =
        post(conn, ~p"/people/signin", %{
          "person" => %{"token" => token}
        })

      assert get_session(conn, :person_token)
      assert redirected_to(conn) == ~p"/"

      # Now do a logged in request and assert on the menu
      conn = get(conn, ~p"/")
      response = html_response(conn, 200)
      # Signed in: the menu offers Sign out (the header no longer shows the email).
      assert response =~ ~s(href="/people/signout")
      assert response =~ ~p"/people/settings"
      assert response =~ ~p"/people/signout"
    end

    test "rejects a malformed token without crashing", %{conn: conn} do
      conn = post(conn, ~p"/people/signin", %{"person" => %{"token" => "not*base64!"}})

      refute get_session(conn, :person_token)
      assert html_response(conn, 200) =~ "The link is invalid or it has expired."
    end

    test "confirms unconfirmed person", %{conn: conn, unconfirmed_person: person} do
      {token, _hashed_token} = generate_person_magic_link_token(person)
      refute person.confirmed_at

      conn =
        post(conn, ~p"/people/signin", %{
          "person" => %{"token" => token},
          "_action" => "confirmed"
        })

      assert get_session(conn, :person_token)
      assert redirected_to(conn) == ~p"/"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Person confirmed successfully."

      assert People.get_person!(person.id).confirmed_at

      # Now do a logged in request and assert on the menu
      conn = get(conn, ~p"/")
      response = html_response(conn, 200)
      # Signed in: the menu offers Sign out (the header no longer shows the email).
      assert response =~ ~s(href="/people/signout")
      assert response =~ ~p"/people/settings"
      assert response =~ ~p"/people/signout"
    end

    test "confirming a person disconnects the live sockets of their expired sessions",
         %{conn: conn, unconfirmed_person: person} do
      other_token = People.generate_person_session_token(person)
      other_topic = "people_sessions:#{Base.url_encode64(other_token)}"
      RevixWeb.Endpoint.subscribe(other_topic)
      {token, _hashed_token} = generate_person_magic_link_token(person)

      post(conn, ~p"/people/signin", %{"person" => %{"token" => token}})

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: ^other_topic}
    end

    test "emits error message when magic link is invalid", %{conn: conn} do
      conn =
        post(conn, ~p"/people/signin", %{
          "person" => %{"token" => "invalid"}
        })

      assert html_response(conn, 200) =~ "The link is invalid or it has expired."
    end
  end

  describe "DELETE /people/signout" do
    test "logs the person out", %{conn: conn, person: person} do
      conn = conn |> log_in_person(person) |> delete(~p"/people/signout")
      assert redirected_to(conn) == ~p"/"
      refute get_session(conn, :person_token)
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Logged out successfully"
    end

    test "succeeds even if the person is not logged in", %{conn: conn} do
      conn = delete(conn, ~p"/people/signout")
      assert redirected_to(conn) == ~p"/"
      refute get_session(conn, :person_token)
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Logged out successfully"
    end
  end

  describe "POST /people/signin - sign-in code" do
    defp code_form(doc), do: LazyHTML.query(doc, ~s(form#code_form[action="/people/signin"]))

    defp sign_in_with_code(conn, email, code),
      do: post(conn, ~p"/people/signin", %{"person" => %{"email" => email, "code" => code}})

    test "after a link request, the page asks for the emailed code", %{
      conn: conn,
      person: person
    } do
      form = conn |> request_link(person.email) |> follow_to_sign_in() |> code_form()

      assert form
             |> LazyHTML.query(~s(input[type="hidden"][name="person[email]"]))
             |> LazyHTML.attribute("value") == [person.email]

      code_input =
        LazyHTML.query(form, ~s(input[name="person[code]"][inputmode="numeric"]))

      assert LazyHTML.attribute(code_input, "autocomplete") == ["one-time-code"]
      # Room for a space in the middle, which is ignored.
      assert LazyHTML.attribute(code_input, "maxlength") == ["7"]
      assert LazyHTML.attribute(code_input, "required") == [""]
    end

    test "confirming a person by code disconnects their other sessions", %{
      conn: conn,
      unconfirmed_person: person
    } do
      other_token = People.generate_person_session_token(person)
      other_topic = "people_sessions:#{Base.url_encode64(other_token)}"
      RevixWeb.Endpoint.subscribe(other_topic)
      {_token, code} = deliver_login_code(person)

      sign_in_with_code(conn, person.email, code)

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: ^other_topic}
    end

    test "a fresh visit shows no code form", %{conn: conn} do
      doc = conn |> get(~p"/people/signin") |> html_response(200) |> LazyHTML.from_document()
      assert doc |> code_form() |> Enum.empty?()
    end

    test "signs the person in and goes back to where they were", %{conn: conn, person: person} do
      authorize = ~p"/oauth/authorize?#{Revix.AppAuthFixtures.authorize_params()}"
      conn = get(conn, authorize)
      {_token, code} = deliver_login_code(person)

      conn = conn |> recycle() |> sign_in_with_code(person.email, code)

      assert redirected_to(conn) == authorize
      assert get_session(conn, :person_token)
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Welcome back!"
    end

    test "a wrong code keeps the form and says so", %{conn: conn, person: person} do
      {_token, code} = deliver_login_code(person)
      wrong = if code == "000000", do: "111111", else: "000000"

      conn = sign_in_with_code(conn, person.email, wrong)

      doc = conn |> html_response(200) |> LazyHTML.from_document()
      assert Enum.count(code_form(doc)) == 1

      assert doc
             |> LazyHTML.query(~s(#login_form input[name="person[email]"]))
             |> LazyHTML.attribute("value") == [person.email]

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "The code is wrong or has expired."

      refute get_session(conn, :person_token)
    end

    test "limits code attempts to five per email", %{conn: conn, person: person} do
      {_token, code} = deliver_login_code(person)
      wrong = if code == "000000", do: "111111", else: "000000"

      for n <- 1..5 do
        conn = %{conn | remote_ip: {127, 8, 8, n}}
        assert sign_in_with_code(conn, person.email, wrong).status == 200
      end

      conn = sign_in_with_code(conn, person.email, code)

      doc = conn |> html_response(429) |> LazyHTML.from_document()
      assert Enum.count(code_form(doc)) == 1

      assert doc
             |> LazyHTML.query(~s(#login_form input[name="person[email]"]))
             |> LazyHTML.attribute("value") == [person.email]

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Too many sign-in attempts. Please wait a few minutes and try again."

      refute get_session(conn, :person_token)
    end

    test "limits code attempts to twenty per IP", %{conn: conn} do
      for n <- 1..20 do
        assert sign_in_with_code(conn, "nobody#{n}@example.com", "123456").status == 200
      end

      assert sign_in_with_code(conn, "nobody21@example.com", "123456").status == 429
    end
  end

  describe "POST /people/signin - rate limits" do
    @limited "Too many sign-in attempts. Please wait a few minutes and try again."

    defp sign_in(conn, params), do: post(conn, ~p"/people/signin", %{"person" => params})

    defp from_ip(conn, ip), do: %{conn | remote_ip: ip}

    test "blocks password attempts for an email after ten in fifteen minutes",
         %{conn: conn, person: person} do
      person = set_password(person)

      for _ <- 1..10 do
        assert sign_in(conn, %{"email" => person.email, "password" => "wrong"}).status == 200
      end

      conn = sign_in(conn, %{"email" => person.email, "password" => valid_person_password()})

      assert html_response(conn, 429) =~ ~s(id="login_form")
      refute html_response(conn, 429) =~ ~s(id="code_form")
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == @limited
      refute get_session(conn, :person_token)
    end

    test "counts the email limit across IP addresses", %{conn: conn, person: person} do
      for n <- 1..10 do
        sign_in(from_ip(conn, {127, 9, 9, n}), %{"email" => person.email, "password" => "wrong"})
      end

      limited =
        sign_in(from_ip(conn, {127, 9, 9, 99}), %{"email" => person.email, "password" => "x"})

      assert limited.status == 429
    end

    test "matches emails case-insensitively and ignores surrounding spaces",
         %{conn: conn, person: person} do
      for _ <- 1..10, do: sign_in(conn, %{"email" => person.email, "password" => "wrong"})

      shouted = "  " <> String.upcase(person.email) <> " "
      assert sign_in(conn, %{"email" => shouted, "password" => "wrong"}).status == 429
    end

    test "blocks password attempts from an IP after fifty in fifteen minutes", %{conn: conn} do
      for n <- 1..50 do
        assert sign_in(conn, %{"email" => "nobody#{n}@example.com", "password" => "x"}).status ==
                 200
      end

      assert sign_in(conn, %{"email" => "nobody51@example.com", "password" => "x"}).status == 429
    end

    test "does not reveal whether a limited email has an account", %{conn: conn} do
      for _ <- 1..10, do: sign_in(conn, %{"email" => "ghost@example.com", "password" => "x"})

      conn = sign_in(conn, %{"email" => "ghost@example.com", "password" => "x"})
      assert conn.status == 429
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == @limited
    end

    test "limits magic-link requests to three per email", %{conn: conn, person: person} do
      for _ <- 1..3 do
        conn = sign_in(conn, %{"email" => person.email})
        assert redirected_to(conn) == ~p"/people/signin"
      end

      conn = sign_in(conn, %{"email" => person.email})
      assert html_response(conn, 429)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == @limited

      assert Revix.Repo.aggregate(
               where(People.PersonToken, person_id: ^person.id, context: "login"),
               :count
             ) == 3
    end

    test "limits magic-link requests to ten per IP", %{conn: conn} do
      for n <- 1..10 do
        assert redirected_to(sign_in(conn, %{"email" => "someone#{n}@example.com"}))
      end

      assert sign_in(conn, %{"email" => "someone11@example.com"}).status == 429
    end

    test "keeps password and magic-link counts separate", %{conn: conn, person: person} do
      for _ <- 1..10, do: sign_in(conn, %{"email" => person.email, "password" => "wrong"})

      assert redirected_to(sign_in(conn, %{"email" => person.email})) == ~p"/people/signin"
    end

    test "counts clients behind the reverse proxy separately", %{conn: conn} do
      proxy = %{conn | remote_ip: {127, 0, 0, 1}}

      for n <- 1..11 do
        client = put_req_header(proxy, "x-forwarded-for", "203.0.113.#{n}")
        assert redirected_to(sign_in(client, %{"email" => "proxied#{n}@example.com"}))
      end
    end
  end

  defp request_link(conn, email),
    do: post(conn, ~p"/people/signin", %{"person" => %{"email" => email}})

  defp follow_to_sign_in(conn) do
    conn
    |> recycle()
    |> get(redirected_to(conn))
    |> html_response(200)
    |> LazyHTML.from_document()
  end

  defp notice_text(doc) do
    doc
    |> LazyHTML.query("#sign-in-link-sent")
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end
end
