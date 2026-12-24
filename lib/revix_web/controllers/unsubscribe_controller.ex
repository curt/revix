defmodule RevixWeb.UnsubscribeController do
  @moduledoc """
  Turns one kind of optional email off from the signed link in each email,
  without sign-in. `create` is also the RFC 8058 one-click target, so its route
  skips CSRF protection; the signed token is the credential.
  """

  use RevixWeb, :controller

  alias Revix.Notifications
  alias Revix.People
  alias RevixWeb.UnsubscribeToken

  def show(conn, %{"token" => token}) do
    case subscription_for(token) do
      {:ok, _kind, _person} -> render_page(conn, :show, gettext("Unsubscribe"), token: token)
      {:error, _reason} -> invalid(conn)
    end
  end

  def create(conn, %{"token" => token}) do
    case subscription_for(token) do
      {:ok, kind, person} ->
        {:ok, _person} = Notifications.unsubscribe(person, kind)
        render_page(conn, :done, gettext("Unsubscribed"))

      {:error, _reason} ->
        invalid(conn)
    end
  end

  defp subscription_for(token) do
    with {:ok, {kind, id}} <- UnsubscribeToken.verify(token),
         {:ok, person} <- People.get_person(id) do
      {:ok, kind, person}
    end
  end

  defp invalid(conn) do
    conn
    |> put_status(:bad_request)
    |> render_page(:invalid, gettext("Unsubscribe"))
  end

  defp render_page(conn, template, title, assigns \\ []) do
    render(conn, template, [page_title: page_title(title, conn.assigns.site.title)] ++ assigns)
  end
end
