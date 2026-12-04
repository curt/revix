defmodule RevixWeb.TagComponentsTest do
  use RevixWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias RevixWeb.TagComponents

  @tags [%{id: "abc", slug: "hiking", name: "Hiking"}, %{id: "def", slug: "edit", name: "Edit"}]

  describe "tag_chips/1" do
    test "links each tag to its page as a p-category" do
      html = render_component(&TagComponents.tag_chips/1, tags: @tags)
      doc = LazyHTML.from_fragment(html)

      links = LazyHTML.query(doc, "a.p-category")
      assert Enum.map(links, &LazyHTML.text/1) |> Enum.map(&String.trim/1) == ["Hiking", "Edit"]
      assert LazyHTML.attribute(links, "href") == ["/tags/abc/hiking", "/tags/def"]
      assert LazyHTML.query(doc, ".h-card") |> Enum.count() == 0
    end

    test "renders nothing without tags" do
      assert render_component(&TagComponents.tag_chips/1, tags: []) |> String.trim() == ""
    end

    test "renders nothing when tags weren't loaded" do
      not_loaded = %Ecto.Association.NotLoaded{}
      assert render_component(&TagComponents.tag_chips/1, tags: not_loaded) |> String.trim() == ""
    end
  end
end
