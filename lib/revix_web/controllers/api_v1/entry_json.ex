defmodule RevixWeb.ApiV1.EntryJSON do
  @moduledoc """
  App API bodies for check-ins, posts and notes, loaded with their preloads,
  and with their `Revix.Entries.Engagement`. HTML shows inline photos as
  figures with absolute URLs.
  """

  alias Revix.Entries.InlineImages
  alias RevixWeb.ApiV1.{ImageJSON, PersonJSON, PlaceJSON}

  def show(%{entry: entry, engagement: engagement}), do: data(entry, engagement)

  def index(%{entries: entries, engagement: engagement}),
    do: %{entries: Enum.map(entries, &data(&1, engagement))}

  def timeline(%{next_cursor: next_cursor} = assigns),
    do: assigns |> index() |> Map.put(:next_cursor, next_cursor)

  defp data(entry, engagement) do
    %{
      id: entry.id,
      type: entry.type,
      uri: entry.uri,
      url: entry.url,
      author: PersonJSON.data(entry.author),
      draft: draft?(entry),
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
    |> Map.merge(Map.fetch!(engagement, entry.uri))
  end

  # Another server may send a note without a date.
  defp draft?(%{origin: :local, published_at_utc: nil}), do: true
  defp draft?(_entry), do: false

  defp places(%{type: :checkin} = checkin), do: %{place: PlaceJSON.data(checkin.place)}

  defp places(post),
    do: %{places: for(%{place: %{} = place} <- post.entry_places, do: PlaceJSON.data(place))}
end
