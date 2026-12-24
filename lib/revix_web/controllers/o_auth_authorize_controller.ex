defmodule RevixWeb.OAuthAuthorizeController do
  @moduledoc """
  The consent page of the OAuth authorization code flow: a signed-in person
  allows or denies an app's request, and the answer goes to the app's
  redirect URI. Requests that name an unknown app or redirect URI get an
  error page instead, so they can't redirect anywhere.
  """
  use RevixWeb, :controller

  alias Revix.AppAuth
  alias RevixWeb.Plugs.ContentSecurityPolicy

  @request_keys ~w(response_type client_id redirect_uri scope state code_challenge code_challenge_method)

  def new(conn, params) do
    params
    |> AppAuth.validate_authorization()
    |> consent(conn, params)
  end

  def create(conn, params) do
    params
    |> AppAuth.validate_authorization()
    |> decide(conn, params)
  end

  defp consent({:ok, request}, conn, params) do
    conn
    |> ContentSecurityPolicy.allow_form_action(scheme(request.redirect_uri))
    |> assign(:page_title, allow_title(request.client.name, conn.assigns.site.title))
    |> render(:new, request: request, hidden: Map.take(params, @request_keys))
  end

  defp consent(error, conn, params), do: refuse(error, conn, params)

  defp decide({:ok, request}, conn, %{"decision" => "approve"}) do
    {:ok, code} = AppAuth.create_code(conn.assigns.current_scope, request)
    redirect_to_app(conn, request.redirect_uri, code: code, state: request.state)
  end

  defp decide({:ok, request}, conn, _params),
    do: redirect_to_app(conn, request.redirect_uri, error: "access_denied", state: request.state)

  defp decide(error, conn, params), do: refuse(error, conn, params)

  defp refuse({:error, reason}, conn, _params)
       when reason in [:invalid_client, :invalid_redirect_uri] do
    conn
    |> put_status(:bad_request)
    |> put_page_title(gettext_noop("App sign-in failed"))
    |> render(:error, reason: reason)
  end

  defp refuse({:error, reason}, conn, params),
    do: redirect_to_app(conn, params["redirect_uri"], error: reason, state: state(params))

  defp state(%{"state" => state}) when is_binary(state), do: state
  defp state(_params), do: nil

  defp redirect_to_app(conn, redirect_uri, query) do
    query = Enum.reject(query, fn {_key, value} -> is_nil(value) end)
    redirect(conn, external: redirect_uri <> "?" <> URI.encode_query(query))
  end

  defp scheme(uri), do: URI.parse(uri).scheme <> ":"

  defp allow_title(app, site_title),
    do: page_title(gettext("Allow %{app}?", app: app), site_title)
end
