defmodule Revix.Repo.Migrations.MoveRemoteContentToContentHtml do
  use Ecto.Migration

  import Ecto.Query

  # Remote entries used to keep their server's HTML in `content` (the column
  # for local Markdown source) and render it through Markdown, which cut it
  # off after the first paragraph. Re-render each one from the HTML it was
  # sent, sanitized, and clear `content`.
  def up, do: backfill(repo())

  @doc false
  def backfill(repo) do
    rows =
      repo.all(
        from(e in "entries",
          where: e.origin == "remote" and not is_nil(e.content),
          select: {e.id, e.content}
        )
      )

    for {id, html} <- rows do
      repo.update_all(from(e in "entries", where: e.id == ^id),
        set: [content_html: HtmlSanitizeEx.basic_html(html), content: nil]
      )
    end
  end

  # The original HTML is kept in `content_html`, so nothing is lost; `content`
  # stays empty on the way down.
  def down, do: :ok
end
