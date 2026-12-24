defmodule RevixWeb.ApiV1.ReplyController do
  @moduledoc """
  Replying to any one entry the person may see. Each reply may go out to many
  servers and notify people, so replies have their own per-grant rate limit.
  """
  use RevixWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Revix.AppReplies
  alias Revix.Likes
  alias RevixWeb.ApiSchemas
  alias RevixWeb.ApiV1.{ReplyJSON, Responses}
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Plugs.AppTokenAuth

  action_fallback RevixWeb.ApiV1.FallbackController

  plug :limit_replies

  tags(["entries"])
  security(Responses.security("write"))

  operation(:create,
    operation_id: "createReply",
    summary: "Reply to a check-in, post or note",
    description:
      "At most 10 a minute per sign-in. The reply's `depth` is 0, as in this entry's own " <>
        "listing; a listing further up the conversation shows it deeper. A draft can't be " <>
        "replied to: 422 `not_published`.",
    parameters: [
      id: [in: :path, type: :string, required: true],
      "Idempotency-Key": [
        in: :header,
        type: :string,
        required: false,
        description:
          "Makes a retry safe. Send a new unique value, such as a UUID, with each reply and " <>
            "the same one when retrying: for 24 hours it returns the reply first posted, " <>
            "whatever the retry says. 1 to 255 printable ASCII characters."
      ]
    ],
    request_body: {"Reply", "application/json", ApiSchemas.ReplyCreate, required: true},
    responses:
      [created: Responses.ok("The reply", ApiSchemas.Reply)] ++
        Responses.auth() ++ Responses.not_found() ++ Responses.unprocessable()
  )

  def create(conn, %{"id" => id} = params) do
    scope = conn.assigns.current_scope

    with {:ok, once} <- once(conn),
         {:ok, note} <- AppReplies.create_reply(scope, id, params, urls(), once: once) do
      conn
      |> put_status(:created)
      |> put_view(json: ReplyJSON)
      |> render(:show,
        note: note,
        like_counts: Likes.count_active_likes_by_object_uris([note.uri]),
        # Always the person's own reply, which they can't like.
        liked: []
      )
    end
  end

  defp once(conn), do: conn |> get_req_header("idempotency-key") |> once(conn.assigns.app_grant)

  defp once([], _grant), do: {:ok, nil}

  defp once([key], grant) do
    if key =~ ~r/\A[ -~]{1,255}\z/, do: {:ok, {grant.id, key}}, else: invalid_key()
  end

  defp once(_several, _grant), do: invalid_key()

  defp invalid_key do
    {:error, {:invalid_field, :idempotency_key, "must be 1 to 255 printable ASCII characters"}}
  end

  defp urls, do: %{note_uri: &CanonicalRoutes.note_uri/1, note_url: &CanonicalRoutes.note_url/1}

  defp limit_replies(conn, _opts) do
    per_minute =
      Application.get_env(:revix, __MODULE__, []) |> Keyword.get(:replies_per_minute, 10)

    AppTokenAuth.rate_limit(conn, bucket: :app_replies, limit: per_minute, window_ms: 60_000)
  end
end
