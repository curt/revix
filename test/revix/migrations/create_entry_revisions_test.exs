defmodule Revix.Repo.Migrations.CreateEntryRevisionsTest do
  use Revix.DataCase, async: false

  import Revix.EntriesFixtures
  import Revix.TagsFixtures

  alias Revix.EntryPeople.EntryPerson
  alias Revix.EntryPlaces.EntryPlace
  alias Revix.EntryRevisions
  alias Revix.EntryRevisions.EntryRevision
  alias Revix.Repo.Migrations.CreateEntryRevisions

  # Running migrations in the same VM (as CI does) already defines it.
  unless Code.ensure_loaded?(CreateEntryRevisions) do
    Code.require_file("priv/repo/migrations/20261210120000_create_entry_revisions.exs")
  end

  test "stores revision 1 of each published local entry, matching snapshot/1" do
    post =
      post_fixture(%{
        name: "T",
        content: "C",
        content_html: "<p>C</p>",
        starts_at_local: ~N[2026-12-01 10:30:45],
        starts_tz: "Europe/Paris",
        starts_at_utc: ~U[2026-12-01 09:30:00Z]
      })

    entry_tag_fixture(post, tag_fixture())
    entry_tag_fixture(post, tag_fixture())
    Repo.insert!(%EntryPlace{entry_uri: post.uri, place_uri: "https://x/places/b"})
    Repo.insert!(%EntryPlace{entry_uri: post.uri, place_uri: "https://x/places/a"})

    for uri <- ["https://x/people/b", "https://x/people/a"],
        do: Repo.insert!(%EntryPerson{entry_uri: post.uri, person_uri: uri})

    checkin = checkin_fixture()
    draft = draft_post_fixture()
    remote = post_fixture(%{origin: :remote})
    gone = post_fixture(%{tombstoned_at: DateTime.utc_now(:second)})
    comment = comment_fixture(Revix.PeopleFixtures.person_scope_fixture(), checkin)

    CreateEntryRevisions.backfill(Repo)

    assert [%EntryRevision{number: 1, snapshot: snapshot}] = EntryRevisions.list(post)
    assert snapshot == EntryRevisions.snapshot(post)
    assert snapshot["starts_at_local"] == "2026-12-01T10:30:00"
    assert [%EntryRevision{number: 1}] = EntryRevisions.list(checkin)

    assert EntryRevisions.list(checkin) |> hd() |> Map.get(:snapshot) ==
             EntryRevisions.snapshot(checkin)

    for skipped <- [draft, remote, gone, comment], do: assert(EntryRevisions.count(skipped) == 0)
  end
end
