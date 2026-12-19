defmodule RevixWeb.PersonRegistrationMailFailureTest do
  # Swaps the global mailer adapter.
  use RevixWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Revix.PeopleFixtures

  defmodule FailingAdapter do
    use Swoosh.Adapter

    @impl true
    def deliver(_email, _config), do: {:error, :unreachable}
  end

  setup do
    config = Application.get_env(:revix, Revix.Mailer)
    Application.put_env(:revix, Revix.Mailer, adapter: FailingAdapter)
    on_exit(fn -> Application.put_env(:revix, Revix.Mailer, config) end)
  end

  test "says the email failed instead of crashing", %{conn: conn} do
    email = unique_person_email()

    log =
      capture_log(fn ->
        conn =
          post(conn, ~p"/people/register", %{
            "person" => valid_person_attributes(email: email),
            "altcha" => RevixWeb.AltchaHelpers.solved_payload()
          })

        assert redirected_to(conn) == ~p"/people/signin"

        assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
                 "We couldn't send the email. Please try again."

        refute Phoenix.Flash.get(conn.assigns.flash, :sign_up_link_sent)
      end)

    assert log =~ "unreachable"
  end
end
