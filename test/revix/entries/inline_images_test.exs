defmodule Revix.Entries.InlineImagesTest do
  use ExUnit.Case, async: true

  alias Revix.Entries.InlineImages
  alias Revix.Media.EntryImage
  alias Revix.Media.Image
  alias Revix.Uploaders.Image, as: Uploader

  @a "Ab3dEf5GhJk"
  @b "Bc4eFg6HiKm"
  @upload %{file_name: "test.jpg", updated_at: ~U[2026-01-01 00:00:00Z]}

  defp entry_image(id, attrs \\ %{}) do
    %EntryImage{image_id: id, image: struct(%Image{id: id, file: @upload}, attrs)}
  end

  defp marker(id), do: ~s(<img src="attachment:#{id}" />)

  describe "place_markers/1" do
    test "leaves html without references alone" do
      assert InlineImages.place_markers("<p>hi</p>") == "<p>hi</p>"
    end

    test "uses an empty string for a reference without alt text" do
      assert InlineImages.place_markers(~s(<p>x <img src="attachment:#{@a}" /></p>)) ==
               "<p>x </p>"
    end
  end

  describe "inline_ids/1" do
    test "lists the referenced ids in order, once each" do
      html = marker(@b) <> "<p>x</p>" <> marker(@a) <> marker(@b)
      assert InlineImages.inline_ids(html) == [@b, @a]
    end

    test "is empty for nil or html without markers" do
      assert InlineImages.inline_ids(nil) == []
      assert InlineImages.inline_ids(~s(<p><img src="https://x.test/a.jpg" /></p>)) == []
    end
  end

  describe "resolve/3" do
    test "replaces each marker with the rendered attached image" do
      html = "<p>a</p>" <> marker(@a) <> "<p>b</p>" <> marker(@b)
      images = [entry_image(@a), entry_image(@b)]

      assert InlineImages.resolve(html, images, &"[#{&1.id}]") == "<p>a</p>[#{@a}]<p>b</p>[#{@b}]"
    end

    test "removes markers for images not attached to the entry" do
      assert InlineImages.resolve("<p>a</p>" <> marker(@b), [entry_image(@a)], &"[#{&1.id}]") ==
               "<p>a</p>"
    end

    test "passes nil through" do
      assert InlineImages.resolve(nil, [entry_image(@a)], &"[#{&1.id}]") == nil
    end
  end

  describe "gallery_images/1" do
    test "drops attached images the content shows inline" do
      a = entry_image(@a)
      b = entry_image(@b)

      assert InlineImages.gallery_images(%{content_html: marker(@a), entry_images: [a, b]}) ==
               [b]
    end

    test "keeps every image when the content has no markers" do
      a = entry_image(@a)
      assert InlineImages.gallery_images(%{content_html: nil, entry_images: [a]}) == [a]
    end
  end

  describe "figure_html/1" do
    test "renders an absolute large image with escaped alt and the caption html" do
      image = entry_image(@a, %{alt: ~s(a "b" <c>), caption_html: "<p>Sun</p>"}).image

      assert InlineImages.figure_html(image) ==
               ~s(<figure><img src="#{Uploader.public_url(image, :large)}" alt="a &quot;b&quot; &lt;c&gt;" />) <>
                 "<figcaption><p>Sun</p></figcaption></figure>"

      assert Uploader.public_url(image, :large) =~ ~r{^https?://}
    end

    test "omits the caption and alt when the image has none" do
      image = entry_image(@a).image

      assert InlineImages.figure_html(image) ==
               ~s(<figure><img src="#{Uploader.public_url(image, :large)}" alt="" /></figure>)
    end
  end
end
