defmodule RevixWeb.ApiV1.CheckinController do
  @moduledoc "The person's check-ins: create, edit, publish, and list drafts."
  use RevixWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Revix.AppEntries
  alias Revix.Entries
  alias RevixWeb.ApiSchemas
  alias RevixWeb.ApiV1.{EntryResponse, IdempotencyKey, Responses}
  alias RevixWeb.CanonicalRoutes

  action_fallback RevixWeb.ApiV1.FallbackController

  @create_fields ~w(place_id content visibility starts_at_local starts_tz image_ids tags
                    companion_uris publish)
  @update_fields ~w(content visibility starts_at_local starts_tz image_ids tags)

  tags(["checkins"])

  @id_param [id: [in: :path, type: :string, required: true]]

  operation(:drafts,
    operation_id: "listCheckinDrafts",
    summary: "Your draft check-ins, last edited first",
    security: Responses.security("read"),
    responses: [ok: Responses.ok("Entries", ApiSchemas.Entries)] ++ Responses.auth()
  )

  def drafts(conn, _params) do
    drafts = Entries.get_draft_checkins_for_person(conn.assigns.current_scope.person)
    EntryResponse.list(conn, drafts)
  end

  operation(:create,
    operation_id: "createCheckin",
    summary: "Save a check-in as a draft, or publish it",
    security: Responses.security("write"),
    parameters: [IdempotencyKey.parameter()],
    request_body: {"Check-in", "application/json", ApiSchemas.CheckinCreate, required: true},
    responses:
      [created: Responses.ok("Check-in", ApiSchemas.Entry)] ++
        Responses.auth() ++ Responses.unprocessable()
  )

  def create(conn, params) do
    with {:ok, once} <- IdempotencyKey.fetch(conn),
         {:ok, checkin} <-
           AppEntries.create_checkin(
             conn.assigns.current_scope,
             Map.take(params, @create_fields),
             CanonicalRoutes.app_entry_urls(),
             once: once
           ) do
      conn |> put_status(:created) |> EntryResponse.show(checkin)
    end
  end

  operation(:update,
    operation_id: "updateCheckin",
    summary: "Edit your check-in; a published one is re-delivered",
    security: Responses.security("write"),
    parameters: @id_param,
    request_body: {"Changes", "application/json", ApiSchemas.CheckinUpdate, required: true},
    responses:
      [ok: Responses.ok("Check-in", ApiSchemas.Entry)] ++
        Responses.auth() ++ Responses.not_found() ++ Responses.unprocessable()
  )

  def update(conn, %{"id" => id} = params) do
    with {:ok, checkin} <-
           AppEntries.update_checkin(
             conn.assigns.current_scope,
             id,
             Map.take(params, @update_fields),
             CanonicalRoutes.app_entry_urls()
           ) do
      EntryResponse.show(conn, checkin)
    end
  end

  operation(:publish,
    operation_id: "publishCheckin",
    summary: "Publish your draft check-in",
    security: Responses.security("write"),
    parameters: @id_param,
    responses:
      [
        ok: Responses.ok("Check-in", ApiSchemas.Entry),
        conflict: {"Already published", "application/json", ApiSchemas.Error}
      ] ++ Responses.auth() ++ Responses.not_found()
  )

  def publish(conn, %{"id" => id}) do
    with {:ok, checkin} <- AppEntries.publish_checkin(conn.assigns.current_scope, id) do
      EntryResponse.show(conn, checkin)
    end
  end
end
