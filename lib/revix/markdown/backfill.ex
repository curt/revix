defmodule Revix.Markdown.Backfill do
  @moduledoc """
  Re-sanitizes HTML stored before `Revix.Markdown` sanitized its output. Local
  entries are re-rendered from their Markdown instead, which keeps their inline
  photo markers.

  Called from a data migration. It works on table names rather than schemas so
  later schema changes can't break the migration. Only rows whose HTML actually
  changes are written.
  """

  import Ecto.Query

  alias Revix.Markdown
  alias Revix.Repo

  # Each table's HTML column, and the Markdown column it can be rendered from.
  @columns [
    entries: {:content_html, :content},
    places: {:content_html, nil},
    images: {:caption_html, nil}
  ]

  def run do
    Map.new(@columns, fn {table, {field, source}} ->
      {table, sanitize_column(table, field, source)}
    end)
  end

  defp sanitize_column(table, field, source) do
    table
    |> Atom.to_string()
    |> stored_html(field, source)
    |> Enum.count(&rewrite_if_unsafe(table, field, &1))
  end

  defp stored_html(table, field, nil) do
    Repo.all(
      from(r in table,
        where: not is_nil(field(r, ^field)),
        select: {r.id, field(r, ^field), nil}
      )
    )
  end

  defp stored_html(table, field, source) do
    Repo.all(
      from(r in table,
        where: not is_nil(field(r, ^field)),
        select: {r.id, field(r, ^field), field(r, ^source)}
      )
    )
  end

  defp rewrite_if_unsafe(table, field, {id, html, markdown}) do
    rewrite(table, field, id, html, safe_html(html, markdown))
  end

  defp safe_html(html, nil), do: Markdown.sanitize(html)
  defp safe_html(html, markdown), do: markdown |> Markdown.to_entry_html() |> rendered(html)

  defp rendered({:ok, rendered}, _html), do: rendered
  defp rendered({:error, _messages}, html), do: Markdown.sanitize(html)

  defp rewrite(_table, _field, _id, html, html), do: false

  defp rewrite(table, field, id, _html, safe) do
    Repo.update_all(
      from(r in Atom.to_string(table), where: r.id == ^id),
      set: [{field, safe}]
    )

    true
  end
end
