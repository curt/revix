defmodule RevixWeb.DigestUnsubscribeController do
  @moduledoc """
  Turns a person's digest emails off from the signed link in each digest,
  without sign-in. `create` is also the RFC 8058 one-click target, so its route
  skips CSRF protection; the signed token is the credential.
  """

  use RevixWeb, :controller

  alias Revix.Notifications
  alias Revix.People
  alias RevixWeb.DigestUnsubscribeToken

  def show(conn, %{"token" => token}) do
    case person_for(token) do
      {:ok, _person} -> render_page(conn, :show, gettext("Unsubscribe"), token: token)
      {:error, _reason} -> invalid(conn)
    end
  end

  def create(conn, %{"token" => token}) do
    case person_for(token) do
      {:ok, person} ->
        {:ok, _person} = Notifications.set_schedule(person, :none)
        render_page(conn, :done, gettext("Unsubscribed"))

      {:error, _reason} ->
        invalid(conn)
    end
  end

  defp person_for(token) do
    with {:ok, id} <- DigestUnsubscribeToken.verify(token) do
      People.get_person(id)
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
