defmodule RevixWeb.TagsComponentTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Revix.Tags.Tag
  alias RevixWeb.TagsComponent

  @hiking %Tag{id: "hikingtag01", name: "Hiking", slug: "hiking", hashtag: "#hiking"}

  defp status(assigns) do
    assigns = Map.merge(%{tags: [], tag_query: "", tag_results: []}, assigns)

    render_component(&TagsComponent.tags_section/1, assigns)
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#tag-search-status[role=status]")
    |> LazyHTML.text()
    |> String.trim()
  end

  test "says when a search finds nothing to add" do
    # The typed tag is already chosen, so there's nothing to create either.
    assert status(%{tags: [@hiking], tag_query: "hiking"}) ==
             "No more tags match “hiking”."
  end

  test "stays quiet when a tag can be created or chosen" do
    assert status(%{}) == ""
    assert status(%{tag_query: "new"}) == ""
    assert status(%{tag_query: "hik", tag_results: [@hiking]}) == ""
    # An exact match is offered, so there's nothing to create, but it can be chosen.
    assert status(%{tag_query: "hiking", tag_results: [@hiking]}) == ""
  end

  test "the search box doesn't count as an unsaved change" do
    html =
      render_component(&TagsComponent.tags_section/1, tags: [], tag_query: "", tag_results: [])

    assert html
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#tag-search[data-unsaved-ignore]")
           |> Enum.count() == 1
  end
end
