defmodule Revix.Markdown do
  @moduledoc """
  The one place user-supplied or federated text becomes HTML.

  MDEx renders GitHub-flavored Markdown with smart punctuation. Raw HTML and
  `javascript:` link targets pass through it, and every `*_html` field is
  rendered with `raw/1`, so the output is always run through an allowlist
  sanitizer before it is stored or shown.
  """

  alias Revix.Entries.InlineImages
  alias Revix.Markdown.EntryScrubber

  @options [
    extension: [strikethrough: true, table: true, autolink: true],
    parse: [smart: true],
    render: [unsafe: true]
  ]

  def to_safe_html(markdown) when is_binary(markdown) do
    markdown
    |> MDEx.to_html!(@options)
    |> sanitize()
  end

  @doc """
  Renders local entry content, keeping inline photo references as markers
  (see `Revix.Entries.InlineImages`).
  """
  def to_entry_html(markdown) when is_binary(markdown) do
    markdown
    |> MDEx.to_html!(@options)
    |> sanitize_entry()
  end

  def sanitize(nil), do: nil
  def sanitize(html) when is_binary(html), do: HtmlSanitizeEx.basic_html(html)

  @doc "Like `sanitize/1`, for HTML rendered from local entry content."
  def sanitize_entry(html) when is_binary(html) do
    html
    |> HtmlSanitizeEx.Scrubber.scrub(EntryScrubber)
    |> InlineImages.place_markers()
  end
end
