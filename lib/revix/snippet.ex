defmodule Revix.Snippet do
  @moduledoc false

  # Paragraph and list text plus inline markup inside it. Block tags outside
  # this list (headings, code blocks under `pre`, quotes) are dropped whole.
  @tags ~w(p em strong ol ul li a code del)

  @doc """
  A plain-text snippet of remote HTML, at most `max` characters, cut at a word
  boundary with "..." when anything was left out. Paragraphs and line breaks
  become spaces, entities are decoded, and text the sending server hides (its
  `invisible` spans, such as a link's `https://`) is left out. The result is
  plain text, so it must be escaped before it goes into HTML.
  """
  def snippify_html(html, max) when is_binary(html) and html != "" do
    {_tag, _attrs, children} = :mochiweb_html.parse("<div>" <> html <> "</div>")

    children
    |> Enum.reduce([], &html_text/2)
    |> Enum.reverse()
    |> IO.iodata_to_binary()
    |> String.split()
    |> take(max)
    |> postprocess()
  end

  def snippify_html(_html, _max), do: ""

  @html_breaks ~w(p br div li blockquote h1 h2 h3 h4 h5 h6 ul ol pre)

  defp html_text(text, acc) when is_binary(text), do: [text | acc]

  defp html_text({tag, attrs, children}, acc) when is_binary(tag) do
    attrs
    |> hidden?()
    |> element_text(tag, children, acc)
  end

  # Comments, doctypes and processing instructions carry no visible text.
  defp html_text(_node, acc), do: acc

  defp element_text(true, _tag, _children, acc), do: acc

  defp element_text(false, tag, children, acc) when tag in @html_breaks,
    do: [" " | Enum.reduce(children, [" " | acc], &html_text/2)]

  defp element_text(false, _tag, children, acc), do: Enum.reduce(children, acc, &html_text/2)

  defp hidden?(attrs) do
    attrs
    |> List.keyfind("class", 0, {"class", ""})
    |> elem(1)
    |> String.split()
    |> Enum.member?("invisible")
  end

  def snippify(markdown, max) when is_binary(markdown) and is_integer(max) and max > 0 do
    markdown |> preprocess() |> Earmark.as_ast() |> ast_snippet(max)
  end

  def snippify(markdown, _max) when is_binary(markdown), do: ""

  def snippify(markdown, max) do
    snippify(to_string(markdown), max)
  end

  # Earmark returns :error alongside a usable AST when it only warns, as for
  # an unclosed backquote, so the status is ignored.
  defp ast_snippet({_status, ast, _messages}, max) do
    ast |> reduce() |> Enum.reverse() |> take(max) |> postprocess()
  end

  # Plain-text equivalent of Earmark's smartypants, which only runs in its HTML
  # renderer: `snippify/2` reads AST text nodes, so its output still carries raw
  # "---", "--", "..." and straight quotes. Opening quotes must be resolved
  # before the blanket closing-quote rules, and "---" before "--".
  @smartypants [
    {~r{(^|[-–—/\(\[\{"”“\s])'}u, "\\1‘"},
    {~r{(^|[-–—/\(\[\{‘\s])"}u, "\\1“"},
    {"---", "—"},
    {"--", "–"},
    {"'", "’"},
    {"\"", "”"},
    {"...", "…"}
  ]

  def smarten(text) when is_binary(text) do
    Enum.reduce(@smartypants, text, fn {pattern, replacement}, acc ->
      String.replace(acc, pattern, replacement)
    end)
  end

  defp preprocess(markdown) do
    String.replace(markdown, ~r/\n{2,}/, " \n\n")
  end

  defp postprocess(markdown) do
    markdown
    |> String.replace(~r/\s+/, " ")
    |> String.replace(~r/\s+([,;:!?])/u, "\\1")
    |> String.replace(~r/\s+\.(?!\.)/u, ".")
  end

  defp take([], _max), do: ""

  defp take(list, max) when max > 0 do
    {acc, _used} =
      Enum.reduce_while(list, {[], 0}, fn word, state ->
        step_take(word, state, max)
      end)

    words = Enum.reverse(acc)
    truncated? = length(words) < length(list)

    # Maintainer note: we intentionally add an ellipsis only when at least one word
    # was omitted; full fits should round-trip without suffix.
    render_taken_words(words, truncated?)
  end

  defp step_take(word, {acc, used}, max) do
    next_size = used + separator_size(acc) + String.length(word)
    step_take_result(next_size <= max, word, acc, used, next_size)
  end

  defp step_take_result(true, word, acc, _used, next_size), do: {:cont, {[word | acc], next_size}}
  defp step_take_result(false, _word, acc, used, _next_size), do: {:halt, {acc, used}}

  defp separator_size([]), do: 0
  defp separator_size(_acc), do: 1

  defp render_taken_words(words, false), do: Enum.join(words, " ")
  defp render_taken_words([], true), do: ""
  defp render_taken_words(words, true), do: Enum.join(words ++ ["..."], " ")

  defp reduce(ast, start \\ [])

  defp reduce(ast, start) when is_list(ast) do
    Enum.reduce(ast, start, fn x, acc ->
      reduce(x, acc)
    end)
  end

  defp reduce(text, acc) when is_binary(text) do
    # Maintainer note: using `Enum.reverse/2` avoids quadratic growth from `acc ++ ...`.
    Enum.reverse(String.split(text), acc)
  end

  defp reduce({tag, _attrs, inner, _}, acc) when tag in @tags do
    # Maintainer note: we intentionally drop text from block tags (e.g. code
    # blocks, headings, quotes) to keep short snippets clean; inline tags keep
    # their text so sentences stay whole.
    reduce(inner, acc)
  end

  defp reduce({_tag, _attrs, _inner, _meta}, acc), do: acc
end
