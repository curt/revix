defmodule RevixWeb.ApiTokensLive do
  use RevixWeb, :live_view

  alias Revix.ApiTokens

  @impl true
  def mount(_params, session, socket) do
    {:ok,
     socket
     |> assign(page_title: gettext("API tokens"), new_token: nil, pending_revoke: nil)
     |> put_private(:revix_person_session_token, session["person_token"])
     |> assign_form(ApiTokens.change_token())
     |> load_tokens()}
  end

  @impl true
  def handle_event("validate", %{"api_token" => params}, socket) do
    changeset =
      params |> token_params() |> ApiTokens.change_token() |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"api_token" => params}, socket) do
    socket.private[:revix_person_session_token]
    |> ApiTokens.create_token_from_session(token_params(params))
    |> saved(socket)
  end

  def handle_event("request_revoke", %{"id" => id}, socket) do
    {:noreply, assign(socket, :pending_revoke, Enum.find(socket.assigns.tokens, &(&1.id == id)))}
  end

  def handle_event("cancel_revoke", _params, socket) do
    {:noreply, assign(socket, :pending_revoke, nil)}
  end

  def handle_event("confirm_revoke", _params, socket) do
    revoke(socket.assigns.current_scope, socket.assigns.pending_revoke)
    {:noreply, socket |> assign(:pending_revoke, nil) |> load_tokens()}
  end

  # The token itself exists only in this assign: it isn't stored, so it can't
  # be shown again once the page is left.
  defp saved({:ok, token, plain}, socket) do
    {:noreply,
     socket
     |> assign(:new_token, %{name: token.name, value: plain})
     |> assign_form(ApiTokens.change_token())
     |> load_tokens()}
  end

  defp saved({:error, :reauthenticate}, socket) do
    {:noreply,
     socket
     |> put_flash(:error, gettext("Sign in again to create an API token."))
     |> redirect(to: ~p"/people/signin?return_to=/settings/tokens")}
  end

  defp saved({:error, :forbidden}, socket) do
    {:noreply,
     socket
     |> put_flash(:error, gettext("You no longer have permission to create API tokens."))
     |> redirect(to: ~p"/")}
  end

  defp saved({:error, changeset}, socket), do: {:noreply, assign_form(socket, changeset)}

  # The token may already be gone, e.g. revoked in another tab.
  defp revoke(_scope, nil), do: :ok
  defp revoke(scope, token), do: ApiTokens.revoke_token(scope, token.id)

  # Only the permitted keys reach the changeset.
  defp token_params(params), do: Map.take(params, ["name", "expires_in_days"])

  defp assign_form(socket, changeset), do: assign(socket, :form, to_form(changeset))

  defp load_tokens(socket) do
    assign(socket,
      tokens: ApiTokens.list_tokens(socket.assigns.current_scope),
      now: DateTime.utc_now()
    )
  end

  defp expired?(token, now), do: DateTime.compare(token.expires_at, now) != :gt

  defp last_used(nil), do: gettext("Never used")
  defp last_used(datetime), do: gettext("last used %{date}", date: format_date(datetime))
end
