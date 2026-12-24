defmodule RevixWeb.ApiV1.MeController do
  @moduledoc "The signed-in person and their published entries."
  use RevixWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Revix.AppEntries
  alias RevixWeb.ApiSchemas
  alias RevixWeb.ApiV1.{EntryResponse, Paging, PersonJSON, Responses}

  tags(["me"])
  security(Responses.security("read"))

  operation(:show,
    operation_id: "getMe",
    summary: "The person the token belongs to",
    responses: [ok: Responses.ok("Person", ApiSchemas.Person)] ++ Responses.auth()
  )

  def show(conn, _params) do
    conn
    |> put_view(json: PersonJSON)
    |> render(:show, person: conn.assigns.current_scope.person)
  end

  operation(:entries,
    operation_id: "listMyEntries",
    summary: "Your published check-ins and posts, newest first",
    parameters: [
      limit: [in: :query, type: :integer, description: "At most 100, default 50"]
    ],
    responses: [ok: Responses.ok("Entries", ApiSchemas.Entries)] ++ Responses.auth()
  )

  def entries(conn, params) do
    entries = AppEntries.list_own_entries(conn.assigns.current_scope, limit: Paging.limit(params))
    EntryResponse.list(conn, entries)
  end
end
