defmodule RevixWeb.ApiV1.ImageController do
  @moduledoc """
  Photo uploads, stored unattached until a check-in or post takes them up by
  id. `Revix.Workers.PurgeUnattachedImagesWorker` removes those never used.
  """
  use RevixWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias Revix.Media
  alias RevixWeb.ApiSchemas
  alias RevixWeb.ApiV1.{ImageJSON, Responses}

  action_fallback RevixWeb.ApiV1.FallbackController

  tags(["images"])
  security(Responses.security("write"))

  operation(:create,
    operation_id: "uploadImage",
    summary: "Upload a photo; the file's content, not its name, must be an image",
    description:
      "At most 30 a minute per sign-in. Past 100 photos no entry uses yet: 422 " <>
        "`too_many_unattached`.",
    request_body: {"Photo", "multipart/form-data", ApiSchemas.ImageUpload, required: true},
    responses:
      [created: Responses.ok("Image", ApiSchemas.Image)] ++
        Responses.auth() ++ Responses.unprocessable()
  )

  def create(conn, params) do
    with {:ok, upload} <- upload(params["file"]),
         {:ok, image} <- Media.create_image(image_attrs(conn, upload, params), app_upload: true) do
      conn
      |> put_status(:created)
      |> put_view(json: ImageJSON)
      |> render(:show, image: image)
    end
  end

  # Only a file sent in the request will do; a string could name a path or URL.
  defp upload(%Plug.Upload{} = upload), do: {:ok, upload}
  defp upload(_file), do: {:error, {:invalid_field, :file, "must be an uploaded file"}}

  defp image_attrs(conn, upload, params) do
    %{
      file: upload,
      author_uri: conn.assigns.current_scope.person.uri,
      content_type: upload.content_type,
      original_filename: upload.filename,
      alt: params["alt"],
      caption: params["caption"]
    }
  end
end
