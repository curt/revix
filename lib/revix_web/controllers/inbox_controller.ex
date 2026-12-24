defmodule RevixWeb.InboxController do
  use RevixWeb, :controller

  require Logger

  alias Revix.ActivityLogs
  alias Revix.Blocks
  alias Revix.Federation.SignatureVerifier
  alias Revix.Federation.SignedRequest
  alias Revix.People
  alias Revix.Workers.ProcessInboundAcceptFollowWorker
  alias Revix.Workers.ProcessInboundCreateNoteWorker
  alias Revix.Workers.ProcessInboundDeleteWorker
  alias Revix.Workers.ProcessInboundFollowWorker
  alias Revix.Workers.ProcessInboundLikeWorker
  alias Revix.Workers.ProcessInboundPingWorker
  alias Revix.Workers.ProcessInboundPongWorker
  alias Revix.Workers.ProcessInboundRejectFollowWorker
  alias Revix.Workers.ProcessInboundUndoFollowWorker
  alias Revix.Workers.ProcessInboundUndoLikeWorker
  alias Revix.Workers.ProcessInboundUpdateActorWorker
  alias Revix.Workers.ProcessInboundUpdateNoteWorker

  action_fallback RevixWeb.FallbackController

  def create(conn, %{"id" => person_id} = _params) do
    with {:ok, person} <- People.get_local_person(person_id),
         :ok <- validate_signed_request(conn) do
      accept_unless_blocked(conn, person, blocked_sender?(conn))
    end
  end

  # Blocked senders get the same 202 as everyone else, but nothing is fetched,
  # verified, enqueued or logged.
  defp accept_unless_blocked(conn, _person, true) do
    Logger.debug("Dropped inbound activity from a blocked actor")
    send_resp(conn, 202, "")
  end

  defp accept_unless_blocked(conn, person, false) do
    with {:ok, verified_actor_uri} <- verify_signature(conn),
         :ok <- validate_activity(conn.body_params),
         :ok <- verify_actor_match(conn.body_params, verified_actor_uri) do
      enqueued? = enqueue_and_check(conn.body_params, person)
      ActivityLogs.log_inbound(conn.body_params, enqueued?, Logger.metadata()[:request_id])
      send_resp(conn, 202, "")
    end
  end

  defp blocked_sender?(conn) do
    Blocks.any_blocked?([SignatureVerifier.key_actor_uri(conn), conn.body_params["actor"]])
  end

  defp validate_signed_request(conn) do
    conn.req_headers
    |> Map.new()
    |> SignedRequest.validate(conn.assigns[:raw_body] || "")
  end

  defp verify_signature(conn) do
    # Inject the (request-target) pseudo-header so HTTPSignatures can verify it.
    # The library builds the signing string from conn.req_headers, which doesn't
    # include this pseudo-header — we must add it manually.
    target = "post #{conn.request_path}#{query_suffix(conn.query_string)}"

    conn
    |> Map.update!(:req_headers, &[{"(request-target)", target} | &1])
    |> SignatureVerifier.verify()
  end

  defp query_suffix(""), do: ""
  defp query_suffix(query), do: "?" <> query

  defp validate_activity(%{"type" => type, "actor" => actor, "id" => id})
       when is_binary(type) and is_binary(actor) and is_binary(id),
       do: :ok

  defp validate_activity(_), do: {:error, :invalid_activity}

  defp verify_actor_match(%{"actor" => actor}, verified_actor_uri)
       when actor == verified_actor_uri,
       do: :ok

  defp verify_actor_match(_activity, _verified_actor_uri), do: {:error, :invalid_signature}

  defp enqueue_and_check(activity, person) do
    workers = workers_for(activity)
    Enum.each(workers, &enqueue(&1, activity, person))
    workers != []
  end

  @note_types ["Note", "Article", "Event"]

  # A bare id doesn't say what it undoes. Each worker ignores ids it doesn't know.
  defp workers_for(%{"type" => "Undo", "object" => id}) when is_binary(id),
    do: [ProcessInboundUndoFollowWorker, ProcessInboundUndoLikeWorker]

  # Likewise, but Follows are all we have accepted or rejected.
  defp workers_for(%{"type" => "Accept", "object" => id}) when is_binary(id),
    do: [ProcessInboundAcceptFollowWorker]

  defp workers_for(%{"type" => "Reject", "object" => id}) when is_binary(id),
    do: [ProcessInboundRejectFollowWorker]

  defp workers_for(activity), do: activity |> worker_for() |> List.wrap()

  defp worker_for(%{"type" => "Ping"}), do: ProcessInboundPingWorker
  defp worker_for(%{"type" => "Pong"}), do: ProcessInboundPongWorker
  defp worker_for(%{"type" => "Follow"}), do: ProcessInboundFollowWorker
  defp worker_for(%{"type" => "Like"}), do: ProcessInboundLikeWorker

  defp worker_for(%{"type" => "Undo", "object" => %{"type" => "Follow"}}),
    do: ProcessInboundUndoFollowWorker

  defp worker_for(%{"type" => "Accept", "object" => %{"type" => "Follow"}}),
    do: ProcessInboundAcceptFollowWorker

  defp worker_for(%{"type" => "Reject", "object" => %{"type" => "Follow"}}),
    do: ProcessInboundRejectFollowWorker

  defp worker_for(%{"type" => "Undo"}), do: ProcessInboundUndoLikeWorker

  defp worker_for(%{"type" => "Update", "object" => %{"type" => type}}) when type in @note_types,
    do: ProcessInboundUpdateNoteWorker

  defp worker_for(%{"type" => "Update", "object" => %{"type" => "Person"}}),
    do: ProcessInboundUpdateActorWorker

  defp worker_for(%{"type" => "Delete"}), do: ProcessInboundDeleteWorker

  defp worker_for(%{"type" => "Create", "object" => %{"type" => type}}) when type in @note_types,
    do: ProcessInboundCreateNoteWorker

  defp worker_for(_activity), do: nil

  defp enqueue(worker, activity, person),
    do: activity |> job_args(person) |> worker.new() |> Oban.insert!()

  defp job_args(activity, person) do
    %{"activity" => activity, "person_id" => person.id}
  end
end
