defmodule RevixWeb.FeedActivityTest do
  use ExUnit.Case, async: true

  alias RevixWeb.FeedActivity
  alias RevixWeb.FeedATOM
  alias RevixWeb.FeedRSS

  describe "inline photos" do
    @upload %{file_name: "test.jpg", updated_at: ~U[2026-01-01 00:00:00Z]}

    defp entry_with_photos do
      inline = %Revix.Media.Image{id: "Ab3dEf5GhJk", file: @upload, alt: "In"}
      other = %Revix.Media.Image{id: "Bc4eFg6HiKm", file: @upload}

      %Revix.Entries.Entry{
        content: "Hi",
        content_html: ~s(<p>Hi</p><img src="attachment:Ab3dEf5GhJk" />),
        entry_images: [
          %Revix.Media.EntryImage{image: inline},
          %Revix.Media.EntryImage{image: other}
        ]
      }
    end

    test "content shows the photo in place, for checkins and posts" do
      entry = entry_with_photos()
      [inline, _] = entry.entry_images
      expected = "<p>Hi</p>" <> Revix.Entries.InlineImages.figure_html(inline.image)

      assert FeedActivity.feed_entry_content({:checkin, entry}) == expected
      assert FeedActivity.feed_entry_content({:post, entry}) == expected
    end

    test "enclosures leave out photos shown inline" do
      entry = entry_with_photos()
      [_, other] = entry.entry_images

      expected = [
        %{url: Revix.Uploaders.Image.public_url(other.image, :large), type: "image/jpeg"}
      ]

      assert FeedActivity.feed_entry_enclosures({:checkin, entry}) == expected
      assert FeedActivity.feed_entry_enclosures({:post, entry}) == expected
    end
  end

  describe "effective_updated/1" do
    test "returns published_at_utc when there is no modification" do
      dt = ~U[2026-01-01 10:00:00Z]
      assert FeedActivity.effective_updated(%{modified_at_utc: nil, published_at_utc: dt}) == dt
    end

    test "returns modified_at_utc when it is later than published_at_utc" do
      published = ~U[2026-01-01 10:00:00Z]
      modified = ~U[2026-01-05 10:00:00Z]

      assert FeedActivity.effective_updated(%{
               modified_at_utc: modified,
               published_at_utc: published
             }) == modified
    end

    test "returns published_at_utc when the modification is not newer" do
      published = ~U[2026-01-10 10:00:00Z]
      modified = ~U[2026-01-05 10:00:00Z]

      assert FeedActivity.effective_updated(%{
               modified_at_utc: modified,
               published_at_utc: published
             }) == published
    end

    test "falls back to published_at_utc for maps without a modified_at_utc key" do
      dt = ~U[2026-01-01 10:00:00Z]
      assert FeedActivity.effective_updated(%{published_at_utc: dt}) == dt
    end
  end

  describe "datetime formatters handle nil" do
    test "Atom returns an empty string for a nil datetime" do
      assert FeedATOM.format_atom_datetime(nil) == ""
    end

    test "RSS returns an empty string for a nil datetime" do
      assert FeedRSS.format_rss_datetime(nil) == ""
    end
  end

  describe "FeedRSS.format_rss_datetime/1" do
    test "renders an RFC 822 date in GMT" do
      assert FeedRSS.format_rss_datetime(~U[2026-01-01 10:00:00Z]) ==
               "Thu, 01 Jan 2026 10:00:00 GMT"
    end
  end

  describe "feed XML" do
    import SweetXml

    @url "https://example.com/posts/1"

    defp post(content_html, url \\ @url) do
      %Revix.Entries.Entry{
        type: :post,
        uri: url,
        url: url,
        name: "Trip",
        content: "x",
        content_html: content_html,
        entry_images: [],
        author: %Revix.People.Person{display_name: "Ann", url: url},
        published_at_utc: ~U[2026-01-01 00:00:00Z]
      }
    end

    defp render_feed(view, activities, url \\ @url) do
      %{
        feed_id: url,
        feed_title: "Feed",
        feed_subtitle: "Sub",
        feed_self_url: url,
        feed_alternate_url: url,
        updated_at: ~U[2026-01-01 00:00:00Z],
        activities: activities
      }
      |> view.index()
      |> IO.iodata_to_binary()
    end

    test "Atom keeps content holding ]]> whole inside CDATA" do
      xml = render_feed(FeedATOM, [{:post, post("<p>a ]]> b</p>")}])

      assert xpath(xml, ~x"//entry/content/text()"s) == "<p>a ]]> b</p>"
    end

    test "Atom escapes ids, author URIs and links" do
      url = "https://example.com/posts/1?a=1&b=<2>"
      xml = render_feed(FeedATOM, [{:post, post("<p>x</p>", url)}], url)

      assert xpath(xml, ~x"/feed/id/text()"s) == url
      assert xpath(xml, ~x"/feed/link[@rel='self']/@href"s) == url
      assert xpath(xml, ~x"/feed/link[@rel='alternate']/@href"s) == url
      assert xpath(xml, ~x"//entry/id/text()"s) == url
      assert xpath(xml, ~x"//entry/author/uri/text()"s) == url
      assert xpath(xml, ~x"//entry/link[@rel='alternate']/@href"s) == url
    end

    test "RSS escapes links and guids" do
      url = "https://example.com/posts/1?a=1&b=<2>"
      xml = render_feed(FeedRSS, [{:post, post("<p>x</p>", url)}], url)

      assert xpath(xml, ~x"/rss/channel/link/text()"s) == url
      assert xpath(xml, ~x"//item/link/text()"s) == url
      assert xpath(xml, ~x"//item/guid/text()"s) == url
    end

    test "RSS keeps content holding ]]> whole inside CDATA" do
      xml = render_feed(FeedRSS, [{:post, post("<p>a ]]> b</p>")}])

      assert xpath(xml, ~x"//item/description/text()"s) == "<p>a ]]> b</p>"
    end
  end
end
