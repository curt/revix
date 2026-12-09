defmodule Revix.Workers.ProcessInboundUpdateNoteWorker do
  @moduledoc """
  Applies an inbound Update to a stored note, under the same rules as Create.
  """

  use Oban.Worker, queue: :federation, max_attempts: 1

  alias Revix.Entries
  alias Revix.Follows
  alias Revix.Workers.BlockedActorGuard
  alias Revix.Workers.InboundNoteHelpers
  alias Revix.Workers.LocalUriResolver

  @impl Oban.Worker
  def perform(job), do: BlockedActorGuard.unless_blocked(job, &process/1)

  defp process(%Oban.Job{args: %{"activity" => activity, "person_id" => _person_id}}) do
    note = activity["object"]
    actor_uri = activity["actor"]

    with true <- is_map(note),
         note_uri when is_binary(note_uri) <- note["id"],
         actor_uri when is_binary(actor_uri) <- actor_uri do
      note = LocalUriResolver.normalize_note(note)
      followed? = Follows.followed_by_any_local?(actor_uri)

      # Accepts if the note replies to a known entry (local or remote) OR the actor is followed by a local user.
      note
      |> InboundNoteHelpers.known_context?()
      |> Kernel.or(followed?)
      |> maybe_update(note, actor_uri, followed?)
    else
      _ -> {:error, :invalid_activity}
    end
  end

  defp process(%Oban.Job{}), do: {:error, :invalid_activity}

  defp maybe_update(false, _note, _actor_uri, _followed?), do: :ok

  defp maybe_update(true, note, actor_uri, followed?) do
    fetched_at = InboundNoteHelpers.fetched_at(note, followed?, DateTime.utc_now())

    note
    |> Entries.Inbound.update_note(actor_uri, fetched_at: fetched_at)
    |> result()
  end

  # Updates to someone else's note, or to a local one, are dropped.
  defp result({:ok, _entry}), do: :ok
  defp result({:error, reason}) when reason in [:not_remote, :not_owner], do: :ok
  defp result(error), do: error
end
