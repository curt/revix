defmodule RevixWeb.TagComponents do
  @moduledoc "Tag chips on entry and trace pages and feed items."
  use RevixWeb, :html

  alias RevixWeb.CanonicalRoutes

  @doc """
  Links each tag to its page. They're plain `p-category` links: companions
  are also categories, but as nested h-cards.
  """
  attr :tags, :any, required: true, doc: "a list of tags, or a not-loaded association"
  attr :class, :string, default: nil
  attr :excluded_tag_id, :string, default: nil

  def tag_chips(%{tags: tags} = assigns) when is_list(tags) and tags != [] do
    {excluded, visible} =
      Enum.split_with(
        tags,
        &(assigns.excluded_tag_id && Map.get(&1, :id) == assigns.excluded_tag_id)
      )

    assigns = assign(assigns, excluded: excluded, visible: visible)

    ~H"""
    <data :for={tag <- @excluded} class="p-category" value={tag.name}></data>
    <ul :if={@visible != []} class={["flex flex-wrap gap-1", @class]} aria-label="Tags">
      <li :for={tag <- @visible}>
        <a href={CanonicalRoutes.tag_path(tag)} class="p-category badge badge-outline badge-sm">
          {tag.name}
        </a>
      </li>
    </ul>
    """
  end

  def tag_chips(assigns), do: ~H""
end
