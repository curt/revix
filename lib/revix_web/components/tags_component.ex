defmodule RevixWeb.TagsComponent do
  @moduledoc """
  The tags section of entry and trace forms: search, add, create, and remove.
  """

  use RevixWeb, :html

  alias Revix.Tags.Tag

  @doc """
  Renders the tag search/add/create/remove section for entry and trace forms.
  The events it sends are handled by `RevixWeb.Live.TagForm.attach_tags/2`.
  """
  attr :tags, :list, required: true
  attr :tag_query, :string, required: true
  attr :tag_results, :list, required: true

  attr :saves_immediately, :boolean,
    default: false,
    doc: "true on edit pages, where adding or removing a tag is saved at once"

  def tags_section(assigns) do
    assigns = assign(assigns, :create_name, create_name(assigns))

    ~H"""
    <div id="tags-section">
      <h2 class="text-lg font-semibold mb-3">{gettext("Tags")}</h2>
      <p :if={@saves_immediately} class="text-sm text-base-content/70 mb-3" data-tags-save-now>
        {gettext("Tag changes save right away. You don't need to press Save.")}
      </p>

      <div id="tag-picker" class="relative" phx-hook="TagPicker">
        <label for="tag-search" class="label text-sm mb-1">{gettext("Find or create a tag")}</label>
        <input
          type="text"
          id="tag-search"
          name="tag_query"
          value={@tag_query}
          placeholder={gettext("Tag name...")}
          phx-change="search_tags"
          phx-debounce="300"
          autocomplete="off"
          enterkeyhint="done"
          aria-controls="tag-results"
          data-tag-search
          data-unsaved-ignore
          class="input input-bordered w-full"
        />
        <ul
          :if={@tag_results != [] or @create_name}
          id="tag-results"
          data-tag-query={@tag_query}
          aria-label={gettext("Matching tags")}
          class="absolute z-10 w-full bg-base-100 border border-base-300 rounded shadow-lg mt-1"
        >
          <li :for={tag <- @tag_results}>
            <button
              type="button"
              phx-click="add_tag"
              phx-value-id={tag.id}
              data-tag-result
              class="flex w-full items-center gap-2 px-3 py-2 text-left text-sm hover:bg-base-200 focus:bg-base-200 focus:outline-none"
            >
              <.icon name="hero-tag" class="w-4 h-4 text-base-content/60" />
              <span>{tag.name}</span>
            </button>
          </li>
          <li :if={@create_name}>
            <button
              type="button"
              phx-click="create_tag"
              phx-value-name={@create_name}
              data-tag-result
              data-tag-create
              class="flex w-full items-center gap-2 px-3 py-2 text-left text-sm hover:bg-base-200 focus:bg-base-200 focus:outline-none"
            >
              <.icon name="hero-plus" class="w-4 h-4 text-base-content/60" />
              <span>{gettext("Create “%{name}”", name: @create_name)}</span>
            </button>
          </li>
        </ul>
        <p id="tag-search-status" role="status" class="mt-1 text-sm text-base-content/70">
          <%= if no_matches?(@tag_query, @tag_results, @create_name) do %>
            {gettext("No more tags match “%{query}”.", query: String.trim(@tag_query))}
          <% end %>
        </p>
      </div>

      <div :if={@tags != []} class="flex flex-wrap gap-2 mt-3">
        <div :for={tag <- @tags} class="badge badge-lg gap-1" data-tag-chip={tag.id}>
          <span>{tag.name}</span>
          <button
            type="button"
            phx-click="remove_tag"
            phx-value-id={tag.id}
            aria-label={gettext("Remove tag %{name}", name: tag.name)}
            class="ml-1 hover:text-error"
          >
            &times;
          </button>
        </div>
      </div>
    </div>
    """
  end

  # Offer to create a tag unless one with the typed name's slug or hashtag is
  # already offered or chosen.
  defp create_name(%{tag_query: query, tag_results: results, tags: tags}) do
    name = String.trim(query || "")
    offer_name(name, Tag.slugify(name), Tag.hashtag_key(name), results ++ tags)
  end

  defp offer_name(_name, "", _hashtag, _offered), do: nil

  defp offer_name(name, slug, hashtag, offered),
    do: unless_taken(name, Enum.any?(offered, &(&1.slug == slug or same_hashtag?(&1, hashtag))))

  defp same_hashtag?(_tag, nil), do: false
  defp same_hashtag?(tag, hashtag), do: tag.hashtag == hashtag

  # Nothing to choose and nothing to create, e.g. the typed tag is already on.
  defp no_matches?(query, [], nil), do: String.trim(query || "") != ""
  defp no_matches?(_query, _results, _create_name), do: false

  defp unless_taken(name, false), do: name
  defp unless_taken(_name, true), do: nil
end
