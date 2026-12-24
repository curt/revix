defmodule RevixWeb.ApiV1.TimelineController do
  @moduledoc "The person's timeline."
  use RevixWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Revix.Entries.Timeline
  alias RevixWeb.ApiSchemas
  alias RevixWeb.ApiV1.{EntryResponse, Paging, Responses}

  action_fallback RevixWeb.ApiV1.FallbackController

  tags(["entries"])

  operation(:index,
    operation_id: "getTimeline",
    summary: "What you and the people you follow published, newest first",
    description:
      "Check-ins, posts and notes that aren't replies. Pull again without a cursor for news.",
    security: Responses.security("read"),
    parameters: Responses.page_params(),
    responses:
      [ok: Responses.ok("A page of entries", ApiSchemas.Timeline)] ++
        Responses.auth() ++ Responses.unprocessable()
  )

  def index(conn, params) do
    limit = Paging.limit(params)

    with {:ok, before} <- Paging.cursor(params) do
      {entries, next_cursor} =
        conn.assigns.current_scope
        |> Timeline.list(limit: limit + 1, before: before)
        |> Paging.page(limit)

      EntryResponse.list(conn, entries, :timeline, next_cursor: next_cursor)
    end
  end
end
