defmodule RevixWeb.PersonSessionController do
  use RevixWeb, :controller

  alias Revix.People
  alias RevixWeb.PersonAuth
  alias RevixWeb.SignInThrottle

  plug :put_page_title, gettext_noop("Sign in")

  def new(conn, params) do
    link_sent = link_sent(conn.assigns.flash)
    email = sent_to(link_sent) || current_email(conn)
    form = Phoenix.Component.to_form(%{"email" => email}, as: "person")

    conn
    |> PersonAuth.store_return_to(params)
    |> render(:new, form: form, link_sent: link_sent)
  end

  # Set by a sign-in link request here or by registration, just before the
  # redirect back to this page.
  defp link_sent(%{"sign_in_link_sent" => email}), do: {:sign_in, email}
  defp link_sent(%{"sign_up_link_sent" => email}), do: {:sign_up, email}
  defp link_sent(_flash), do: nil

  defp sent_to({_reason, email}), do: email
  defp sent_to(nil), do: nil

  defp current_email(conn),
    do: get_in(conn.assigns, [:current_scope, Access.key(:person), Access.key(:email)])

  # magic link login
  def create(conn, %{"person" => %{"token" => token} = person_params} = params) do
    info =
      case params do
        %{"_action" => "confirmed"} -> gettext("Person confirmed successfully.")
        _ -> gettext("Welcome back!")
      end

    case People.login_person_by_magic_link(token) do
      {:ok, {person, expired_tokens}} ->
        PersonAuth.disconnect_sessions(expired_tokens)

        conn
        |> put_flash(:info, info)
        |> PersonAuth.log_in_person(person, person_params)

      {:error, :not_found} ->
        conn
        |> put_flash(:error, gettext("The link is invalid or it has expired."))
        |> render(:new, form: Phoenix.Component.to_form(%{}, as: "person"))
    end
  end

  # The six-digit code from the sign-in email.
  def create(conn, %{"person" => %{"code" => code, "email" => email} = person_params}) do
    conn
    |> SignInThrottle.check(:code, email)
    |> code_sign_in(conn, email, code, person_params)
  end

  # The sign-in link button, even if a password manager filled the password.
  def create(conn, %{"person" => %{"via" => "magic_link", "email" => email} = person_params}) do
    conn
    |> SignInThrottle.check(:magic_link, email)
    |> request_magic_link(conn, email, person_params)
  end

  # email + password login
  def create(conn, %{"person" => %{"email" => email, "password" => password} = person_params})
      when password != "" do
    conn
    |> SignInThrottle.check(:password, email)
    |> password_sign_in(conn, email, password, person_params)
  end

  # magic link request, including Enter in the email field with no password
  def create(conn, %{"person" => %{"email" => email} = person_params}) do
    conn
    |> SignInThrottle.check(:magic_link, email)
    |> request_magic_link(conn, email, person_params)
  end

  defp code_sign_in({:error, :rate_limited}, conn, _email, _code, person_params),
    do: rate_limited(conn, person_params, {:sign_in, person_params["email"]})

  defp code_sign_in(:ok, conn, email, code, person_params) do
    case People.login_person_by_code(email, code) do
      {:ok, {person, expired_tokens}} ->
        PersonAuth.disconnect_sessions(expired_tokens)

        conn
        |> put_flash(:info, gettext("Welcome back!"))
        |> PersonAuth.log_in_person(person, person_params)

      {:error, :not_found} ->
        conn
        |> put_flash(:error, gettext("The code is wrong or has expired."))
        |> render(:new,
          form: Phoenix.Component.to_form(%{"email" => email}, as: "person"),
          link_sent: {:sign_in, email}
        )
    end
  end

  defp password_sign_in({:error, :rate_limited}, conn, _email, _password, person_params),
    do: rate_limited(conn, person_params)

  defp password_sign_in(:ok, conn, email, password, person_params) do
    if person = People.get_person_by_email_and_password(email, password) do
      conn
      |> put_flash(:info, gettext("Welcome back!"))
      |> PersonAuth.log_in_person(person, person_params)
    else
      form = Phoenix.Component.to_form(person_params, as: "person")

      # In order to prevent user enumeration attacks, don't disclose whether the email is registered.
      conn
      |> put_flash(:error, gettext("Invalid email or password"))
      |> render(:new, form: form)
    end
  end

  defp request_magic_link({:error, :rate_limited}, conn, _email, person_params),
    do: rate_limited(conn, person_params)

  defp request_magic_link(:ok, conn, email, _person_params) do
    email
    |> People.get_local_person_by_email()
    |> deliver_magic_link()

    conn
    |> put_flash(:sign_in_link_sent, email)
    |> redirect(to: ~p"/people/signin")
  end

  # Unknown addresses get no email but the same response, so the form doesn't
  # reveal which emails have accounts.
  defp deliver_magic_link({:ok, person}) do
    People.deliver_login_instructions(
      person,
      &url(~p"/people/signin/#{&1}"),
      endpoint: RevixWeb.CanonicalRoutes.home_url()
    )
  end

  defp deliver_magic_link({:error, :not_found}), do: :ok

  defp rate_limited(conn, person_params, link_sent \\ nil) do
    form = Phoenix.Component.to_form(Map.take(person_params, ["email"]), as: "person")

    conn
    |> put_status(:too_many_requests)
    |> put_flash(
      :error,
      gettext("Too many sign-in attempts. Please wait a few minutes and try again.")
    )
    |> render(:new, form: form, link_sent: link_sent)
  end

  def confirm(conn, %{"token" => token}) do
    if person = People.get_person_by_magic_link_token(token) do
      form = Phoenix.Component.to_form(%{"token" => token}, as: "person")

      conn
      |> assign(:person, person)
      |> assign(:form, form)
      |> render(:confirm)
    else
      conn
      |> put_flash(:error, gettext("Magic link is invalid or it has expired."))
      |> redirect(to: ~p"/people/signin")
    end
  end

  def delete(conn, _params) do
    conn
    |> put_flash(:info, gettext("Logged out successfully."))
    |> PersonAuth.log_out_person()
  end
end
