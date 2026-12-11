defmodule RevixWeb.LocalizationTest do
  use RevixWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Revix.EntriesFixtures
  import Revix.PlacesFixtures
  import Revix.TracesFixtures

  alias Revix.People

  defp html_lang(html),
    do: html |> LazyHTML.from_document() |> LazyHTML.query("html") |> LazyHTML.attribute("lang")

  defp hrefs(html, selector),
    do: html |> LazyHTML.from_document() |> LazyHTML.query(selector) |> LazyHTML.attribute("href")

  defp menu_text(html),
    do: html |> LazyHTML.from_document() |> LazyHTML.query("#site-menu") |> LazyHTML.text()

  describe "localized URLs" do
    test "/en/… redirects permanently to the unprefixed page", %{conn: conn} do
      conn = get(conn, "/en/posts?page=2")
      assert redirected_to(conn, 301) == "/posts?page=2"
    end

    test "an unknown locale prefix is not found", %{conn: conn} do
      assert get(conn, "/de/posts").status == 404
    end

    test "ActivityPub requests for a localized page go to its canonical URL", %{conn: conn} do
      post = post_fixture()

      conn =
        conn
        |> put_req_header("accept", "application/activity+json")
        |> get("/fr/posts/#{post.id}")

      assert redirected_to(conn, 302) == "/posts/#{post.id}"
    end

    test "an unprefixed page renders in the default locale", %{conn: conn} do
      html = conn |> get(~p"/places") |> html_response(200)

      assert html_lang(html) == ["en"]
      assert "/places/new" not in hrefs(html, "a")
      assert "/fr/places" not in hrefs(html, "#site-menu a")
    end

    test "a localized page keeps its links, canonical link and menu in its locale", %{conn: conn} do
      post_fixture(%{name: "Hello", url: RevixWeb.CanonicalRoutes.absolute_url("/posts/p1")})
      html = conn |> get("/fr/posts") |> html_response(200)

      assert html_lang(html) == ["fr"]
      assert "/fr/places" in hrefs(html, "#site-menu a")
      assert menu_text(html) =~ "Lieux"
      assert RevixWeb.CanonicalRoutes.absolute_url("/fr/posts/p1") in hrefs(html, "a")

      assert hrefs(html, "link[rel=canonical]") == [
               RevixWeb.CanonicalRoutes.absolute_url("/fr/posts")
             ]

      assert hrefs(html, "link[rel=alternate][hreflang=en]") == [
               RevixWeb.CanonicalRoutes.absolute_url("/posts")
             ]

      assert hrefs(html, "#language-menu a") == ["/posts", "/fr/posts"]

      assert html
             |> LazyHTML.from_document()
             |> LazyHTML.query("meta[property='og:url']")
             |> LazyHTML.attribute("content") == [
               RevixWeb.CanonicalRoutes.absolute_url("/fr/posts")
             ]
    end

    test "pages hand the scripts their text in the page's locale", %{conn: conn} do
      catalog = fn path ->
        conn
        |> get(path)
        |> html_response(200)
        |> LazyHTML.from_document()
        |> LazyHTML.query("body")
        |> LazyHTML.attribute("data-i18n")
        |> then(fn [json] -> JSON.decode!(json) end)
      end

      assert catalog.("/posts")["Details"] == "Details"
      assert catalog.("/fr/posts")["Details"] == "Détails"
    end

    test "a localized page's JSON-LD names the page in its locale", %{conn: conn} do
      place = place_fixture(%{name: "Cafe"})

      json_ld =
        conn
        |> get("/fr" <> RevixWeb.CanonicalRoutes.place_path(place))
        |> html_response(200)
        |> LazyHTML.from_document()
        |> LazyHTML.query("script[type='application/ld+json']")
        |> LazyHTML.text()
        |> JSON.decode!()

      assert json_ld["url"] ==
               RevixWeb.CanonicalRoutes.absolute_url(
                 "/fr" <> RevixWeb.CanonicalRoutes.place_path(place)
               )
    end

    test "a slug redirect stays in the page's locale", %{conn: conn} do
      place = place_fixture(%{name: "Cafe"})
      conn = get(conn, "/fr/places/#{place.id}")
      assert redirected_to(conn, 301) == "/fr" <> RevixWeb.CanonicalRoutes.place_path(place)
    end
  end

  describe "entering at the home page" do
    test "a saved language takes the reader to its home page", %{conn: conn} do
      conn = conn |> put_req_cookie("locale", "fr") |> get(~p"/")
      assert redirected_to(conn, 302) == "/fr"
    end

    test "the browser's preferred language does too", %{conn: conn} do
      conn = conn |> put_req_header("accept-language", "fr-FR,fr;q=0.9") |> get(~p"/")
      assert redirected_to(conn, 302) == "/fr"
    end

    test "the language menu's way home saves the choice without scripts", %{conn: conn} do
      html = conn |> get("/fr") |> html_response(200)
      assert hrefs(html, "#language-menu a") == ["/?locale=en", "/fr"]

      conn =
        conn |> put_req_header("accept-language", "fr") |> get("/?locale=en")

      assert redirected_to(conn) == "/"

      conn = conn |> recycle() |> put_req_header("accept-language", "fr") |> get("/")
      assert html_lang(html_response(conn, 200)) == ["en"]
    end

    test "the language menu keeps the page's query", %{conn: conn} do
      html = conn |> get("/posts?page=2") |> html_response(200)
      assert hrefs(html, "#language-menu a") == ["/posts?page=2", "/fr/posts?page=2"]
    end

    test "other unprefixed pages keep the default locale", %{conn: conn} do
      html =
        conn
        |> put_req_cookie("locale", "fr")
        |> put_req_header("accept-language", "fr")
        |> get(~p"/places")
        |> html_response(200)

      assert html_lang(html) == ["en"]
    end
  end

  describe "LiveViews" do
    setup :register_and_log_in_person

    setup %{person: person} do
      {:ok, _person} = People.set_person_role(person, :owner)
      :ok
    end

    test "keep the locale after connecting", %{conn: conn} do
      {:ok, view, html} = live(conn, "/fr/posts/new")

      assert html_lang(html) == ["fr"]
      assert has_element?(view, "#site-menu a[href='/fr/posts']")
      assert has_element?(view, "#language-menu a[href='/posts/new']")
      assert has_element?(view, "#language-menu a[href='/fr/posts/new'][aria-current]")
      assert render(view) =~ "Nouvelle publication"
    end

    test "entries created on a localized page get canonical URIs", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/fr/posts/new")

      {:error, {:redirect, %{to: path}}} =
        render_submit(view, "submit", %{
          "post" => %{"content" => "Brouillon"},
          "action" => "draft"
        })

      [post] = Revix.Repo.all(Revix.Entries.Entry)
      assert path == "/fr/posts/#{post.id}/edit"
      assert post.uri == RevixWeb.CanonicalRoutes.post_uri(post.id)
      refute post.uri =~ "/fr/"
    end
  end

  describe "nested LiveViews" do
    defp mount_conversation(conn, session) do
      checkin = checkin_fixture(%{place_uri: place_fixture().uri})
      session = Map.merge(%{"focus_uri" => checkin.uri, "person_token" => nil}, session)
      {:ok, lv, _html} = live_isolated(conn, RevixWeb.ConversationLive, session: session)
      pid = lv.pid

      on_exit(fn ->
        ref = Process.monitor(pid)
        Process.exit(pid, :shutdown)

        receive do
          {:DOWN, ^ref, :process, ^pid, _} -> :ok
        after
          500 -> :ok
        end
      end)

      lv
    end

    test "render links in the locale their session names", %{conn: conn} do
      lv = mount_conversation(conn, %{"locale" => "fr"})
      assert has_element?(lv, "a[href^='/fr/people/signin']", "Répondre")
    end

    test "render links in the default locale without one", %{conn: conn} do
      lv = mount_conversation(conn, %{})
      assert has_element?(lv, "a[href^='/people/signin']")
    end
  end

  describe "French sentences with links stay whole" do
    defp main_text(conn, path) do
      conn
      |> get(path)
      |> follow_slug(conn)
      |> html_response(200)
      |> LazyHTML.from_document()
      |> LazyHTML.query("main")
      |> LazyHTML.text()
      |> String.replace(~r/[ \t\n]+/, " ")
    end

    defp follow_slug(%{status: 301} = response, conn), do: get(conn, redirected_to(response, 301))
    defp follow_slug(response, _conn), do: response

    test "on the sign-in and registration pages", %{conn: conn} do
      assert main_text(conn, "/fr/people/signin") =~
               "Pas encore de compte\u00a0? Inscrivez-vous dès maintenant."

      assert main_text(conn, "/fr/people/register") =~
               "Vous avez déjà un compte\u00a0? Connectez-vous à votre compte dès maintenant."
    end

    test "on the credits page", %{conn: conn} do
      assert main_text(conn, "/fr/credits") =~
               "fournies par OpenStreetMap via Overpass API. Les tuiles de la carte sont servies " <>
                 "par le serveur de tuiles OpenStreetMap. Les données OpenStreetMap sont"
    end

    test "on a tag page", %{conn: conn} do
      author =
        Revix.PeopleFixtures.person_fixture()
        |> Ecto.Changeset.change(display_name: "Ada")
        |> Revix.Repo.update!()

      tag = Revix.TagsFixtures.tag_fixture(%{author_uri: author.uri})

      assert main_text(conn, "/fr/tags/#{tag.id}") =~ "Une étiquette de Ada"
    end
  end

  describe "French pages leave no English behind" do
    setup :register_and_log_in_person

    setup %{person: person} do
      {:ok, person} = People.set_person_role(person, :owner)
      %{person: person}
    end

    test "the remote fetch button", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/fr/fetch")
      assert has_element?(view, "#remote-fetch-submit", "Récupérer")
    end

    test "the trace editor's waypoint labels", %{conn: conn, person: person} do
      trace = trace_fixture(%{author_uri: person.uri})
      waypoint_fixture(trace, %{kind: :start, name: nil})
      {:ok, view, _html} = live(conn, "/fr/traces/#{trace.id}/edit")

      assert has_element?(view, "button[aria-label='Renommer Départ']")
      assert has_element?(view, "button[aria-label='Supprimer Départ']")
    end

    test "the credits page's description", %{conn: conn} do
      html = conn |> get("/fr/credits") |> html_response(200)

      assert html
             |> LazyHTML.from_document()
             |> LazyHTML.query("meta[name=description]")
             |> LazyHTML.attribute("content") == ["Version et diagnostics système de Revix."]
    end

    test "an untitled draft in the checkin list", %{conn: conn, person: person} do
      checkin_fixture(%{
        author_uri: person.uri,
        published_at_utc: nil,
        published_at_local: nil,
        published_tz: nil
      })

      html = conn |> get("/fr/checkins") |> html_response(200)
      assert html =~ "Brouillon sans titre"
    end

    test "the visibility toggle", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/fr/posts/new")

      assert has_element?(view, "[id$='-visibility-label']", "Visibilité")

      for label <- ["Public", "Instance", "Abonnés", "Privé"] do
        assert has_element?(view, "button[aria-pressed]", label)
      end
    end

    test "a post's visibility badge", %{conn: conn, person: person} do
      post_fixture(%{author_uri: person.uri, name: "Secret", visibility: :private})

      html = conn |> get("/fr/posts") |> html_response(200)
      assert html =~ "Privé"
      refute html =~ "Private"
    end

    test "a place's breadcrumb", %{conn: conn} do
      place = place_fixture(%{name: "Cafe"})

      [places, _place] =
        conn
        |> get("/fr" <> RevixWeb.CanonicalRoutes.place_path(place))
        |> html_response(200)
        |> LazyHTML.from_document()
        |> LazyHTML.query("script[type='application/ld+json']")
        |> LazyHTML.text()
        |> JSON.decode!()
        |> get_in(["breadcrumb", "itemListElement"])

      assert places["name"] == "Lieux"
      assert places["item"] == RevixWeb.CanonicalRoutes.absolute_url("/fr/places")
    end
  end
end
