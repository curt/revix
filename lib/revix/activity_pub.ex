defmodule Revix.ActivityPub do
  @moduledoc """
  Converts local records into ActivityStreams JSON. Inbound activities are read
  by the workers that handle them.
  """

  alias Revix.Ecto.Base58Id
  alias Revix.Entries.Display
  alias Revix.Entries.Entry
  alias Revix.Entries.InlineImages
  alias Revix.People.Person
  alias Revix.Snippet
  alias Revix.Tags.Tag
  alias Revix.Uploaders.Image

  @as_context "https://www.w3.org/ns/activitystreams"
  @schema_context %{"schema" => "https://schema.org/", "sameAs" => "schema:sameAs"}
  @attachment_name_max 160
  @attachment_summary_max 1024
  @public "https://www.w3.org/ns/activitystreams#Public"

  def contextify(map) do
    Map.put(map, "@context", [@as_context, @schema_context])
  end

  # A fresh random suffix per call: a timestamp id collides when two updates
  # land in the same second, and receiving servers drop duplicates by id.
  def update_activity_id(object_uri) when is_binary(object_uri) do
    object_uri <> "#update-" <> Base58Id.autogenerate()
  end

  # Likewise: every Accept of a follow has the same URL, so a re-follow's would
  # be dropped as a duplicate.
  def accept_activity_id(follow_id),
    do: Revix.URLs.accept_uri(follow_id) <> "#" <> Base58Id.autogenerate()

  def to_follow_activity(%Revix.Follows.Follow{} = follow) do
    %{
      "type" => "Follow",
      "id" => follow.uri,
      "actor" => follow.follower_uri,
      "object" => follow.following_uri
    }
  end

  def to_like_activity(%Revix.Likes.Like{} = like) do
    %{
      "type" => "Like",
      "id" => like.like_uri,
      "actor" => like.author_uri,
      "object" => like.object_uri
    }
  end

  def to_accept_follow_activity(%Revix.Follows.Follow{} = follow) do
    %{
      "type" => "Accept",
      "id" => Revix.URLs.accept_uri(follow.id),
      "actor" => follow.following_uri,
      "object" => to_follow_activity(follow)
    }
  end

  # The Undo's id is a fragment of the undone activity's id, which keeps it
  # on this host and dereferenceable.
  def to_undo_activity(%{"id" => id, "actor" => actor} = activity) do
    %{"type" => "Undo", "id" => id <> "#undo", "actor" => actor, "object" => activity}
  end

  @doc """
  `{to, cc}` addressing for an entry. Public entries go `to` Public with
  followers in `cc`; any other visibility goes to followers only, never Public:
  the `:audience_author`'s when set (a reply under a non-public root), else the
  author's. Expects `:author` to be preloaded.
  """
  def activity_audience(%{visibility: :public, author: %Person{id: id}}),
    do: {[@public], [Revix.URLs.person_followers_url(id)]}

  def activity_audience(%{audience_author: %Person{id: id}}),
    do: {[Revix.URLs.person_followers_url(id)], []}

  def activity_audience(%{author: %Person{id: id}}),
    do: {[Revix.URLs.person_followers_url(id)], []}

  def to_person_activity(%Person{} = person) do
    %{
      "followers" => Revix.URLs.person_followers_url(person.id),
      "following" => Revix.URLs.person_following_url(person.id),
      "id" => person.uri,
      "name" => person.display_name || "Someone",
      "preferredUsername" => person.username || person.id,
      "inbox" => Revix.URLs.person_inbox_url(person.id),
      "liked" => Revix.URLs.person_liked_url(person.id),
      "outbox" => Revix.URLs.person_outbox_url(person.id),
      "type" => "Person",
      "url" => person.url
    }
    |> maybe_add_public_key(person)
    |> maybe_add_icon(person)
    |> maybe_add_summary(person)
  end

  # The tagline federates as the actor's `summary` — the HTML rendering, since
  # that's what remote servers expect in the field they render as a profile bio.
  defp maybe_add_summary(map, %Person{summary_html: nil}), do: map
  defp maybe_add_summary(map, %Person{summary_html: ""}), do: map

  defp maybe_add_summary(map, %Person{summary_html: html}) do
    Map.put(map, "summary", html)
  end

  def to_place_activity(%Revix.Places.Place{} = place) do
    place_to_map(place.uri, place)
    |> maybe_add_content(place)
  end

  def to_post_activity(%Revix.Entries.Entry{} = post) do
    note_base(post)
    |> add_display_content(post)
    |> maybe_add_name(post)
    |> maybe_add_post_locations(post)
    |> add_tags([], post)
  end

  def to_checkin_activity(%Revix.Entries.Entry{} = checkin) do
    note_base(checkin)
    |> add_display_content(checkin)
    |> Map.put("startTime", format_datetime(checkin.starts_at_utc))
    |> add_tags([%{"type" => "Hashtag", "name" => "#checkin"}], checkin)
    |> maybe_add_place(checkin)
  end

  @doc """
  The Note for a local reply. `remote_parent`, from
  `Revix.Entries.Conversations.remote_parent/1`, is the entry it replies to when that
  came from another server: its author is then cc'd and mentioned, so their
  server takes the reply in and tells them about it.
  """
  def to_note_activity(%Revix.Entries.Entry{} = note, remote_parent \\ nil) do
    note_base(note)
    |> maybe_add_note_content(note)
    |> maybe_add_in_reply_to(note)
    |> maybe_address_parent_author(remote_parent)
  end

  defp maybe_address_parent_author(map, nil), do: map

  defp maybe_address_parent_author(map, %Revix.Entries.Entry{author_uri: uri} = parent) do
    map
    |> Map.update!("cc", &(&1 ++ [uri]))
    |> put_tag([
      %{"type" => "Mention", "href" => uri, "name" => mention_name(parent.author, uri)}
    ])
  end

  # The handle is guessed from the actor URI's host, as this site's own pages
  # show remote handles. A server whose accounts live on another domain than
  # its actors (example.org handles, social.example.org actors) gets the wrong
  # domain here; that only affects the displayed name, since servers match a
  # Mention by its `href`. Getting it right would take a WebFinger lookup.
  defp mention_name(%Person{username: username}, uri) when is_binary(username),
    do: handle(username, URI.parse(uri).host, uri)

  defp mention_name(_author, uri), do: uri

  defp handle("", _host, uri), do: uri
  defp handle(_username, host, uri) when host in [nil, ""], do: uri
  defp handle(username, host, _uri), do: "@#{username}@#{host}"

  def to_tombstone_activity(%Revix.Entries.Entry{} = entry) do
    %{
      "id" => entry.uri,
      "type" => "Tombstone",
      "formerType" => "Note",
      "deleted" => format_datetime(entry.tombstoned_at)
    }
    |> contextify()
  end

  defp note_base(entry) do
    {to, cc} = activity_audience(entry)

    %{
      "type" => "Note",
      "id" => entry.uri,
      "url" => entry.url,
      "attributedTo" => entry.author_uri,
      "published" => format_datetime(entry.published_at_utc),
      "to" => to,
      "cc" => cc,
      "likes" => Revix.URLs.entry_likes_url(entry.id),
      "replies" => Revix.URLs.entry_replies_url(entry.id)
    }
    |> maybe_add_attachments(entry)
    |> maybe_add_context(entry)
    |> maybe_add_updated(entry)
  end

  # `fixed` hashtags come first, then one per tag, each linking to its page.
  # Mastodon reads a hashtag's name only up to the first character that isn't
  # a letter, digit or underscore, so the name drops those (`Tag.hashtag_name/1`).
  defp add_tags(map, fixed, entry), do: put_tag(map, fixed ++ hashtags(entry))

  defp put_tag(map, []), do: map
  defp put_tag(map, tags), do: Map.put(map, "tag", tags)

  defp hashtags(%{tags: tags}) when is_list(tags),
    do:
      for(
        tag <- tags,
        name = Tag.hashtag_name(tag.name),
        name != "",
        do: hashtag(name, tag.uri)
      )

  defp hashtags(_entry), do: []

  defp hashtag(name, href), do: %{"type" => "Hashtag", "name" => "#" <> name, "href" => href}

  defp maybe_add_name(map, %{name: nil}), do: map
  defp maybe_add_name(map, %{name: name}), do: Map.put(map, "name", name)

  defp maybe_add_post_locations(map, %{entry_places: []}), do: map

  defp maybe_add_post_locations(map, %{entry_places: entry_places}) when is_list(entry_places) do
    locations = Enum.map(entry_places, fn ep -> place_to_map(ep.place_uri, ep.place) end)
    Map.put(map, "location", locations)
  end

  defp maybe_add_post_locations(map, _), do: map

  defp maybe_add_coordinates(map, %{coordinates: %Geo.Point{coordinates: {lon, lat}}}) do
    Map.merge(map, %{"longitude" => lon, "latitude" => lat})
  end

  defp maybe_add_coordinates(map, _), do: map

  # `summary` is HTML; content without its rendering yet is escaped.
  defp maybe_add_content(map, %{content: nil}), do: map

  defp maybe_add_content(map, %{content_html: html}) when is_binary(html),
    do: Map.put(map, "summary", html)

  defp maybe_add_content(map, %{content: content}),
    do:
      Map.put(
        map,
        "summary",
        content |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
      )

  # Checkins and posts fall back to a place-and-time line when they have no text.
  defp add_display_content(map, entry) do
    put_html_content(map, Display.checkin_display_content(entry), entry)
  end

  # A note has nothing to fall back on, so an image-only note carries no content.
  defp maybe_add_note_content(map, %{content: content} = note) when is_binary(content),
    do: put_note_content(map, String.trim(content), note)

  defp maybe_add_note_content(map, _note), do: map

  defp put_note_content(map, "", _note), do: map

  defp put_note_content(map, _text, note),
    do: put_html_content(map, note.content_html || note.content, note)

  defp put_html_content(map, content, entry) do
    map
    |> Map.put("content", with_inline_photos(content, entry))
    |> Map.put("mediaType", "text/html")
  end

  defp with_inline_photos(content, %{entry_images: entry_images}) when is_list(entry_images),
    do: InlineImages.resolve(content, entry_images, &InlineImages.figure_html/1)

  defp with_inline_photos(content, _entry), do: InlineImages.resolve(content, [], & &1)

  defp maybe_add_place(map, %{place_uri: nil}), do: map
  defp maybe_add_place(map, %{place_uri: uri, place: nil}), do: Map.put(map, "location", uri)

  defp maybe_add_place(map, %{place_uri: uri, place: place}) do
    Map.put(map, "location", place_to_map(uri, place))
  end

  defp place_to_map(uri, nil) do
    %{"id" => uri, "type" => "Place"}
  end

  defp place_to_map(uri, place) do
    %{"id" => uri, "type" => "Place"}
    |> Map.put("name", place.name)
    |> Map.put("url", place.url)
    |> maybe_add_coordinates(place)
    |> maybe_add_osm_same_as(place)
  end

  defp maybe_add_osm_same_as(map, %{osm_type: osm_type, osm_id: osm_id})
       when not is_nil(osm_type) and not is_nil(osm_id) do
    Map.put(map, "sameAs", "https://www.openstreetmap.org/#{osm_type}/#{osm_id}")
  end

  defp maybe_add_osm_same_as(map, _), do: map

  defp maybe_add_context(map, %{context: nil}), do: map
  defp maybe_add_context(map, %{context: ctx}), do: Map.put(map, "context", ctx)

  defp maybe_add_in_reply_to(map, %{in_reply_to_uri: nil}), do: map
  defp maybe_add_in_reply_to(map, %{in_reply_to_uri: uri}), do: Map.put(map, "inReplyTo", uri)

  defp maybe_add_updated(map, entry), do: put_updated(map, Entry.edited_at(entry))

  defp put_updated(map, nil), do: map
  defp put_updated(map, edited), do: Map.put(map, "updated", format_datetime(edited))

  defp maybe_add_attachments(map, %{entry_images: []}), do: map

  defp maybe_add_attachments(map, %{entry_images: entry_images}) when is_list(entry_images) do
    attachments =
      Enum.map(entry_images, fn ei ->
        url = Image.public_url(ei.image, :large)
        media_type = Image.served_content_type(ei.image, :large)

        %{"type" => "Document", "mediaType" => media_type, "url" => url}
        |> maybe_add_attachment_caption(ei.image)
      end)

    Map.put(map, "attachment", attachments)
  end

  defp maybe_add_attachments(map, _), do: map

  defp maybe_add_attachment_caption(map, %{caption: nil}), do: map

  defp maybe_add_attachment_caption(map, %{caption: caption}) do
    map
    |> Map.put("name", attachment_name(caption))
    |> Map.put("summary", attachment_summary(caption))
  end

  defp attachment_name(caption) do
    truncated = Snippet.snippify(caption, @attachment_name_max)
    fit_snippet_to_limit(truncated, caption, @attachment_name_max)
  end

  defp attachment_summary(caption) do
    truncated = Snippet.snippify(caption, @attachment_summary_max)
    fit_snippet_to_limit(truncated, caption, @attachment_summary_max)
  end

  defp fit_snippet_to_limit(truncated, caption, max) do
    if String.length(truncated) <= max do
      truncated
    else
      Snippet.snippify(caption, max - 4)
    end
  end

  defp format_datetime(nil), do: nil
  defp format_datetime(%DateTime{} = dt), do: DateTime.to_iso8601(dt)

  defp maybe_add_icon(map, person) do
    Map.put(map, "icon", %{
      "type" => "Image",
      "mediaType" => "image/png",
      "url" => Revix.URLs.avatar_url(person)
    })
  end

  defp maybe_add_public_key(map, %Person{public_key: nil}), do: map

  defp maybe_add_public_key(map, %Person{} = person) do
    Map.merge(map, %{
      "publicKey" => %{
        "id" => "#{person.uri}#key",
        "owner" => person.uri,
        "publicKeyPem" => person.public_key
      }
    })
  end
end
