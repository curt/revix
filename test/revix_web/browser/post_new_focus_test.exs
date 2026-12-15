defmodule RevixWeb.Browser.PostNewFocusTest do
  use RevixWeb.BrowserCase,
    async: true,
    parameterize: [%{browser_pool: :chromium}, %{browser_pool: :webkit}]

  import Revix.PeopleFixtures

  alias Revix.Entries.Entry
  alias Revix.{People, Repo}

  setup do
    person = person_fixture()
    {:ok, person} = People.set_person_role(person, :owner)
    %{person: person}
  end

  test "keeps typed input through a tab switch and socket drop", %{conn: conn, person: person} do
    conn
    |> sign_in(person)
    |> visit(~p"/posts/new")
    |> assert_live_connected()
    |> fill_in("Title (optional)", with: "Away and back")
    |> fill_in("Content", with: "Written before the tab lost focus.")
    |> switch_tab_and_back()
    |> hide_and_show()
    |> drop_and_restore_socket()
    |> assert_has("input", label: "Title (optional)", value: "Away and back")
    |> assert_has("textarea", label: "Content", value: "Written before the tab lost focus.")
    |> click_button("Save as Draft")
    |> assert_has("#flash-info", text: "Draft saved.")
    |> assert_live_connected()

    assert [post] = Repo.all(Entry)
    assert post.name == "Away and back"
    assert post.content == "Written before the tab lost focus."
  end
end
