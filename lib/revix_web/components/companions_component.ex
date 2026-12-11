defmodule RevixWeb.CompanionsComponent do
  @moduledoc """
  The companions section of entry forms: search, add, and remove.
  """

  use RevixWeb, :html

  @doc """
  Renders the companions search/add/remove section.

  Expects companions to be a list of maps with keys:
    %{uri: string, display_name: string | nil, username: string | nil, avatar_url: string | nil}
  """
  attr :companions, :list, required: true
  attr :companion_query, :string, required: true
  attr :companion_results, :list, required: true

  attr :saves_immediately, :boolean,
    default: false,
    doc: "true on edit pages, where adding or removing a companion is saved at once"

  def companions_section(assigns) do
    ~H"""
    <div>
      <h2 class="text-lg font-semibold mb-3">{gettext("Companions")}</h2>
      <p class="text-sm text-base-content/70 mb-3">{gettext("Who was with you?")}</p>
      <p :if={@saves_immediately} class="text-sm text-base-content/70 mb-3" data-saves-immediately>
        {gettext("Companion changes save right away. You don't need to press Save.")}
      </p>

      <div id="companion-picker" class="relative" phx-hook="CompanionPicker">
        <label for="companion-search" class="label text-sm mb-1">{gettext("Search people")}</label>
        <input
          type="text"
          id="companion-search"
          name="companion_query"
          value={@companion_query}
          placeholder={gettext("Search by name or URI...")}
          phx-change="search_companions"
          phx-debounce="300"
          autocomplete="off"
          enterkeyhint="done"
          aria-controls="companion-results"
          data-companion-search
          data-unsaved-ignore
          class="input input-bordered w-full"
        />
        <ul
          :if={@companion_results != []}
          id="companion-results"
          data-companion-query={@companion_query}
          aria-label={gettext("Matching people")}
          class="absolute z-10 w-full bg-base-100 border border-base-300 rounded shadow-lg mt-1"
        >
          <li :for={person <- @companion_results}>
            <button
              type="button"
              phx-click="add_companion"
              phx-value-uri={person.uri}
              data-companion-result
              class="flex w-full items-center gap-2 px-3 py-2 text-left text-sm hover:bg-base-200 focus:bg-base-200 focus:outline-none"
            >
              <img
                :if={person.avatar_url}
                src={person.avatar_url}
                class="w-6 h-6 rounded-full object-cover"
                alt=""
              />
              <.icon
                :if={!person.avatar_url}
                name="hero-user-circle"
                class="w-6 h-6 text-base-content/40"
              />
              <span>{companion_name(person)}</span>
            </button>
          </li>
        </ul>
        <p id="companion-search-status" role="status" class="mt-1 text-sm text-base-content/70">
          <%= if no_matches?(@companion_query, @companion_results) do %>
            {gettext("No people match “%{query}”.", query: String.trim(@companion_query))}
          <% end %>
        </p>
      </div>

      <div :if={@companions != []} class="flex flex-wrap gap-2 mt-3">
        <div :for={companion <- @companions} class="badge badge-lg gap-1">
          <img
            :if={companion.avatar_url}
            src={companion.avatar_url}
            class="w-4 h-4 rounded-full object-cover"
            alt=""
          />
          <.icon
            :if={!companion.avatar_url}
            name="hero-user-circle"
            class="w-4 h-4 text-base-content/40"
          />
          <span>{companion_name(companion)}</span>
          <button
            type="button"
            phx-click="remove_companion"
            phx-value-uri={companion.uri}
            aria-label={gettext("Remove %{name}", name: companion_name(companion))}
            class="ml-1 hover:text-error"
          >
            &times;
          </button>
        </div>
      </div>
    </div>
    """
  end

  defp companion_name(person), do: person.display_name || person.username || person.uri

  defp no_matches?(query, []), do: String.trim(query || "") != ""
  defp no_matches?(_query, _results), do: false
end
