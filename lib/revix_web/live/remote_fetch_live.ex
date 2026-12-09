defmodule RevixWeb.RemoteFetchLive do
  @moduledoc """
  Owner-only page for pulling in a remote note or checkin by its URL, or
  updating one already saved here. On success it opens the entry's page here;
  otherwise it keeps the URL and says why the fetch failed.
  """
  use RevixWeb, :live_view

  alias Revix.Federation.RemoteEntries
  alias RevixWeb.CanonicalRoutes

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Fetch a remote entry", error: nil, fetching: false)
     |> assign_form("")}
  end

  @impl true
  def handle_event("edit", %{"fetch" => %{"url" => url}}, socket),
    do: {:noreply, socket |> assign(error: nil) |> assign_form(url)}

  def handle_event("fetch", %{"fetch" => %{"url" => url}}, socket) do
    {:noreply,
     socket
     |> assign(error: nil, fetching: true)
     |> assign_form(url)
     |> start_async(:fetch, fn -> RemoteEntries.fetch_entry(url) end)}
  end

  @impl true
  def handle_async(:fetch, {:ok, {:ok, entry}}, socket),
    do: {:noreply, redirect(socket, to: entry_path(entry))}

  def handle_async(:fetch, {:ok, {:updated, entry}}, socket),
    do: {:noreply, opened(socket, entry, "Updated from the original.")}

  def handle_async(:fetch, {:ok, {:existing, entry}}, socket),
    do: {:noreply, opened(socket, entry, "That's from this site, so there's nothing to fetch.")}

  def handle_async(:fetch, {:ok, {:stale, entry, reason}}, socket) do
    {:noreply,
     socket
     |> put_flash(:error, "Couldn't update the copy saved here: " <> error_message(reason))
     |> redirect(to: entry_path(entry))}
  end

  def handle_async(:fetch, {:ok, {:error, reason}}, socket),
    do: {:noreply, failed(socket, error_message(reason))}

  def handle_async(:fetch, {:exit, _reason}, socket),
    do: {:noreply, failed(socket, "Something went wrong while fetching.")}

  defp opened(socket, entry, message),
    do: socket |> put_flash(:info, message) |> redirect(to: entry_path(entry))

  # The button was disabled while the fetch ran, which drops keyboard focus;
  # put it back in the field so the address can be fixed straight away.
  defp failed(socket, message) do
    socket
    |> assign(error: message, fetching: false)
    |> push_event("focus-element", %{id: "fetch_url"})
  end

  defp assign_form(socket, url), do: assign(socket, :form, to_form(%{"url" => url}, as: :fetch))

  defp entry_path(%{origin: :remote, id: id}), do: CanonicalRoutes.note_path(id)
  defp entry_path(%{type: :checkin, id: id}), do: CanonicalRoutes.checkin_path(id)
  defp entry_path(%{type: :post, id: id}), do: CanonicalRoutes.post_path(id)
  defp entry_path(%{id: id}), do: CanonicalRoutes.note_path(id)

  @doc false
  def error_message(:invalid_url), do: "Enter a full URL, starting with https://."
  def error_message(:unsafe_url), do: "That address isn't allowed. It must be a public https URL."
  def error_message(:blocked), do: "That person or server is blocked."
  def error_message(:not_found), do: "Nothing was found at that address."

  def error_message({:http_error, status}) when status in [404, 410],
    do: "The server says that post doesn't exist, or it was deleted."

  def error_message({:http_error, status}) when status in [401, 403],
    do: "That server only answers signed requests, which Revix doesn't send yet."

  def error_message({:http_error, status}),
    do: "The server answered with an error (HTTP #{status})."

  def error_message(:not_public), do: "That post isn't public, so it wasn't saved."

  def error_message(:unsupported_type),
    do: "That address isn't a note or checkin. Profiles can't be fetched here."

  def error_message(:no_author), do: "That post doesn't say who wrote it."

  def error_message(:not_owner),
    do: "That post now names a different author, so the copy here wasn't changed."

  def error_message(reason)
      when reason in [:id_mismatch, :actor_id_origin_mismatch] or
             is_struct(reason, Ecto.Changeset),
      do: "The server's answer didn't check out: it claimed to come from somewhere else."

  def error_message(reason) when reason in [:invalid_json, :invalid_object],
    do: "The server didn't answer with an ActivityPub object."

  def error_message(:too_large), do: "The server's answer was too large."
  def error_message(:too_many_redirects), do: "That address redirects too many times."
  def error_message(_reason), do: "Couldn't reach that server."

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} site={@site}>
      <div class="mx-auto max-w-3xl">
        <.header>
          Fetch a remote entry
          <:subtitle>
            Paste the address of a public note or checkin on another server. It's saved here
            with its author and opened, but it stays out of activity lists unless you follow
            the author. If nobody here likes, replies to or tags it within a week, it's removed.
          </:subtitle>
        </.header>

        <.form
          for={@form}
          id="remote-fetch-form"
          phx-change="edit"
          phx-submit="fetch"
          class="mt-6 rounded-xl border border-base-300 bg-base-100 p-4 shadow-sm"
        >
          <.input
            field={@form[:url]}
            type="url"
            label="Address"
            placeholder="https://example.social/@someone/123"
            required
            autocomplete="off"
            autofocus
            aria-invalid={@error && "true"}
            aria-describedby={@error && "remote-fetch-error"}
          />
          <p
            :if={@error}
            id="remote-fetch-error"
            role="alert"
            class="mb-3 flex items-start gap-2 text-sm text-warning"
          >
            <.icon name="hero-exclamation-triangle" class="w-5 h-5 shrink-0" />
            <span>{@error}</span>
          </p>
          <div class="flex flex-wrap items-center gap-3">
            <.button id="remote-fetch-submit" phx-disable-with="Fetching…" disabled={@fetching}>
              {if @fetching, do: "Fetching…", else: "Fetch"}
            </.button>
            <p
              :if={@fetching}
              id="remote-fetch-progress"
              role="status"
              class="text-sm text-base-content/70"
            >
              This can take a little while for posts with photos.
            </p>
          </div>
        </.form>
      </div>
    </Layouts.app>
    """
  end
end
