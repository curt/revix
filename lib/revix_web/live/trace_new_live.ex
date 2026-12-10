defmodule RevixWeb.TraceNewLive do
  @moduledoc "Uploads a GPX trace. Contributors and owners only."
  use RevixWeb, :live_view

  alias Revix.People.Scope
  alias Revix.Traces

  @impl true
  def mount(_params, _session, socket) do
    socket.assigns.current_scope
    |> Scope.contributor?()
    |> mount_for(socket)
  end

  defp mount_for(false, socket) do
    {:ok,
     socket
     |> put_flash(:error, gettext("Only contributors can upload traces."))
     |> redirect(to: ~p"/traces")}
  end

  defp mount_for(true, socket) do
    {:ok,
     socket
     |> assign(:page_title, gettext("Upload a trace"))
     |> assign(:form, to_form(%{"name" => "", "timezone" => nil}, as: :trace))
     |> assign(:timezones, Tzdata.zone_list() |> Enum.sort())
     |> assign(:upload_error, nil)
     |> allow_upload(:gpx, accept: ~w(.gpx), max_entries: 1, max_file_size: 20_000_000)}
  end

  @impl true
  # The browser's zone is only a default: it never replaces a chosen one.
  # The browser's zone is only a default: it never replaces a chosen one.
  def handle_event("set_timezone", %{"timezone" => tz}, socket) do
    params = default_timezone(socket.assigns.form.params, tz)
    {:noreply, assign(socket, :form, to_form(params, as: :trace))}
  end

  def handle_event("validate", %{"trace" => params}, socket),
    do: {:noreply, assign(socket, :form, to_form(params, as: :trace))}

  def handle_event("cancel_upload", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :gpx, ref)}

  def handle_event("save", %{"trace" => params}, socket) do
    attrs = %{"name" => params["name"], "timezone" => params["timezone"]}

    socket
    |> consume_uploaded_entries(:gpx, fn %{path: path}, entry ->
      upload = %Plug.Upload{
        path: path,
        filename: entry.client_name,
        content_type: entry.client_type
      }

      {:ok, Traces.create_trace(socket.assigns.current_scope, upload, attrs)}
    end)
    |> saved(socket, params)
  end

  defp default_timezone(%{"timezone" => nil} = params, tz), do: %{params | "timezone" => tz}
  defp default_timezone(params, _tz), do: params

  defp saved([{:ok, trace}], socket, _params),
    do:
      {:noreply,
       socket
       |> put_flash(:info, gettext("Trace uploaded."))
       |> redirect(to: ~p"/traces/#{trace.id}/edit")}

  defp saved([], socket, params),
    do: failed(socket, params, gettext("Choose a GPX file to upload."))

  defp saved([{:error, reason}], socket, params),
    do: failed(socket, params, error_message(reason))

  defp failed(socket, params, message) do
    {:noreply, assign(socket, form: to_form(params, as: :trace), upload_error: message)}
  end

  defp error_message(:invalid_file_type), do: gettext("That file isn't a GPX file.")
  defp error_message(:invalid_gpx), do: gettext("That GPX file couldn't be read.")

  defp error_message(:no_timed_trackpoints),
    do: gettext("That GPX file has no timestamps, so it can't be a recorded trace.")

  defp error_message(%Ecto.Changeset{}),
    do: gettext("Check the name and time zone, then try again.")
end
