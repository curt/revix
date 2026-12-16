defmodule RevixWeb.FeedActivity do
  @moduledoc """
  Format-agnostic helpers shared by the Atom (`RevixWeb.FeedATOM`) and RSS
  (`RevixWeb.FeedRSS`) feed views.

  Every function pattern-matches the `{tag, item}` activity tuple emitted by
  `Revix.ActivityFeed` and returns plain strings/DateTimes — no feed-format
  markup. The public feeds run through `Revix.ActivityFeed.build_feed_activities(nil, _)`
  / `build_person_activities(_, nil, _)`, which only ever produce `:checkin`,
  `:post`, and `:like` tuples, so there are no `:comment`/`:draft` clauses here.
  """

  alias Revix.Entries.Display
  alias Revix.Entries.InlineImages
  alias Revix.Uploaders.Image

  def feed_entry_title({:checkin, checkin}) do
    author = get_in(checkin, [Access.key(:author), Access.key(:display_name)]) || "Someone"

    place =
      get_in(checkin, [Access.key(:place), Access.key(:name)]) || checkin.name || "somewhere"

    "#{author} checked into #{place}"
  end

  def feed_entry_title({:post, post}) do
    author = get_in(post, [Access.key(:author), Access.key(:display_name)]) || "Someone"
    title = post.name || "a post"
    "#{author} posted: #{title}"
  end

  def feed_entry_title({:like, like}) do
    author = get_in(like, [Access.key(:author), Access.key(:display_name)]) || "Someone"
    "#{author} liked #{liked_title(like.object)}"
  end

  defp liked_title(%{type: :checkin} = checkin),
    do: get_in(checkin, [Access.key(:place), Access.key(:name)]) || "a check-in"

  defp liked_title(%{name: name}) when is_binary(name), do: name
  defp liked_title(%{type: _}), do: "a post"
  defp liked_title(nil), do: "something"

  def feed_entry_link({:checkin, entry}), do: entry.url
  def feed_entry_link({:post, entry}), do: entry.url
  def feed_entry_link({:like, like}), do: like.object && like.object.url

  def feed_entry_author_name({_, item}) do
    (item.author && (item.author.display_name || item.author.username)) || "Someone"
  end

  def feed_entry_author_uri({_, item}), do: item.author && item.author.url

  def feed_entry_content({:checkin, checkin}),
    do: checkin |> Display.checkin_display_content() |> with_inline_photos(checkin)

  def feed_entry_content({:post, post}),
    do: (post.content_html || post.content) |> with_inline_photos(post)

  def feed_entry_content({:like, _}), do: nil

  def feed_entry_enclosures({:checkin, entry}), do: entry_image_enclosures(entry)
  def feed_entry_enclosures({:post, entry}), do: entry_image_enclosures(entry)
  def feed_entry_enclosures({:like, _}), do: []

  defp with_inline_photos(content, entry),
    do: InlineImages.resolve(content, entry.entry_images, &InlineImages.figure_html/1)

  defp entry_image_enclosures(entry) do
    entry
    |> InlineImages.gallery_images()
    |> Enum.map(fn ei ->
      %{url: Image.public_url(ei.image, :large), type: "image/jpeg"}
    end)
  end

  @doc """
  The effective "updated" timestamp for an entry: the later of its
  `modified_at_utc` and `published_at_utc`, falling back gracefully when either
  is nil.
  """
  def effective_updated(%{modified_at_utc: nil, published_at_utc: published}), do: published

  def effective_updated(%{modified_at_utc: modified, published_at_utc: published}) do
    if is_nil(published) or DateTime.compare(modified, published) == :gt do
      modified
    else
      published
    end
  end

  def effective_updated(%{published_at_utc: published}), do: published

  @doc """
  Escapes text for interpolation into an XML text node or attribute (titles,
  names, ids, links). Both feed templates are plain `.eex` (no automatic
  escaping), so every interpolated value outside CDATA goes through this.
  """
  def html_escaped(value) do
    value
    |> Phoenix.HTML.html_escape()
    |> Phoenix.HTML.safe_to_string()
  end

  @doc """
  Prepares HTML for a `<![CDATA[...]]>` section: any `]]>` inside would end
  the section early, so it is split across two sections.
  """
  def cdata(html), do: String.replace(html, "]]>", "]]]]><![CDATA[>")
end
