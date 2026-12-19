defmodule RevixWeb.Browser.SignupTest do
  use RevixWeb.BrowserCase,
    async: true,
    parameterize: [%{browser_pool: :chromium}, %{browser_pool: :webkit}]

  import Revix.PeopleFixtures

  # The widget runs its proof of work in a same-origin worker under the CSP;
  # if the worker or its styles were blocked, it would never verify.
  test "the proof of work verifies and signup sends a link", %{conn: conn} do
    email = unique_person_email()

    conn
    |> visit(~p"/people/register")
    |> assert_has("altcha-widget [data-state='verified']", timeout: 10_000)
    |> fill_in("Email", with: email)
    |> click_button("Create an account")
    |> assert_has("#sign-in-link-sent", text: "A link is on its way to #{email}.")
  end
end
