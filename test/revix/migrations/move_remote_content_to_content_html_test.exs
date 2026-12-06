defmodule Revix.Repo.Migrations.MoveRemoteContentToContentHtmlTest do
  use Revix.DataCase, async: false

  import Revix.EntriesFixtures

  alias Revix.Entries.Entry

  # Running migrations in the same VM (as CI does) already defines it.
  unless Code.ensure_loaded?(Revix.Repo.Migrations.MoveRemoteContentToContentHtml) do
    Code.require_file(
      "priv/repo/migrations/20261206130000_move_remote_content_to_content_html.exs"
    )
  end

  defp remote_row(content, content_html) do
    id = Revix.Ecto.Base58Id.autogenerate()

    Repo.insert!(%Entry{
      id: id,
      uri: "https://remote.example.com/notes/#{id}",
      url: "https://remote.example.com/notes/#{id}",
      type: :note,
      origin: :remote,
      author_uri: "https://remote.example.com/users/alice",
      content: content,
      content_html: content_html
    })
  end

  test "re-renders remote rows from their HTML and clears content; leaves local rows alone" do
    cut = remote_row(~s(<p>One</p><p>Two <script>x</script></p>), "<p>One</p>")
    empty = remote_row(nil, "<p>kept</p>")
    local = checkin_fixture(%{content: "Local *markdown*", content_html: "<p>Local</p>"})

    Revix.Repo.Migrations.MoveRemoteContentToContentHtml.backfill(Repo)

    assert %Entry{content: nil, content_html: "<p>One</p><p>Two x</p>"} = Repo.get!(Entry, cut.id)
    assert %Entry{content: nil, content_html: "<p>kept</p>"} = Repo.get!(Entry, empty.id)

    assert %Entry{content: "Local *markdown*", content_html: "<p>Local</p>"} =
             Repo.get!(Entry, local.id)
  end
end
