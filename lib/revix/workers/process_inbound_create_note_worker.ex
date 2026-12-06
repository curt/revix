defmodule Revix.Workers.ProcessInboundCreateNoteWorker do
  use Oban.Worker, queue: :federation, max_attempts: 1

  alias Revix.Entries
  alias Revix.Follows
  alias Revix.Workers.InboundNoteHelpers
  alias Revix.Workers.LocalUriResolver
  alias Revix.Workers.BlockedActorGuard

  @impl Oban.Worker
  def perform(job), do: BlockedActorGuard.unless_blocked(job, &process/1)

  defp process(%Oban.Job{args: %{"activity" => activity, "person_id" => _person_id}}) do
    note = activity["object"]
    actor_uri = activity["actor"]

    with true <- is_map(note),
         note_uri when is_binary(note_uri) <- note["id"],
         actor_uri when is_binary(actor_uri) <- actor_uri do
      note = LocalUriResolver.normalize_note(note)

      # Accepts if the note replies to a known entry (local or remote) OR the actor is followed by a local user.
      if InboundNoteHelpers.known_context?(note) or Follows.followed_by_any_local?(actor_uri) do
        persist_and_broadcast(note, actor_uri)
      else
        :ok
      end
    else
      _ -> {:error, :invalid_activity}
    end
  end

  defp persist_and_broadcast(note, actor_uri) do
    with {:ok, _entry} <- Entries.Inbound.import_note(note, actor_uri), do: :ok
  end
end
