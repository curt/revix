defmodule RevixWeb.AppGrantsLive do
  @moduledoc """
  Lists the apps a person is signed in to (their `Revix.AppAuth` grants) and
  signs them out.
  """
  use RevixWeb, :live_view

  alias Revix.AppAuth
  alias Revix.AppAuth.Client
  alias RevixWeb.AppScopes

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: gettext("Signed-in apps"), pending_revoke: nil)
     |> load_grants()}
  end

  @impl true
  def handle_event("request_revoke", %{"id" => id}, socket) do
    {:noreply, assign(socket, :pending_revoke, Enum.find(socket.assigns.grants, &(&1.id == id)))}
  end

  def handle_event("cancel_revoke", _params, socket) do
    {:noreply, assign(socket, :pending_revoke, nil)}
  end

  def handle_event("confirm_revoke", _params, socket) do
    revoke(socket.assigns.current_scope, socket.assigns.pending_revoke)
    {:noreply, socket |> assign(:pending_revoke, nil) |> load_grants()}
  end

  # The grant may already be gone, e.g. revoked in another tab.
  defp revoke(_scope, nil), do: :ok
  defp revoke(scope, grant), do: AppAuth.revoke_grant(scope, grant.id)

  defp load_grants(socket),
    do: assign(socket, :grants, AppAuth.list_grants(socket.assigns.current_scope))

  defp scope_names(grant), do: Enum.map_join(grant.scopes, ", ", &AppScopes.label/1)

  # A client dropped from the config still shows, by its id.
  defp client_name(client_id) do
    case Client.fetch(client_id) do
      {:ok, client} -> client.name
      {:error, :invalid_client} -> client_id
    end
  end
end
