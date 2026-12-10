defmodule Revix.Markdown do
  @moduledoc """
  The one place user-supplied or federated text becomes HTML.

  Earmark passes raw HTML blocks and `javascript:` link targets through
  untouched, and every `*_html` field is rendered with `raw/1`, so the output
  is always run through an allowlist sanitizer before it is stored or shown.
  """

  alias Revix.Entries.InlineImages
  alias Revix.Markdown.EntryScrubber

  def to_safe_html(markdown) when is_binary(markdown) do
    markdown
    |> Earmark.as_html(compact_output: true)
    |> sanitize_result(&sanitize/1)
  end

  @doc """
  Renders local entry content, keeping inline photo references as markers
  (see `Revix.Entries.InlineImages`).
  """
  def to_entry_html(markdown) when is_binary(markdown) do
    markdown
    |> Earmark.as_html(compact_output: true)
    |> sanitize_result(&sanitize_entry/1)
  end

  def sanitize(nil), do: nil
  def sanitize(html) when is_binary(html), do: HtmlSanitizeEx.basic_html(html)

  @doc "Like `sanitize/1`, for HTML rendered from local entry content."
  def sanitize_entry(html) when is_binary(html) do
    html
    |> HtmlSanitizeEx.Scrubber.scrub(EntryScrubber)
    |> InlineImages.place_markers()
  end

  defp sanitize_result({:ok, html, _messages}, sanitizer), do: {:ok, sanitizer.(html)}
  defp sanitize_result({:error, _html, messages}, _sanitizer), do: {:error, messages}
end
