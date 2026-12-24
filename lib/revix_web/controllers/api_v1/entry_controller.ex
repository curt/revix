defmodule RevixWeb.ApiV1.EntryController do
  @moduledoc """
  Any one entry the person may see, with its replies and the people who like
  it.
  """
  use RevixWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Revix.Entries.{Notes, Reader}
  alias Revix.Likes
  alias RevixWeb.ApiSchemas
  alias RevixWeb.ApiV1.{EntryResponse, Paging, PersonJSON, ReplyJSON, Responses}

  action_fallback RevixWeb.ApiV1.FallbackController

  tags(["entries"])
  security(Responses.security("read"))

  @id_param [id: [in: :path, type: :string, required: true]]

  operation(:show,
    operation_id: "getEntry",
    summary: "A check-in, post or note, from here or another server",
    parameters: @id_param,
    responses:
      [ok: Responses.ok("Entry", ApiSchemas.Entry)] ++ Responses.auth() ++ Responses.not_found()
  )

  def show(conn, %{"id" => id}) do
    with {:ok, entry} <- Reader.get_entry(id, conn.assigns.current_scope) do
      EntryResponse.show(conn, entry)
    end
  end

  operation(:replies,
    operation_id: "listReplies",
    summary: "The whole conversation below an entry, in reading order",
    parameters: @id_param,
    responses:
      [ok: Responses.ok("Replies", ApiSchemas.Replies)] ++
        Responses.auth() ++ Responses.not_found()
  )

  def replies(conn, %{"id" => id}) do
    scope = conn.assigns.current_scope

    with {:ok, rows} <- Reader.get_replies(id, scope) do
      uris = Enum.map(rows, & &1.note.uri)

      conn
      |> put_view(json: ReplyJSON)
      |> render(:index,
        rows: rows,
        like_counts: Likes.count_active_likes_by_object_uris(uris),
        liked: Likes.liked_among(scope.person.uri, uris),
        max_length: Notes.note_max_length(scope)
      )
    end
  end

  operation(:likes,
    operation_id: "listLikes",
    summary: "The people who like an entry, latest first",
    parameters: @id_param ++ Responses.page_params(),
    responses:
      [ok: Responses.ok("A page of people", ApiSchemas.Likes)] ++
        Responses.auth() ++ Responses.not_found() ++ Responses.unprocessable()
  )

  def likes(conn, %{"id" => id} = params) do
    limit = Paging.limit(params)

    with {:ok, entry} <- Reader.get_entry(id, conn.assigns.current_scope),
         {:ok, before} <- Paging.cursor(params) do
      {likes, next_cursor} =
        entry.uri
        |> Likes.list_likes(limit: limit + 1, before: before)
        |> Paging.page(limit)

      conn
      |> put_view(json: PersonJSON)
      |> render(:page, people: Enum.map(likes, & &1.author), next_cursor: next_cursor)
    end
  end
end
