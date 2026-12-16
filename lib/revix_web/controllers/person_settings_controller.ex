defmodule RevixWeb.PersonSettingsController do
  use RevixWeb, :controller

  alias Revix.People
  alias RevixWeb.PersonAuth

  import RevixWeb.PersonAuth, only: [require_sudo_mode: 2]

  plug :put_page_title, gettext_noop("Account settings")
  plug :require_sudo_for_credentials
  plug :assign_person_changesets

  # Changing the email or password needs a recent sign-in; the display name and
  # avatar don't, so the page itself is open to any signed-in person.
  @credential_actions ~w(update_email update_password)

  defp require_sudo_for_credentials(%{params: %{"action" => action}} = conn, opts)
       when action in @credential_actions,
       do: require_sudo_mode(conn, opts)

  defp require_sudo_for_credentials(%{private: %{phoenix_action: :confirm_email}} = conn, opts),
    do: require_sudo_mode(conn, opts)

  defp require_sudo_for_credentials(conn, _opts), do: conn

  def edit(conn, _params) do
    render(conn, :edit)
  end

  def update(conn, %{"action" => "update_display_name", "person" => params}) do
    person_params = Map.take(params, ["display_name"])
    person = conn.assigns.current_scope.person

    case People.update_person_display_name(person, person_params) do
      {:ok, _} ->
        conn
        |> put_flash(:info, gettext("Display name updated successfully."))
        |> redirect(to: ~p"/people/settings")

      {:error, changeset} ->
        render(conn, :edit, display_name_changeset: changeset)
    end
  end

  def update(conn, %{"action" => "update_summary", "person" => params}) do
    person_params = Map.take(params, ["summary"])
    person = conn.assigns.current_scope.person

    case People.update_person_summary(person, person_params) do
      {:ok, _} ->
        conn
        |> put_flash(:info, gettext("Tagline updated successfully."))
        |> redirect(to: ~p"/people/settings")

      {:error, changeset} ->
        render(conn, :edit, summary_changeset: changeset)
    end
  end

  def update(conn, %{"action" => "update_email", "person" => params}) do
    person_params = Map.take(params, ["email"])
    person = conn.assigns.current_scope.person

    case People.change_person_email(person, person_params) do
      %{valid?: true} = changeset ->
        People.deliver_person_update_email_instructions(
          Ecto.Changeset.apply_action!(changeset, :insert),
          person.email,
          &url(~p"/people/settings/confirm/#{&1}"),
          endpoint: RevixWeb.CanonicalRoutes.home_url()
        )

        conn
        |> put_flash(
          :info,
          gettext("A link to confirm your email change has been sent to the new address.")
        )
        |> redirect(to: ~p"/people/settings")

      changeset ->
        render(conn, :edit, email_changeset: %{changeset | action: :insert})
    end
  end

  def update(conn, %{"action" => "update_password", "person" => params}) do
    person_params = Map.take(params, ["password", "password_confirmation"])
    person = conn.assigns.current_scope.person

    case People.update_person_password(person, person_params) do
      {:ok, {person, expired_tokens}} ->
        PersonAuth.disconnect_sessions(expired_tokens)

        conn
        |> put_flash(:info, gettext("Password updated successfully."))
        |> PersonAuth.put_return_to(~p"/people/settings")
        |> PersonAuth.log_in_person(person)

      {:error, changeset} ->
        render(conn, :edit, password_changeset: changeset)
    end
  end

  def update(conn, %{"action" => "update_avatar", "person" => params}) do
    person_params = Map.take(params, ["avatar"])
    person = conn.assigns.current_scope.person

    case People.update_person_avatar(person, person_params) do
      {:ok, _} ->
        conn
        |> put_flash(:info, gettext("Avatar updated successfully."))
        |> redirect(to: ~p"/people/settings")

      {:error, changeset} ->
        render(conn, :edit, avatar_changeset: changeset)
    end
  end

  def confirm_email(conn, %{"token" => token}) do
    case People.update_person_email(conn.assigns.current_scope.person, token) do
      {:ok, _person} ->
        conn
        |> put_flash(:info, gettext("Email changed successfully."))
        |> redirect(to: ~p"/people/settings")

      {:error, _} ->
        conn
        |> put_flash(:error, gettext("Email change link is invalid or it has expired."))
        |> redirect(to: ~p"/people/settings")
    end
  end

  defp assign_person_changesets(conn, _opts) do
    person = conn.assigns.current_scope.person

    conn
    |> assign(:sudo_mode, People.sudo_mode?(person, -10))
    |> assign(:display_name_changeset, People.change_person_display_name(person))
    |> assign(:summary_changeset, People.change_person_summary(person))
    |> assign(:email_changeset, People.change_person_email(person))
    |> assign(:password_changeset, People.change_person_password(person))
    |> assign(:avatar_changeset, People.change_person_avatar(person, %{avatar: nil}))
  end

  defp put_page_title(conn, title) do
    assign(
      conn,
      :page_title,
      page_title(Gettext.gettext(RevixWeb.Gettext, title), conn.assigns.site.title)
    )
  end
end
