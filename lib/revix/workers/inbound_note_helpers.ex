defmodule Revix.Workers.InboundNoteHelpers do
  @moduledoc """
  Reads inbound notes into entry, tag, place, and attachment attributes, and
  decides whether one is kept or may be purged later.
  """

  alias Revix.Ecto.OsmElementType
  alias Revix.Entries
  alias Revix.Entries.Entry

  def known_context?(note), do: note |> stored_context() |> Enum.any?()

  @doc """
  The `fetched_at` to store a remote note with: nil when something here keeps
  it (its author is followed, or its context or parent is a local entry or a
  delivered remote one), otherwise `now`, so the fetched-entry purge removes it
  once nobody engages with it. A fetched context or parent doesn't keep it,
  since that one may be purged too.
  """
  def fetched_at(note, followed?, now) do
    (followed? or Enum.any?(stored_context(note), &is_nil(&1.fetched_at)))
    |> unless_kept(now)
  end

  defp unless_kept(true, _now), do: nil
  defp unless_kept(false, now), do: DateTime.truncate(now, :second)

  defp stored_context(note) do
    [note["context"], note["inReplyTo"]]
    |> Enum.filter(&is_binary/1)
    |> Enum.flat_map(&stored_entry/1)
  end

  defp stored_entry(uri), do: uri |> Entries.get_entry_by_uri() |> entries()

  defp entries({:ok, %Entry{} = entry}), do: [entry]
  defp entries(_not_found), do: []

  def extract_note_attrs(note, actor_uri) do
    %{
      uri: note["id"],
      url: note["url"] || note["id"],
      author_uri: actor_uri,
      content_html: note["content"],
      in_reply_to_uri: note["inReplyTo"],
      context: resolve_context(note),
      published_at_utc: parse_datetime(note["published"]),
      modified_at_utc: parse_datetime(note["updated"])
    }
  end

  @doc """
  The note's hashtags that link somewhere, as `%{name, href}` without the
  leading `#`. A hashtag without an `href`, like another Revix server's
  `#checkin`, names no tag page, so it is skipped.
  """
  def extract_tags(note) do
    note["tag"]
    |> List.wrap()
    |> Enum.flat_map(&hashtag/1)
  end

  defp hashtag(%{"type" => "Hashtag", "name" => "#" <> name, "href" => href}),
    do: hashtag(%{"type" => "Hashtag", "name" => name, "href" => href})

  defp hashtag(%{"type" => "Hashtag", "name" => name, "href" => href})
       when is_binary(name) and name != "" and is_binary(href),
       do: [%{name: name, href: href}]

  defp hashtag(_tag), do: []

  def extract_locations(note) do
    note["location"]
    |> List.wrap()
    |> Enum.filter(&is_map/1)
  end

  def extract_place_attrs(nil), do: nil

  def extract_place_attrs(loc) do
    with uri when is_binary(uri) <- loc["id"],
         name when is_binary(name) <- loc["name"],
         lat when is_number(lat) <- loc["latitude"],
         lon when is_number(lon) <- loc["longitude"] do
      osm_attrs = parse_osm_same_as(loc["sameAs"])

      Map.merge(
        %{
          uri: uri,
          name: name,
          latitude: lat,
          longitude: lon,
          url: loc["url"] || uri,
          altitude: loc["altitude"]
        },
        osm_attrs
      )
    else
      _ -> nil
    end
  end

  @osm_uri_pattern ~r{^https://www\.openstreetmap\.org/(node|way|relation)/(\d+)$}

  defp parse_osm_same_as(nil), do: %{}

  defp parse_osm_same_as(same_as) when is_binary(same_as) do
    case Regex.run(@osm_uri_pattern, same_as, capture: :all_but_first) do
      [type_str, id_str] ->
        {:ok, osm_type} = OsmElementType.cast(type_str)
        %{osm_type: osm_type, osm_id: String.to_integer(id_str)}

      nil ->
        %{}
    end
  end

  # As many photos as a local entry takes, so one note can't tie up a worker.
  @max_attachments 10

  def extract_attachments(note) do
    note["attachment"]
    |> List.wrap()
    |> Enum.filter(fn a ->
      is_map(a) and a["type"] in ["Document", "Image"] and is_binary(a["url"])
    end)
    |> Enum.take(@max_attachments)
  end

  # Resolve the canonical local context for a remote note.
  # Remote actors set context inconsistently (nil, foreign thread URI, or correct
  # checkin URI). We walk up via inReplyTo to find the true local root, overriding
  # whatever the remote actor sent as context.
  defp resolve_context(note) do
    in_reply_to = note["inReplyTo"]

    resolved =
      if is_binary(in_reply_to) do
        Entries.get_entry_context_uri(in_reply_to)
      end

    resolved || note["context"] || in_reply_to
  end

  def parse_datetime(nil), do: nil

  def parse_datetime(str) do
    case DateTime.from_iso8601(str) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end
end
