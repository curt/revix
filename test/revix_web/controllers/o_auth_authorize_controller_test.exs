defmodule RevixWeb.OAuthAuthorizeControllerTest do
  use RevixWeb.ConnCase, async: true

  import Revix.AppAuthFixtures

  alias Revix.AppAuth

  defp callback_params(conn) do
    assert "revix://oauth/callback?" <> query = redirected_to(conn)
    URI.decode_query(query)
  end

  describe "GET /oauth/authorize signed out" do
    test "sends the person to sign in and back", %{conn: conn} do
      conn = get(conn, ~p"/oauth/authorize?#{authorize_params()}")

      assert redirected_to(conn) == ~p"/people/signin"
      assert get_session(conn, :person_return_to) == ~p"/oauth/authorize?#{authorize_params()}"
    end
  end

  describe "GET /oauth/authorize" do
    setup :register_and_log_in_person

    test "asks the person to allow the app", %{conn: conn, person: person} do
      conn = get(conn, ~p"/oauth/authorize?#{authorize_params(%{"extra" => "x"})}")
      html = html_response(conn, 200)
      doc = LazyHTML.from_document(html)

      assert doc |> LazyHTML.query("title") |> LazyHTML.text() =~
               "Allow Revix for iOS? · #{conn.assigns.site.title}"

      assert html =~ "Signed in as #{person.email}"

      assert doc |> LazyHTML.query("#oauth-scope-read") |> LazyHTML.text() =~
               "See your timeline, check-ins, posts and other entries, including private ones"

      assert doc |> LazyHTML.query("#oauth-scope-write") |> LazyHTML.text() =~
               "Create and edit check-ins and posts, like entries and reply as you"

      assert doc |> LazyHTML.query("#oauth-scopes li") |> Enum.count() == 2

      form = LazyHTML.query(doc, ~s(form#oauth-consent[method="post"][action="/oauth/authorize"]))
      assert Enum.count(form) == 1

      hidden =
        form
        |> LazyHTML.query(~s{input[type="hidden"]:not([name="_csrf_token"])})
        |> Enum.map(&{hd(LazyHTML.attribute(&1, "name")), hd(LazyHTML.attribute(&1, "value"))})
        |> Map.new()

      assert hidden == authorize_params()
      assert Enum.count(LazyHTML.query(form, ~s(button[name="decision"][value="approve"]))) == 1
      assert Enum.count(LazyHTML.query(form, ~s(button[name="decision"][value="deny"]))) == 1

      [policy] = get_resp_header(conn, "content-security-policy")
      assert policy =~ "form-action 'self' revix:;"
    end

    test "names only the scopes asked for", %{conn: conn} do
      html = conn |> get(~p"/oauth/authorize?#{authorize_params(%{"scope" => "read"})}")
      doc = html |> html_response(200) |> LazyHTML.from_document()

      assert doc |> LazyHTML.query("#oauth-scopes li") |> Enum.count() == 1
      assert doc |> LazyHTML.query("#oauth-scope-read") |> Enum.count() == 1
    end

    test "shows an error, without redirecting, for an unknown client", %{conn: conn} do
      params =
        authorize_params(%{"client_id" => "nope", "redirect_uri" => "https://evil.example"})

      conn = get(conn, ~p"/oauth/authorize?#{params}")

      html = html_response(conn, 400)
      assert html =~ "an app this site doesn’t know"

      assert html |> LazyHTML.from_document() |> LazyHTML.query("title") |> LazyHTML.text() =~
               "App sign-in failed · #{conn.assigns.site.title}"

      [policy] = get_resp_header(conn, "content-security-policy")
      assert policy =~ "form-action 'self';"
    end

    test "shows an error, without redirecting, for an unregistered redirect URI", %{conn: conn} do
      params = authorize_params(%{"redirect_uri" => "https://evil.example"})
      conn = get(conn, ~p"/oauth/authorize?#{params}")

      assert html_response(conn, 400) =~ "can’t send you back to"
    end

    test "sends other errors back to the app with the state", %{conn: conn} do
      for {attrs, error} <- [
            {%{"response_type" => "token"}, "unsupported_response_type"},
            {%{"code_challenge_method" => "plain"}, "invalid_request"},
            {%{"scope" => "admin"}, "invalid_scope"}
          ] do
        conn = get(conn, ~p"/oauth/authorize?#{authorize_params(attrs)}")
        assert callback_params(conn) == %{"error" => error, "state" => "xyz"}
      end
    end

    test "leaves out a missing state", %{conn: conn} do
      params = authorize_params(%{"scope" => "admin"}) |> Map.delete("state")
      conn = get(conn, ~p"/oauth/authorize?#{params}")

      assert callback_params(conn) == %{"error" => "invalid_scope"}
    end

    test "refuses a state that isn't a string, and leaves it out", %{conn: conn} do
      for state <- [["x"], %{"a" => "b"}], attrs <- [%{}, %{"scope" => "admin"}] do
        params = attrs |> Map.put("state", state) |> authorize_params()
        conn = get(conn, ~p"/oauth/authorize?#{params}")

        assert callback_params(conn) == %{"error" => "invalid_request"}
      end
    end
  end

  describe "POST /oauth/authorize" do
    setup :register_and_log_in_person

    test "approving sends the app a code for the person", %{conn: conn, person: person} do
      conn = post(conn, ~p"/oauth/authorize", Map.put(authorize_params(), "decision", "approve"))

      assert %{"code" => code, "state" => "xyz"} = callback_params(conn)
      assert {:ok, tokens} = AppAuth.exchange_code(token_params(code))
      assert {:ok, _, %{id: id}} = AppAuth.verify_access_token(tokens.access_token, "write")
      assert id == person.id
    end

    test "denying tells the app", %{conn: conn} do
      conn = post(conn, ~p"/oauth/authorize", Map.put(authorize_params(), "decision", "deny"))

      assert callback_params(conn) == %{"error" => "access_denied", "state" => "xyz"}
    end

    test "checks the request again", %{conn: conn} do
      params = authorize_params(%{"client_id" => "nope", "decision" => "approve"})
      assert html_response(post(conn, ~p"/oauth/authorize", params), 400)

      params = authorize_params(%{"scope" => "admin", "decision" => "approve"})

      assert callback_params(post(conn, ~p"/oauth/authorize", params)) ==
               %{"error" => "invalid_scope", "state" => "xyz"}
    end
  end
end
