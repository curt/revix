defmodule RevixWeb.TagPage do
  @moduledoc """
  The tag page, shared by `RevixWeb.TagController` (signed-out visitors) and
  `RevixWeb.TagFeedLive` (signed-in people, who get infinite scroll): what it
  loads, its GeoJSON, and its markup.
  """
  use RevixWeb, :html

  import RevixWeb.ActivityComponents, only: [activity_feed: 1, author_hcard: 1]
  import RevixWeb.TraceComponents, only: [map_traces: 1, trace_list: 1, kind_label: 1]

  alias Revix.Repo
  alias Revix.Tags
  alias RevixWeb.CanonicalRoutes

  # Lines drawn on the map, like a place page's.
  @map_trace_limit 5

  @doc "Everything the page shows except its entries."
  def page_assigns(tag, scope) do
    tag = Repo.preload(tag, :author)
    traces = Tags.list_traces_for_tag(tag)
    places = Tags.list_places_for_tag(tag)

    %{
      tag: tag,
      can_edit: Tags.can_edit?(scope, tag),
      traces: traces,
      places: places,
      others: Tags.list_same_slug_tags(tag),
      map_traces: traces |> Enum.take(@map_trace_limit) |> map_traces(),
      show_map: places != [] or traces != []
    }
  end

  def page_title(tag, site), do: "#{tag.name} · #{site.title}"

  def head_links(tag) do
    [
      %{rel: "canonical", href: CanonicalRoutes.tag_url(tag)},
      %{
        rel: "alternate",
        type: "application/atom+xml",
        href: CanonicalRoutes.tag_feed_atom_url(tag.id)
      },
      %{
        rel: "alternate",
        type: "application/rss+xml",
        href: CanonicalRoutes.tag_feed_rss_url(tag.id)
      }
    ]
  end

  @doc "A pin for each place on the page, and for each waypoint of its traces."
  def geo_features(tag) do
    place_features(Tags.list_places_for_tag(tag)) ++
      waypoint_features(Tags.list_waypoints_for_tag(tag))
  end

  defp place_features(places) do
    Enum.map(places, fn place ->
      Map.merge(place.coordinates, %{properties: %{name: place.name, url: place.url}})
    end)
  end

  defp waypoint_features(waypoints) do
    Enum.map(waypoints, fn waypoint ->
      Map.merge(waypoint.coordinates, %{
        properties: %{
          name: waypoint.name || kind_label(waypoint.kind),
          url: ~p"/traces/#{waypoint.trace.id}",
          link_text: waypoint.trace.name
        }
      })
    end)
  end

  attr :tag, :map, required: true
  attr :can_edit, :boolean, required: true
  attr :activities, :list, required: true
  attr :has_more, :boolean, default: false
  attr :traces, :list, required: true
  attr :places, :list, required: true
  attr :others, :list, required: true
  attr :map_traces, :list, required: true
  attr :show_map, :boolean, required: true

  def tag_page(assigns) do
    ~H"""
    <div class="mx-auto max-w-7xl">
      <.header>
        <span class="inline-flex items-center gap-2">
          <.icon name="hero-tag" class="w-6 h-6 text-base-content/60" />{@tag.name}
        </span>
        <:subtitle :if={@tag.author}>
          A tag by <.author_hcard author={@tag.author} />
        </:subtitle>
        <:actions>
          <.icon_link href={CanonicalRoutes.tag_feed_rss_url(@tag.id)} icon="hero-rss">
            RSS
          </.icon_link>
          <.icon_link :if={@can_edit} navigate={~p"/tags/#{@tag.id}/edit"} icon="hero-pencil">
            Edit
          </.icon_link>
        </:actions>
      </.header>

      <div :if={@tag.content_html} class="content my-4">{raw(@tag.content_html)}</div>

      <.map :if={@show_map} traces={@map_traces} />

      <section id="tag-entries">
        <p
          :if={@activities == [] and @traces == []}
          class="my-6 text-base-content/70"
        >
          Nothing has this tag yet.
        </p>
        <.activity_feed
          :if={@activities != []}
          activities={@activities}
          has_more={@has_more}
          name={@tag.name}
        />
        <div :if={@activities == []} class="h-feed">
          <data class="p-name" value={@tag.name}></data>
        </div>
      </section>

      <section id="tag-traces">
        <.trace_list traces={@traces} title="Traces" />
      </section>

      <section :if={@places != []} id="tag-places" class="my-4 text-sm">
        <h2 class="mt-0 mb-1 text-sm font-semibold text-base-content">Places</h2>
        <ul class="flex flex-wrap gap-x-4 gap-y-1">
          <li :for={place <- @places}><a href={place.url}>{place.name}</a></li>
        </ul>
      </section>

      <section :if={@others != []} id="tag-others" class="my-4 text-sm">
        <h2 class="mt-0 mb-1 text-sm font-semibold text-base-content">
          Other people's “{@tag.name}”
        </h2>
        <ul class="flex flex-wrap gap-x-4 gap-y-1">
          <li :for={other <- @others}>
            <a href={CanonicalRoutes.tag_path(other)}>
              {other.name}
              <span :if={other.author} class="text-base-content/60">
                by {other.author.display_name || other.author.username}
              </span>
            </a>
          </li>
        </ul>
      </section>
    </div>
    """
  end
end
