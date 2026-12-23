defmodule RevixWeb.Browser.FlashTest do
  use RevixWeb.BrowserCase,
    async: true,
    parameterize: [%{browser_pool: :chromium}, %{browser_pool: :webkit}]

  import Revix.PeopleFixtures

  test "an error left open doesn't cover a later success", %{conn: conn} do
    person = person_fixture()

    conn
    |> sign_in(person)
    |> visit(~p"/following")
    |> assert_live_connected()
    |> fill_in("Follow someone (Actor URI)", with: person.uri)
    |> click_button("Follow")
    |> assert_has("#flash-error", text: "You cannot follow yourself.")
    |> fill_in("Follow someone (Actor URI)", with: person_fixture().uri)
    |> click_button("Follow")
    |> assert_has("#flash-info", text: "Follow request sent.")
    # Playwright won't click an element that another one covers.
    |> click("#flash-info")
    |> refute_has("#flash-info")
    |> assert_has("#flash-error")
    |> click("#flash-error")
    |> refute_has("#flash-error")
  end
end
