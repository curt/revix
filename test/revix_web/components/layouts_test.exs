defmodule RevixWeb.LayoutsTest do
  use ExUnit.Case, async: true
  use Phoenix.Component

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias Revix.People.Person
  alias Revix.People.Scope

  # Components render inside a request, where RevixWeb.Plugs.PutLocale has run.
  setup do
    RevixWeb.Locale.put("en")
  end

  defp render_app(scope, current_path \\ "/") do
    assigns = %{
      scope: scope,
      site: %Revix.Sites.Site{title: "Trail Log"},
      current_path: current_path
    }

    ~H"""
    <RevixWeb.Layouts.app flash={%{}} current_scope={@scope} site={@site} current_path={@current_path}>
      page
    </RevixWeb.Layouts.app>
    """
    |> rendered_to_string()
    |> LazyHTML.from_fragment()
  end

  defp scope(attrs),
    do: Scope.for_person(struct(%Person{role: :user, uri: "u", email: "ada@example.com"}, attrs))

  test "the menu button has an accessible name" do
    doc = render_app(nil)

    assert doc
           |> LazyHTML.query("nav button[aria-expanded=false][aria-controls=site-menu]")
           |> LazyHTML.attribute("aria-label") == [
             "Menu"
           ]

    assert [_] = doc |> LazyHTML.query("#site-menu[hidden]") |> Enum.to_list()
  end

  describe "language menu" do
    defp language_links(doc) do
      doc
      |> LazyHTML.query("#language-menu a[data-locale-choice]")
      |> Enum.map(fn link ->
        %{
          href: link |> LazyHTML.attribute("href") |> hd(),
          hreflang: link |> LazyHTML.attribute("hreflang") |> hd(),
          current: link |> LazyHTML.attribute("aria-current") |> List.first(),
          text: link |> LazyHTML.text() |> String.trim()
        }
      end)
    end

    test "links the current page in every language, named in that language" do
      assert language_links(render_app(nil, "/posts/abc")) == [
               %{href: "/posts/abc", hreflang: "en", current: "true", text: "English"},
               %{href: "/fr/posts/abc", hreflang: "fr", current: nil, text: "Français"}
             ]
    end

    test "marks the current locale from a localized path" do
      RevixWeb.Locale.put("fr")

      assert [%{href: "/@ada", current: nil}, %{href: "/fr/@ada", current: "true"}] =
               language_links(render_app(nil, "/fr/@ada"))
    end

    test "links the home page in each language without a current path" do
      assert [%{href: "/?locale=en"}, %{href: "/fr"}] = language_links(render_app(nil, nil))
    end

    test "keeps the home page's query alongside the saved choice" do
      assert [%{href: "/?page=2&locale=en"}, %{href: "/fr?page=2"}] =
               language_links(render_app(nil, "/fr?page=2"))
    end
  end

  test "theme controls name each mode and expose the selected one" do
    doc = render_app(nil)
    buttons = LazyHTML.query(doc, "button[data-phx-theme]")

    assert Enum.map(buttons, &String.trim(LazyHTML.text(&1))) == [
             "System theme",
             "Light theme",
             "Dark theme"
           ]

    assert LazyHTML.attribute(buttons, "aria-pressed") == ["true", "false", "false"]
  end

  test "theme controls sit in a dropdown named Theme" do
    doc = render_app(nil)

    assert doc |> LazyHTML.query("#theme-menu summary") |> LazyHTML.attribute("aria-label") ==
             ["Theme"]

    assert doc |> LazyHTML.query("#theme-menu button[data-phx-theme]") |> Enum.count() == 3
  end

  test "header controls run language, avatar, then theme" do
    doc = render_app(scope(display_name: "Ada"))

    ids =
      doc
      |> LazyHTML.query(".navbar-end > ul > li")
      |> Enum.map(fn li ->
        cond do
          Enum.any?(LazyHTML.query(li, "#language-menu")) -> :language
          Enum.any?(LazyHTML.query(li, ".avatar")) -> :avatar
          Enum.any?(LazyHTML.query(li, "#theme-menu")) -> :theme
          true -> :other
        end
      end)
      |> Enum.reject(&(&1 == :other))

    assert ids == [:language, :avatar, :theme]
  end

  # Attributes the browser changes must survive LiveView patches of the header.
  defp ignored_attrs(doc, selector) do
    doc
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute("phx-mounted")
    |> Enum.map(fn json ->
      for ["ignore_attrs", %{"attrs" => attrs}] <- Jason.decode!(json), attr <- attrs, do: attr
    end)
  end

  test "LiveView patches keep the menu state the browser set" do
    doc = render_app(nil)

    assert ignored_attrs(doc, "nav button[aria-controls=site-menu]") == [["aria-expanded"]]
    assert ignored_attrs(doc, "#site-menu") == [["hidden"]]
  end

  test "LiveView patches keep the theme the browser marked as pressed" do
    doc = render_app(nil)

    assert ignored_attrs(doc, "button[data-phx-theme]") ==
             [["aria-pressed"], ["aria-pressed"], ["aria-pressed"]]
  end

  defp js_ops(doc, selector, attr) do
    doc |> LazyHTML.query(selector) |> LazyHTML.attribute(attr) |> Enum.map(&Jason.decode!/1)
  end

  defp op_targets(ops, kind), do: for([^kind, %{"to" => to}] <- ops, do: to)

  test "flash notices sit below the header and above maps" do
    [class] = nil |> render_app() |> LazyHTML.query("#flash-group") |> LazyHTML.attribute("class")

    assert ~w(toast toast-top top-16 z-[1100]) -- String.split(class) == []
  end

  test "a hidden notice appears while the live connection is lost" do
    doc = render_app(nil)

    assert [_] = doc |> LazyHTML.query("#client-error[hidden][role=alert]") |> Enum.to_list()
    assert doc |> LazyHTML.query("#client-error") |> LazyHTML.text() =~ "can't find the internet"

    [disconnected] = js_ops(doc, "#client-error", "phx-disconnected")
    assert op_targets(disconnected, "show") == [".phx-client-error #client-error"]
    assert ["remove_attr", %{"attr" => "hidden"}] in disconnected

    [connected] = js_ops(doc, "#client-error", "phx-connected")
    assert op_targets(connected, "hide") == ["#client-error"]
    assert ["set_attr", %{"attr" => ["hidden", ""]}] in connected
  end

  test "a hidden notice appears while the server is unreachable" do
    doc = render_app(nil)

    assert [_] = doc |> LazyHTML.query("#server-error[hidden][role=alert]") |> Enum.to_list()
    assert doc |> LazyHTML.query("#server-error") |> LazyHTML.text() =~ "Something went wrong"

    [disconnected] = js_ops(doc, "#server-error", "phx-disconnected")
    assert op_targets(disconnected, "show") == [".phx-server-error #server-error"]
    assert ["remove_attr", %{"attr" => "hidden"}] in disconnected

    [connected] = js_ops(doc, "#server-error", "phx-connected")
    assert op_targets(connected, "hide") == ["#server-error"]
    assert ["set_attr", %{"attr" => ["hidden", ""]}] in connected
  end

  defp menu_link_texts(doc) do
    doc
    |> LazyHTML.query("#site-menu a")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
    |> Enum.reject(&(&1 == ""))
  end

  defp links(node) do
    for a <- LazyHTML.query(node, "a"),
        do: {a |> LazyHTML.attribute("href") |> hd(), a |> LazyHTML.text() |> String.trim()}
  end

  # The links under a menu heading such as "Settings", or nil without it.
  defp menu_group(doc, heading) do
    doc
    |> LazyHTML.query("#site-menu > li")
    |> Enum.find(fn li ->
      li |> LazyHTML.query("span") |> Enum.any?(&(LazyHTML.text(&1) == heading))
    end)
    |> then(&(&1 && links(&1)))
  end

  defp new_links(doc) do
    for a <- LazyHTML.query(doc, "#site-menu a[aria-label]"),
        do:
          {a |> LazyHTML.attribute("aria-label") |> hd(), a |> LazyHTML.attribute("href") |> hd()}
  end

  test "the owner's menu lists every page in order" do
    assert menu_link_texts(render_app(scope(role: :owner))) == [
             "Posts",
             "Check-ins",
             "Places",
             "Traces",
             "Following",
             "Profile",
             "Notifications",
             "Apps",
             "Pings",
             "Fetch",
             "Site",
             "People",
             "Blocks",
             "Tokens",
             "Credits",
             "Sign out"
           ]
  end

  test "the signed-out menu lists public pages and sign-in" do
    assert menu_link_texts(render_app(nil)) ==
             ["Posts", "Check-ins", "Places", "Traces", "Credits", "Sign in"]
  end

  test "the owner's site tools sit under Admin, apart from personal settings" do
    doc = render_app(scope(role: :owner))

    assert menu_group(doc, "Admin") == [
             {"/pings", "Pings"},
             {"/fetch", "Fetch"},
             {"/settings/site", "Site"},
             {"/settings/people", "People"},
             {"/settings/blocks", "Blocks"},
             {"/settings/tokens", "Tokens"}
           ]

    assert menu_group(doc, "Settings") == [
             {"/people/settings", "Profile"},
             {"/settings/notifications", "Notifications"},
             {"/settings/apps", "Apps"}
           ]
  end

  test "only the owner sees the Admin group" do
    for role <- [:contributor, :user] do
      doc = render_app(scope(role: role))
      assert menu_group(doc, "Admin") == nil, "#{role} sees Admin"

      assert menu_group(doc, "Settings") == [
               {"/people/settings", "Profile"},
               {"/settings/notifications", "Notifications"},
               {"/settings/apps", "Apps"}
             ]
    end
  end

  test "plus links create what each role may create" do
    assert new_links(render_app(scope(role: :owner))) == [
             {"New post", "/posts/new"},
             {"New check-in", "/checkins/new"},
             {"New place", "/places/new"},
             {"Upload trace", "/traces/new"}
           ]

    assert new_links(render_app(scope(role: :contributor))) ==
             [{"New check-in", "/checkins/new"}, {"Upload trace", "/traces/new"}]

    assert new_links(render_app(scope(role: :user))) == [{"New check-in", "/checkins/new"}]
    assert new_links(render_app(nil)) == []
  end

  test "signing out sends a DELETE; other menu links are plain" do
    doc = render_app(scope(role: :owner))

    assert doc |> LazyHTML.query("#site-menu a[data-method]") |> Enum.map(&links_with_method/1) ==
             [{"/people/signout", "delete"}]
  end

  defp links_with_method(a),
    do: {a |> LazyHTML.attribute("href") |> hd(), a |> LazyHTML.attribute("data-method") |> hd()}

  test "the site title links home" do
    doc = render_app(nil)
    assert doc |> LazyHTML.query("nav a[href='/']") |> LazyHTML.text() =~ "Trail Log"
  end

  test "the menu has no Home link, since the site title links home" do
    doc = render_app(nil)
    assert doc |> LazyHTML.query("#site-menu a[href='/']") |> Enum.to_list() == []
    assert doc |> LazyHTML.query("nav a[href='/']") |> LazyHTML.text() == "Trail Log"
  end

  test "the header names you by display name, never your email" do
    html = render_app(scope(display_name: "Ada", username: "ada")) |> LazyHTML.to_html()
    assert html =~ "Ada"
    refute html =~ "ada@example.com"
  end

  test "the header falls back to @username without a display name" do
    html = render_app(scope(display_name: nil, username: "ada")) |> LazyHTML.to_html()
    assert html =~ "@ada"
    refute html =~ "ada@example.com"
  end

  test "the header shows no name, and still no email, without a display name or username" do
    html = render_app(scope(display_name: nil, username: nil)) |> LazyHTML.to_html()
    refute html =~ "ada@example.com"
  end

  describe "head_links/2" do
    @base RevixWeb.Endpoint.url()

    test "points the canonical link at the page in the current locale" do
      RevixWeb.Locale.put("fr")
      links = [%{rel: "canonical", href: @base <> "/posts/abc"}, %{rel: "x", href: "/feed"}]

      assert [
               %{rel: "canonical", href: canonical},
               %{rel: "x", href: "/feed"} | _alternates
             ] = RevixWeb.Layouts.head_links(links, "/fr/posts/abc")

      assert canonical == @base <> "/fr/posts/abc"
    end

    test "adds an alternate per locale and the default as x-default" do
      assert RevixWeb.Layouts.head_links([], "/fr/posts/abc") == [
               %{rel: "alternate", hreflang: "en", href: @base <> "/posts/abc"},
               %{rel: "alternate", hreflang: "fr", href: @base <> "/fr/posts/abc"},
               %{rel: "alternate", hreflang: "x-default", href: @base <> "/posts/abc"}
             ]
    end

    test "builds the alternates from the canonical page, keeping its query" do
      RevixWeb.Locale.put("fr")
      links = [%{rel: "canonical", href: @base <> "/@curt?page=2"}]

      assert [_canonical | alternates] = RevixWeb.Layouts.head_links(links, "/fr/people/abc")

      assert alternates == [
               %{rel: "alternate", hreflang: "en", href: @base <> "/@curt?page=2"},
               %{rel: "alternate", hreflang: "fr", href: @base <> "/fr/@curt?page=2"},
               %{rel: "alternate", hreflang: "x-default", href: @base <> "/@curt?page=2"}
             ]
    end

    test "treats a canonical URL without a path as the home page" do
      links = [%{rel: "canonical", href: @base}]

      assert [_canonical, %{hreflang: "en", href: en}, %{hreflang: "fr", href: fr} | _] =
               RevixWeb.Layouts.head_links(links, "/posts")

      assert {en, fr} == {@base <> "/", @base <> "/fr"}
    end

    test "adds no alternates without a current path" do
      assert RevixWeb.Layouts.head_links([%{rel: "x", href: "/y"}], nil) == [
               %{rel: "x", href: "/y"}
             ]
    end
  end

  describe "head_meta/1 and json_ld/1" do
    @base RevixWeb.Endpoint.url()

    test "move og:url to the current locale, like the canonical link" do
      RevixWeb.Locale.put("fr")
      meta = [{"og:url", @base <> "/posts/abc"}, {"og:title", "/posts/abc"}]

      assert RevixWeb.Layouts.head_meta(meta) == [
               {"og:url", @base <> "/fr/posts/abc"},
               {"og:title", "/posts/abc"}
             ]
    end

    test "move the JSON-LD's local page URLs to the current locale" do
      RevixWeb.Locale.put("fr")

      data = %{
        "url" => @base <> "/posts/abc",
        "mainEntityOfPage" => @base <> "/posts/abc",
        "image" => [@base <> "/uploads/a.jpg"],
        "author" => %{"url" => @base <> "/@ada"},
        "contentLocation" => [
          %{"url" => @base <> "/places/pl", "sameAs" => "https://www.openstreetmap.org/node/1"}
        ],
        "mainEntity" => %{"url" => "https://elsewhere.example/@bob"}
      }

      assert RevixWeb.Layouts.json_ld(data) == %{
               data
               | "url" => @base <> "/fr/posts/abc",
                 "mainEntityOfPage" => @base <> "/fr/posts/abc",
                 "author" => %{"url" => @base <> "/fr/@ada"},
                 "contentLocation" => [
                   %{
                     "url" => @base <> "/fr/places/pl",
                     "sameAs" => "https://www.openstreetmap.org/node/1"
                   }
                 ]
             }
    end

    test "leave pages in the default locale and missing data alone" do
      RevixWeb.Locale.put("en")

      assert RevixWeb.Layouts.head_meta([{"og:url", @base <> "/posts"}]) == [
               {"og:url", @base <> "/posts"}
             ]

      assert RevixWeb.Layouts.json_ld(%{"url" => @base <> "/posts"}) == %{
               "url" => @base <> "/posts"
             }

      assert RevixWeb.Layouts.head_meta(nil) == []
      assert RevixWeb.Layouts.json_ld(nil) == nil
    end
  end
end
