defmodule RevixWeb.ApiV1.ReplyJSON do
  @moduledoc """
  App API bodies for replies: a conversation's, from the rows
  `Revix.Entries.Reader.get_replies/2` returns, or one just posted. A deleted
  reply shows only where it stood.
  """

  alias Revix.Entries.InlineImages
  alias RevixWeb.ApiV1.{ImageJSON, PersonJSON}

  def index(%{rows: rows, like_counts: counts, liked: liked, max_length: max_length}),
    do: %{replies: Enum.map(rows, &data(&1, counts, liked)), reply_max_length: max_length}

  @doc "One reply as its parent lists it, given with that parent loaded."
  def show(%{note: note, like_counts: counts, liked: liked}),
    do: data(%{note: note, in_reply_to_id: parent_id(note), depth: 0}, counts, liked)

  defp parent_id(%{in_reply_to: nil}), do: nil
  defp parent_id(%{in_reply_to: parent}), do: parent.id

  defp data(%{note: note} = row, counts, liked) do
    Map.merge(
      %{id: note.id, in_reply_to_id: row.in_reply_to_id, depth: row.depth},
      body(note, counts, liked)
    )
  end

  defp body(%{tombstoned_at: nil} = note, counts, liked) do
    %{
      deleted: false,
      author: PersonJSON.data(note.author),
      content_html:
        InlineImages.resolve(note.content_html, note.entry_images, &InlineImages.figure_html/1),
      published_at_utc: note.published_at_utc,
      published_at_local: note.published_at_local,
      published_tz: note.published_tz,
      images: Enum.map(note.entry_images, &ImageJSON.data(&1.image)),
      like_count: Map.get(counts, note.uri, 0),
      liked: note.uri in liked
    }
  end

  defp body(_deleted, _counts, _liked) do
    %{
      deleted: true,
      author: nil,
      content_html: nil,
      published_at_utc: nil,
      published_at_local: nil,
      published_tz: nil,
      images: [],
      like_count: 0,
      liked: false
    }
  end
end
