defmodule RevixWeb.ImportController do
  @moduledoc """
  The import API: `PUT`s a place, photo, person, or checkin/post/note under
  the id the source chose. `?overwrite=true` replaces an object that already
  exists, except a person, who is never replaced; without it, the object is
  left alone and reported as skipped. Requests are authenticated by
  `RevixWeb.Plugs.ApiTokenAuth`.
  """

  use RevixWeb, :controller

  alias Revix.ImportCapacity
  alias Revix.Imports
  alias RevixWeb.ImportJSON

  @place_fields ~w(name latitude longitude altitude content)
  @image_fields ~w(alt caption)
  @person_fields ~w(email display_name notification_schedule avatar)
  @entry_fields ~w(type name content published_at_utc published_tz starts_at_utc starts_tz
                   place_id place_ids image_ids tags author_id in_reply_to_id)

  def place(conn, %{"id" => id} = params) do
    opts = [
      uri_fn: &place_uri/1,
      url_fn: &place_url/1,
      checkin_uri_fn: &checkin_uri/1,
      checkin_url_fn: &checkin_url/1,
      overwrite: overwrite?(params)
    ]

    ImportCapacity.run(fn ->
      conn.assigns.current_scope
      |> Imports.put_place(id, Map.take(params, @place_fields), opts)
    end)
    |> respond(conn)
  end

  def image(conn, %{"id" => id} = params) do
    attrs =
      params
      |> Map.take(@image_fields)
      |> Map.put("file", upload(params["file"]))

    ImportCapacity.run(fn ->
      conn.assigns.current_scope
      |> Imports.put_image(id, attrs, overwrite: overwrite?(params))
    end)
    |> respond(conn)
  end

  # Imports.put_person/4 refuses an avatar that isn't an uploaded file.
  def person(conn, %{"id" => id} = params) do
    opts = [uri_fn: &person_uri/1, url_fn: &person_url/2]

    ImportCapacity.run(fn ->
      conn.assigns.current_scope
      |> Imports.put_person(id, Map.take(params, @person_fields), opts)
    end)
    |> respond(conn)
  end

  def entry(conn, %{"id" => id} = params) do
    opts = [
      uri_fn: &entry_uri/2,
      url_fn: &entry_url/1,
      tag_uri_fn: &tag_uri/1,
      overwrite: overwrite?(params)
    ]

    ImportCapacity.run(fn ->
      conn.assigns.current_scope
      |> Imports.put_entry(id, Map.take(params, @entry_fields), opts)
    end)
    |> respond(conn)
  end

  # Only a file sent in the request will do; a string could name a path or URL.
  defp upload(%Plug.Upload{} = upload), do: upload
  defp upload(_file), do: nil

  defp overwrite?(%{"overwrite" => "true"}), do: true
  defp overwrite?(_params), do: false

  defp entry_uri(:checkin, id), do: checkin_uri(id)
  defp entry_uri(:post, id), do: post_uri(id)
  defp entry_uri(:note, id), do: note_uri(id)

  defp entry_url(%{type: :checkin} = checkin), do: checkin_url(checkin)
  defp entry_url(%{type: :post} = post), do: post_url(post)
  defp entry_url(%{type: :note, id: id}), do: note_url(id)

  defp respond({:ok, status, object}, conn) do
    conn
    |> put_status(http_status(status))
    |> json(ImportJSON.written(status, object))
  end

  defp respond({:error, :import_busy}, conn) do
    conn
    |> put_resp_header("retry-after", "1")
    |> put_status(:service_unavailable)
    |> json(ImportJSON.error(:import_busy))
  end

  defp respond({:error, reason}, conn) do
    conn
    |> put_status(error_status(reason))
    |> json(ImportJSON.error(reason))
  end

  defp http_status(:created), do: :created
  defp http_status(_skipped_or_overwritten), do: :ok

  defp error_status(:forbidden), do: :forbidden
  defp error_status(:conflict), do: :conflict
  defp error_status({:missing, _kind, _id}), do: :not_found
  defp error_status(_invalid), do: :unprocessable_entity
end
