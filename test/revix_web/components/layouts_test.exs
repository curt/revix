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
