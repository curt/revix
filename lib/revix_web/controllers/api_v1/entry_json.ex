defmodule RevixWeb.ApiV1.EntryJSON do
  @moduledoc """
  App API bodies for check-ins and posts, loaded with their preloads. HTML
  shows inline photos as figures with absolute URLs.
  """

  alias Revix.Entries.InlineImages
  alias RevixWeb.ApiV1.{ImageJSON, PersonJSON, PlaceJSON}

  def show(%{entry: entry}), do: data(entry)

  def index(%{entries: entries}), do: %{entries: Enum.map(entries, &data/1)}

  def data(entry) do
    %{
      id: entry.id,
      type: entry.type,
      uri: entry.uri,
      url: entry.url,
      draft: is_nil(entry.published_at_utc),
      visibility: entry.visibility,
      name: entry.name,
      content: entry.content,
      content_html:
        InlineImages.resolve(entry.content_html, entry.entry_images, &InlineImages.figure_html/1),
      published_at_utc: entry.published_at_utc,
      published_at_local: entry.published_at_local,
      published_tz: entry.published_tz,
      starts_at_utc: entry.starts_at_utc,
      starts_at_local: entry.starts_at_local,
      starts_tz: entry.starts_tz,
      images: Enum.map(entry.entry_images, &ImageJSON.data(&1.image)),
      tags: Enum.map(entry.tags, &%{id: &1.id, name: &1.name}),
      companions: for(%{person: %{} = person} <- entry.companions, do: PersonJSON.data(person))
    }
    |> Map.merge(places(entry))
  end

  defp places(%{type: :checkin} = checkin), do: %{place: PlaceJSON.data(checkin.place)}

  defp places(post),
    do: %{places: for(%{place: %{} = place} <- post.entry_places, do: PlaceJSON.data(place))}
end
