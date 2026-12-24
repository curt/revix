defmodule RevixWeb.ApiV1.PostController do
  @moduledoc "The person's posts: create, edit, publish, and list drafts."
  use RevixWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Revix.AppEntries
  alias Revix.Entries
  alias RevixWeb.ApiSchemas
  alias RevixWeb.ApiV1.{EntryResponse, IdempotencyKey, Responses}
  alias RevixWeb.CanonicalRoutes

  action_fallback RevixWeb.ApiV1.FallbackController

  @create_fields ~w(name content visibility place_ids image_ids tags companion_uris
                    published_tz publish)
  @update_fields ~w(name content visibility image_ids tags)

  tags(["posts"])

  @id_param [id: [in: :path, type: :string, required: true]]

  operation(:drafts,
    operation_id: "listPostDrafts",
    summary: "Your draft posts, last edited first",
    security: Responses.security("read"),
    responses: [ok: Responses.ok("Entries", ApiSchemas.Entries)] ++ Responses.auth()
  )

  def drafts(conn, _params) do
    drafts = Entries.get_draft_posts_for_person(conn.assigns.current_scope.person)
    EntryResponse.list(conn, drafts)
  end

  operation(:create,
    operation_id: "createPost",
    summary: "Save a post as a draft, or publish it",
    security: Responses.security("write"),
    parameters: [IdempotencyKey.parameter()],
    request_body: {"Post", "application/json", ApiSchemas.PostCreate, required: true},
    responses:
      [created: Responses.ok("Post", ApiSchemas.Entry)] ++
        Responses.auth() ++ Responses.unprocessable()
  )

  def create(conn, params) do
    with {:ok, once} <- IdempotencyKey.fetch(conn),
         {:ok, post} <-
           AppEntries.create_post(
             conn.assigns.current_scope,
             Map.take(params, @create_fields),
             CanonicalRoutes.app_entry_urls(),
             once: once
           ) do
      conn |> put_status(:created) |> EntryResponse.show(post)
    end
  end

  operation(:update,
    operation_id: "updatePost",
    summary: "Edit your post; a published one is re-delivered",
    security: Responses.security("write"),
    parameters: @id_param,
    request_body: {"Changes", "application/json", ApiSchemas.PostUpdate, required: true},
    responses:
      [ok: Responses.ok("Post", ApiSchemas.Entry)] ++
        Responses.auth() ++ Responses.not_found() ++ Responses.unprocessable()
  )

  def update(conn, %{"id" => id} = params) do
    with {:ok, post} <-
           AppEntries.update_post(
             conn.assigns.current_scope,
             id,
             Map.take(params, @update_fields),
             CanonicalRoutes.app_entry_urls()
           ) do
      EntryResponse.show(conn, post)
    end
  end

  operation(:publish,
    operation_id: "publishPost",
    summary: "Publish your draft post in the given zone",
    security: Responses.security("write"),
    parameters: @id_param,
    request_body: {"Zone", "application/json", ApiSchemas.PostPublish, required: true},
    responses:
      [
        ok: Responses.ok("Post", ApiSchemas.Entry),
        conflict: {"Already published", "application/json", ApiSchemas.Error}
      ] ++ Responses.auth() ++ Responses.not_found() ++ Responses.unprocessable()
  )

  def publish(conn, %{"id" => id} = params) do
    with {:ok, post} <-
           AppEntries.publish_post(
             conn.assigns.current_scope,
             id,
             Map.take(params, ["published_tz"]),
             CanonicalRoutes.app_entry_urls()
           ) do
      EntryResponse.show(conn, post)
    end
  end
end
