defmodule RevixWeb.PageControllerTest do
  use RevixWeb.ConnCase, async: true

  import Revix.PeopleFixtures
  import Revix.PlacesFixtures
  import Revix.EntriesFixtures
  import Revix.LikesFixtures

  alias Revix.Entries
  alias Revix.People.Scope

  defp create_comment(scope, checkin, attrs) do
    uri_fn = fn id -> "https://example.com/notes/#{id}" end

    {:ok, comment} =
      Entries.Notes.create_reply(
        scope,
        checkin,
        Map.merge(%{"published_tz" => "UTC"}, attrs),
        uri_fn,
        uri_fn
      )

    comment
  end

  describe "GET / — GeoJSON format" do
    test "returns GeoJSON FeatureCollection via Accept header", %{conn: conn} do
      place_fixture()

      conn =
        conn
        |> put_req_header("accept", "application/geo+json")
        |> get("/")

      response = json_response(conn, 200)
      assert response["type"] == "FeatureCollection"
    end

    test "includes listed local places only", %{conn: conn} do
      a = place_fixture(%{name: "Place A"})
      b = place_fixture(%{name: "Place B"})
      place_fixture(%{name: "Unlisted Place"})
      checkin_fixture(%{place_uri: a.uri})
      checkin_fixture(%{place_uri: b.uri})

      conn =
        conn
        |> put_req_header("accept", "application/geo+json")
        |> get("/")

      response = json_response(conn, 200)
      names = Enum.map(response["features"], & &1["properties"]["name"])
      assert "Place A" in names
      assert "Place B" in names
      refute "Unlisted Place" in names
    end
  end

  describe "GET / — unauthenticated HTML" do
    test "returns 200 with activity feed HTML", %{conn: conn} do
      conn = get(conn, "/")
      assert html_response(conn, 200) =~ "Revix"
    end

    test "renders static HTML (no phx-session)", %{conn: conn} do
      conn = get(conn, "/")
      html = html_response(conn, 200)
      refute html =~ "phx-session"
    end

    test "sets the page title", %{conn: conn} do
      conn = get(conn, "/")
      assert html_response(conn, 200) =~ "<title"
      assert html_response(conn, 200) =~ "Revix"
    end

    test "page title includes a snippet of the description", %{conn: conn} do
      conn = get(conn, "/")
      response = html_response(conn, 200)

      assert response =~
               "Revix · Revix is a federated place to log check-ins and share posts."
    end

    test "page title truncates a long description", %{conn: conn} do
      Revix.Sites.update_site(RevixWeb.CanonicalRoutes.home_url(), %{
        title: "My Site",
        description: String.duplicate("word ", 30)
      })

      conn = get(conn, "/")
      response = html_response(conn, 200)

      assert response =~ ~r{<title[^>]*>\s*My Site · .*\.\.\.}s
    end

    test "sets the meta description", %{conn: conn} do
      conn = get(conn, "/")
      response = html_response(conn, 200)
      assert response =~ ~s(name="description")
      assert response =~ "Revix is a federated place to log check-ins and share posts."
    end

    test "sets x-robots-tag to index, follow", %{conn: conn} do
      conn = get(conn, "/")
      assert get_resp_header(conn, "x-robots-tag") == ["index, follow"]
    end

    test "renders a nav landmark", %{conn: conn} do
      conn = get(conn, "/")
      assert html_response(conn, 200) =~ "<nav"
    end

    test "renders an explicit favicon link", %{conn: conn} do
      conn = get(conn, "/")
      assert html_response(conn, 200) =~ ~s(<link rel="icon")
    end

    test "renders the favicon href as a literal, unfingerprinted path", %{conn: conn} do
      conn = get(conn, "/")

      assert html_response(conn, 200) =~
               ~s(<link rel="icon" type="image/x-icon" href="/favicon.ico">)
    end

    test "renders an apple-touch-icon link", %{conn: conn} do
      conn = get(conn, "/")
      assert html_response(conn, 200) =~ ~s(<link rel="apple-touch-icon")
    end

    test "renders sized favicon PNG links", %{conn: conn} do
      conn = get(conn, "/")
      html = html_response(conn, 200)
      assert html =~ ~s(<link rel="icon" type="image/png" sizes="32x32")
      assert html =~ ~s(<link rel="icon" type="image/png" sizes="16x16")
    end

    test "renders a web manifest link", %{conn: conn} do
      conn = get(conn, "/")
      assert html_response(conn, 200) =~ ~s(<link rel="manifest")
    end

    test "displays checkin in static feed", %{conn: conn} do
      place = place_fixture(%{name: "Unauthenticated Place"})
      checkin_fixture(%{place_uri: place.uri})

      conn = get(conn, "/")
      assert html_response(conn, 200) =~ "Unauthenticated Place"
    end

    test "does not show comments in unauthenticated feed", %{conn: conn} do
      scope = Scope.for_person(person_fixture())
      place = place_fixture()
      checkin = checkin_fixture(%{place_uri: place.uri})
      create_comment(scope, checkin, %{"content" => "hi"})

      conn = get(conn, "/")
      refute html_response(conn, 200) =~ "replied to"
    end
  end

  describe "GET / — authenticated HTML" do
    test "returns response with phx-session (LiveView)", %{conn: conn} do
      person = person_fixture()
      conn = log_in_person(conn, person)
      conn = get(conn, "/")
      assert html_response(conn, 200) =~ "phx-session"
    end

    test "navbar avatar has an alt attribute", %{conn: conn} do
      person = person_fixture()
      {:ok, person} = Revix.People.update_person_display_name(person, %{display_name: "Leo"})
      conn = log_in_person(conn, person)
      conn = get(conn, "/")
      assert html_response(conn, 200) =~ ~s(alt="Leo")
    end
  end

  describe "GET / head links" do
    test "includes a self-referential canonical link", %{conn: conn} do
      conn = get(conn, "/")
      response = html_response(conn, 200)
      assert response =~ ~s(rel="canonical")
      assert response =~ ~s(href="#{RevixWeb.CanonicalRoutes.home_url()}")
    end
  end

  describe "GET / OpenGraph" do
    test "includes og:type, og:title, og:description, og:url meta tags", %{conn: conn} do
      conn = get(conn, "/")
      response = html_response(conn, 200)

      assert response =~ ~s(property="og:type")
      assert response =~ ~s(property="og:title")
      assert response =~ ~s(content="Revix")
      assert response =~ ~s(property="og:description")

      assert response =~
               ~s(content="Revix is a federated place to log check-ins and share posts.")

      assert response =~ ~s(property="og:url")
      assert response =~ ~s(content="#{RevixWeb.CanonicalRoutes.home_url()}")
    end
  end

  describe "GET / with custom site settings" do
    test "reflects custom title and description", %{conn: conn} do
      Revix.Sites.update_site(RevixWeb.CanonicalRoutes.home_url(), %{
        title: "Custom Title",
        description: "Custom description"
      })

      conn = get(conn, "/")
      response = html_response(conn, 200)

      assert response =~ "Custom Title"
      assert response =~ "Custom description"
    end

    test "falls back to defaults when no site row exists", %{conn: conn} do
      conn = get(conn, "/")
      response = html_response(conn, 200)

      assert response =~ "Revix"
      assert response =~ "Revix is a federated place to log check-ins and share posts."
    end
  end

  describe "GET / TwitterCard" do
    test "includes twitter:card, twitter:title, twitter:description meta tags", %{conn: conn} do
      conn = get(conn, "/")
      response = html_response(conn, 200)

      assert response =~ ~s(name="twitter:card")
      assert response =~ ~s(content="summary")
      assert response =~ ~s(name="twitter:title")
      assert response =~ ~s(content="Revix")
      assert response =~ ~s(name="twitter:description")

      assert response =~
               ~s(content="Revix is a federated place to log check-ins and share posts.")
    end
  end

  describe "Content-Security-Policy" do
    test "the root layout's inline script carries the header's nonce", %{conn: conn} do
      conn = get(conn, ~p"/")
      [policy] = get_resp_header(conn, "content-security-policy")
      [_, nonce] = Regex.run(~r/'nonce-([^']+)'/, policy)

      assert html_response(conn, 200) =~ ~s(<script nonce="#{nonce}">)
    end
  end

  describe "GET / visibility leaks" do
    test "anonymous home page does not leak non-public entries, likes, or comments" do
      author = person_fixture()

      private_post =
        post_fixture(%{author_uri: author.uri, visibility: :private, content: "SecretPostZZZ"})

      place = place_fixture(%{slug: "secret-cafe"})

      private_checkin =
        checkin_fixture(%{
          place_uri: place.uri,
          author_uri: author.uri,
          visibility: :instance,
          content: "SecretCheckinZZZ"
        })

      author_scope = Scope.for_person(author)
      comment = comment_fixture(author_scope, private_checkin)
      liker = person_fixture()
      like_fixture(%{author_uri: liker.uri, object_uri: private_post.uri})

      conn = get(build_conn(), ~p"/")
      body = html_response(conn, 200)
      refute body =~ "SecretPostZZZ"
      refute body =~ "SecretCheckinZZZ"
      refute body =~ private_post.uri
      refute body =~ private_checkin.uri
      refute body =~ comment.uri
    end
  end
end
