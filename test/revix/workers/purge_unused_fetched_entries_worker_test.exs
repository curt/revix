defmodule Revix.Workers.PurgeUnusedFetchedEntriesWorkerTest do
  use Revix.DataCase, async: true

  alias Revix.Entries.Entry
  alias Revix.Workers.PurgeUnusedFetchedEntriesWorker

  defp fetched_entry(hours_ago) do
    id = Revix.Ecto.Base58Id.autogenerate()
    now = DateTime.utc_now(:second)

    Repo.insert!(%Entry{
      id: id,
      uri: "https://remote.example.com/notes/#{id}",
      url: "https://remote.example.com/notes/#{id}",
      type: :note,
      origin: :remote,
      author_uri: "https://remote.example.com/users/alice",
      fetched_at: DateTime.add(now, -hours_ago * 3_600, :second),
      published_at_utc: now,
      published_at_local: DateTime.to_naive(now),
      published_tz: "UTC"
    })
  end

  test "purges untouched fetched entries past the configured grace period" do
    old = fetched_entry(169)
    recent = fetched_entry(167)

    assert :ok = perform_job(PurgeUnusedFetchedEntriesWorker, %{})

    refute Repo.get(Entry, old.id)
    assert Repo.get(Entry, recent.id)
  end
end
