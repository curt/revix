defmodule Revix.Workers.PurgeAppAuthWorkerTest do
  use Revix.DataCase, async: true

  import Revix.AppAuthFixtures
  import Revix.PeopleFixtures

  alias Revix.AppAuth.{AuthCode, Grant}
  alias Revix.AppIdempotency.Key
  alias Revix.Workers.PurgeAppAuthWorker

  test "purges expired codes and grants" do
    scope = person_scope_fixture()
    code_fixture(scope, %{}, now: ~U[2026-01-01 00:00:00Z])
    grant_fixture(scope, %{}, now: ~U[2026-01-01 00:00:00Z])
    live = grant_fixture(scope)

    assert :ok = perform_job(PurgeAppAuthWorker, %{})

    assert Repo.aggregate(AuthCode, :count) == 0
    assert [%Grant{}] = Repo.all(Grant)
    assert Repo.get_by(Grant, access_token_hash: :crypto.hash(:sha256, live.access_token))
  end

  test "purges expired idempotency keys" do
    scope = person_scope_fixture()
    %{access_token: token} = grant_fixture(scope)
    grant = Repo.get_by!(Grant, access_token_hash: :crypto.hash(:sha256, token))
    note = Revix.EntriesFixtures.remote_note_fixture()

    for {key, at} <- [{"old", ~U[2026-01-01 00:00:00Z]}, {"new", DateTime.utc_now(:second)}],
        do: Repo.insert!(%Key{grant_id: grant.id, entry_id: note.id, key: key, inserted_at: at})

    assert :ok = perform_job(PurgeAppAuthWorker, %{})
    assert [%{key: "new"}] = Repo.all(Key)
  end

  test "runs hourly" do
    {Oban.Plugins.Cron, opts} =
      :revix
      |> Application.fetch_env!(Oban)
      |> Keyword.fetch!(:plugins)
      |> List.keyfind(Oban.Plugins.Cron, 0)

    assert {"8 * * * *", PurgeAppAuthWorker} in opts[:crontab]
  end
end
