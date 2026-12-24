defmodule RevixWeb.UnsubscribeControllerTest do
  use RevixWeb.ConnCase, async: true

  import Revix.NotificationsFixtures

  alias Revix.People.Person
  alias Revix.Repo

  setup do
    person = subscriber_fixture(:daily)
    %{person: person, path: URI.parse(Revix.URLs.unsubscribe_url(:digest, person.id)).path}
  end

  defp schedule(person), do: Repo.get!(Person, person.id).notification_schedule

  # Mail clients send RFC 8058 one-click POSTs with no session or CSRF token.
  defp enforce_csrf(conn), do: put_private(conn, :plug_skip_csrf_protection, false)

  test "the URL is absolute and carries a signed token", %{person: person, path: path} do
    url = Revix.URLs.unsubscribe_url(:digest, person.id)

    assert String.starts_with?(url, RevixWeb.CanonicalRoutes.home_url())
    assert ["", "notifications", "unsubscribe", token] = String.split(path, "/")
    refute token =~ person.id
  end

  describe "links sent before tokens named an email kind" do
    setup %{person: person} do
      token = Phoenix.Token.sign(RevixWeb.Endpoint, "digest unsubscribe", person.id)
      %{old_path: "/notifications/unsubscribe/#{token}"}
    end

    test "still unsubscribe after confirmation", %{conn: conn, person: person, old_path: path} do
      assert conn |> get(path) |> html_response(200) =~ "Unsubscribe from digest emails"
      assert schedule(person) == :daily

      assert conn |> post(path) |> html_response(200) =~
               "You won&#39;t get digest emails anymore."

      assert schedule(person) == :none
    end

    test "still unsubscribe in one click", %{conn: conn, person: person, old_path: path} do
      conn = conn |> enforce_csrf() |> post(path, %{"List-Unsubscribe" => "One-Click"})

      assert conn.status == 200
      assert schedule(person) == :none
    end
  end

  describe "GET" do
    test "asks for confirmation without unsubscribing", %{conn: conn, person: person, path: path} do
      html = conn |> get(path) |> html_response(200)

      assert html =~ "Unsubscribe from digest emails"
      assert html =~ ~s(action="#{path}")
      assert html =~ ~s(method="post")
      assert html =~ ~r{<title[^>]*>\s*Unsubscribe · Revix\s*</title>}
      assert html =~ "activity digests from Revix."
      assert html =~ ~r{<button[^>]*>\s*Unsubscribe\s*</button>}
      assert schedule(person) == :daily
    end

    test "is noindex and keeps the content security policy", %{conn: conn, path: path} do
      conn = get(conn, path)
      assert get_resp_header(conn, "x-robots-tag") == ["noindex, follow"]
      assert [_policy] = get_resp_header(conn, "content-security-policy")
    end

    test "renders in French under /fr", %{conn: conn, path: path} do
      html = conn |> get("/fr" <> path) |> html_response(200)
      assert html =~ ~s(lang="fr")
      assert html =~ "Se désabonner des e-mails de résumé"
      assert html =~ ~s(action="/fr#{path}")
    end

    test "rejects a bad token", %{conn: conn, person: person} do
      html = conn |> get("/notifications/unsubscribe/nope") |> html_response(400)

      assert html =~ "This unsubscribe link is invalid."
      assert html =~ ~s(href="/settings/notifications")
      assert schedule(person) == :daily
    end
  end

  describe "POST" do
    test "one-click: turns digests off without a session or CSRF token",
         %{conn: conn, person: person, path: path} do
      conn = conn |> enforce_csrf() |> post(path, %{"List-Unsubscribe" => "One-Click"})

      html = html_response(conn, 200)
      assert html =~ "You won&#39;t get digest emails anymore."
      assert html =~ ~r{<title[^>]*>\s*Unsubscribed · Revix\s*</title>}
      assert html =~ ~s(href="/settings/notifications")
      assert schedule(person) == :none
    end

    test "one-click: works whatever the client's Accept header says",
         %{conn: conn, person: person, path: path} do
      conn =
        conn
        |> enforce_csrf()
        |> put_req_header("accept", "application/json")
        |> post(path, %{"List-Unsubscribe" => "One-Click"})

      assert conn.status == 200
      assert schedule(person) == :none
    end

    test "rejects a bad token", %{conn: conn, person: person} do
      conn = conn |> enforce_csrf() |> post("/notifications/unsubscribe/nope")

      assert html_response(conn, 400) =~ "This unsubscribe link is invalid."
      assert schedule(person) == :daily
    end

    test "rejects a token signed for another purpose", %{conn: conn, person: person} do
      token = Phoenix.Token.sign(RevixWeb.Endpoint, "other purpose", person.id)
      conn = post(conn, "/notifications/unsubscribe/#{token}")

      assert html_response(conn, 400) =~ "This unsubscribe link is invalid."
      assert schedule(person) == :daily
    end

    test "rejects a token for a person who no longer exists", %{conn: conn, person: person} do
      token =
        URI.parse(Revix.URLs.unsubscribe_url(:digest, "1234567890A")).path |> Path.basename()

      conn = post(conn, "/notifications/unsubscribe/#{token}")

      assert html_response(conn, 400) =~ "This unsubscribe link is invalid."
      assert schedule(person) == :daily
    end
  end
end
