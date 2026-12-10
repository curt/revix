defmodule RevixWeb.EntryHistoryHTML do
  use RevixWeb, :html

  alias RevixWeb.EntryPhotoComponents

  embed_templates "entry_history_html/*"

  @labels [
    name: "title",
    content: "text",
    time: "time",
    place: "place",
    places: "places",
    tags: "tags",
    companions: "companions"
  ]

  @doc "What a revision changed, in words: \"Original\" for the first."
  def changes_label([]), do: "Original"
  def changes_label(changes), do: "Changed " <> Enum.map_join(changes, ", ", &@labels[&1])

  @doc "A revision's content, with the entry's photos in place."
  def revision_content(entry, snapshot),
    do:
      EntryPhotoComponents.content_with_photos(%{entry | content_html: snapshot["content_html"]})

  def entry_label(:checkin), do: "check-in"
  def entry_label(:post), do: "post"

  def person_name(person), do: person.display_name || person.username || person.uri
end
