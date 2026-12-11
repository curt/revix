defmodule RevixWeb.LayoutsTest do
  use ExUnit.Case, async: true
  use Phoenix.Component

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias Revix.People.Person
  alias Revix.People.Scope

  defp render_app(scope) do
    assigns = %{scope: scope, site: %Revix.Sites.Site{title: "Trail Log"}}

    ~H"""
    <RevixWeb.Layouts.app flash={%{}} current_scope={@scope} site={@site}>page</RevixWeb.Layouts.app>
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

  test "theme controls name each mode and expose the selected one" do
    doc = render_app(nil)
    buttons = LazyHTML.query(doc, "button[data-phx-theme]")

    assert LazyHTML.attribute(buttons, "aria-label") == [
             "System theme",
             "Light theme",
             "Dark theme"
           ]

    assert LazyHTML.attribute(buttons, "aria-pressed") == ["true", "false", "false"]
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
             "Pings",
             "Fetch",
             "Site",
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
             {"/settings/blocks", "Blocks"},
             {"/settings/tokens", "Tokens"}
           ]

    assert menu_group(doc, "Settings") == [
             {"/people/settings", "Profile"},
             {"/settings/notifications", "Notifications"}
           ]
  end

  test "only the owner sees the Admin group" do
    for role <- [:contributor, :user] do
      doc = render_app(scope(role: role))
      assert menu_group(doc, "Admin") == nil, "#{role} sees Admin"

      assert menu_group(doc, "Settings") == [
               {"/people/settings", "Profile"},
               {"/settings/notifications", "Notifications"}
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

  test "the site title links home" do
    doc = render_app(nil)
    assert doc |> LazyHTML.query("nav a[href='/']") |> LazyHTML.text() =~ "Trail Log"
  end

  test "the menu has no Home link, since the site title links home" do
    doc = render_app(nil)
    assert doc |> LazyHTML.query(".menu a[href='/']") |> Enum.to_list() == []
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
end
