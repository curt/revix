defmodule RevixWeb.PersonRegistrationController do
  @moduledoc """
  Signs people up by email. Before any mail goes out, a submission must pass
  a honeypot field, the shared magic-link rate limit, an ALTCHA proof of work
  (`RevixWeb.Altcha`) and a check that the email's domain takes mail
  (`Revix.EmailDomain`).
  """

  use RevixWeb, :controller

  require Logger

  alias Revix.EmailDomain
  alias Revix.People
  alias Revix.People.Person
  alias RevixWeb.Altcha
  alias RevixWeb.SignInThrottle

  plug :put_page_title, gettext_noop("Register")

  def new(conn, _params) do
    render_form(conn, People.change_person_email(%Person{}))
  end

  # Only bots fill the hidden field. They get the usual response, so they
  # can't tell they were caught, but no account and no email.
  def create(conn, %{"person" => %{"website" => trap} = params}) when trap != "" do
    Logger.info("Sign-up honeypot filled; ignored")
    link_sent({:ok, :honeypot}, conn, to_string(params["email"]))
  end

  # A registered email gets the same response as a new one, and its owner gets
  # a sign-in link, so the form doesn't reveal which emails have accounts.
  # Both cases send email, so they share the magic-link rate limit.
  def create(conn, %{"person" => params} = all_params) do
    person_params = Map.take(params, ["email"])
    email = to_string(person_params["email"])

    with :ok <- SignInThrottle.check(conn, :magic_link, email),
         :ok <- human(all_params["altcha"]),
         :ok <- deliverable(email) do
      person_params
      |> People.sign_up(&person_uri/1, &person_url/2)
      |> respond(conn, email)
    else
      {:error, reason} -> refuse(reason, conn, email)
    end
  end

  defp human(payload), do: payload |> Altcha.verify() |> human_result()

  defp human_result(:ok), do: :ok
  defp human_result({:error, _reason}), do: {:error, :not_human}

  defp deliverable(email), do: email |> EmailDomain.deliverable?() |> deliverable_result()

  defp deliverable_result(true), do: :ok
  defp deliverable_result(false), do: {:error, :undeliverable}

  defp refuse(:rate_limited, conn, email) do
    conn
    |> put_status(:too_many_requests)
    |> put_flash(:error, gettext("Too many attempts. Please wait a few minutes and try again."))
    |> render_form(typed(email))
  end

  defp refuse(:not_human, conn, email) do
    conn
    |> put_status(:unprocessable_entity)
    |> put_flash(:error, gettext("Couldn't verify you're not a bot. Please try again."))
    |> render_form(typed(email))
  end

  defp refuse(:undeliverable, conn, email) do
    changeset =
      %Person{}
      |> Ecto.Changeset.cast(%{"email" => email}, [:email])
      |> Ecto.Changeset.add_error(
        :email,
        gettext("This domain can't receive email. Check the address.")
      )

    render_form(conn, %{changeset | action: :insert})
  end

  # A bare changeset keeps the typed email in the form without validating it,
  # which would generate account keys and could show "already been taken".
  defp typed(email), do: Ecto.Changeset.change(%Person{}, email: email)

  defp respond({:error, %Ecto.Changeset{} = changeset}, conn, _email) do
    render_form(conn, changeset)
  end

  defp respond({_new_or_existing, person}, conn, email) do
    person
    |> People.deliver_login_instructions(
      &url(~p"/people/signin/#{&1}"),
      endpoint: RevixWeb.CanonicalRoutes.home_url()
    )
    |> link_sent(conn, email)
  end

  defp link_sent({:ok, _}, conn, email) do
    conn
    |> put_flash(:sign_up_link_sent, email)
    |> redirect(to: ~p"/people/signin")
  end

  defp link_sent({:error, reason}, conn, _email) do
    Logger.error("Sign-up email failed: #{inspect(reason)}")

    conn
    |> put_flash(:error, gettext("We couldn't send the email. Please try again."))
    |> redirect(to: ~p"/people/signin")
  end

  # Every render issues a fresh challenge: each one can be solved only once.
  defp render_form(conn, changeset) do
    render(conn, :new,
      changeset: changeset,
      altcha_challenge: Jason.encode!(Altcha.challenge()),
      altcha_worker_url: url(~p"/assets/js/altcha_worker.js")
    )
  end
end
