defmodule RevixWeb.ApiV1.LikeController do
  @moduledoc """
  Liking and unliking any one entry the person may see. Both can be repeated
  safely.
  """
  use RevixWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Revix.Entries.{Conversations, Reader}
  alias Revix.Likes
  alias RevixWeb.ApiSchemas
  alias RevixWeb.ApiV1.Responses

  action_fallback RevixWeb.ApiV1.FallbackController

  tags(["entries"])
  security(Responses.security("write"))

  @id_param [id: [in: :path, type: :string, required: true]]

  operation(:update,
    operation_id: "likeEntry",
    summary: "Like an entry; no effect if you already do",
    description: "Your own entry can't be liked: 422 `self_like`.",
    parameters: @id_param,
    request_body: {"Where you are", "application/json", ApiSchemas.EntryLike, required: true},
    responses:
      [ok: Responses.ok("Its likes now", ApiSchemas.LikeState)] ++
        Responses.auth() ++ Responses.not_found() ++ Responses.unprocessable()
  )

  def update(conn, %{"id" => id} = params) do
    scope = conn.assigns.current_scope

    with {:ok, entry, root} <- Reader.get_with_root(id, scope),
         {:ok, tz} <- timezone(params["published_tz"]),
         {:ok, _like} <- like(scope, entry, tz, root) do
      state(conn, entry)
    end
  end

  operation(:delete,
    operation_id: "unlikeEntry",
    summary: "Take back a like; no effect if there is none",
    parameters: @id_param,
    responses:
      [ok: Responses.ok("Its likes now", ApiSchemas.LikeState)] ++
        Responses.auth() ++ Responses.not_found()
  )

  def delete(conn, %{"id" => id}) do
    scope = conn.assigns.current_scope

    with {:ok, entry, root} <- Reader.get_with_root(id, scope) do
      _liked_or_not = Likes.unlike_entry(scope, entry.uri, Conversations.thread_uri(root))
      state(conn, entry)
    end
  end

  defp like(scope, entry, tz, root) do
    scope
    |> Likes.like_entry(entry.uri, tz, Conversations.thread_uri(root))
    |> named_timezone()
  end

  defp named_timezone({:error, :invalid_timezone}), do: invalid_timezone()
  defp named_timezone(result), do: result

  defp timezone(blank) when blank in [nil, ""],
    do: {:error, {:invalid_field, :published_tz, "can't be blank"}}

  defp timezone(tz) when is_binary(tz), do: {:ok, tz}
  defp timezone(_tz), do: invalid_timezone()

  defp invalid_timezone,
    do: {:error, {:invalid_field, :published_tz, "is not a valid timezone"}}

  defp state(conn, %{uri: uri}) do
    json(conn, %{
      liked: Likes.liked_by?(conn.assigns.current_scope.person.uri, uri),
      like_count: Likes.count_active_likes(uri)
    })
  end
end
