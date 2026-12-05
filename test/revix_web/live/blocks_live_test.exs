defmodule RevixWeb.BlocksLiveTest do
  use RevixWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Revix.PeopleFixtures

  alias Revix.Blocks
  alias Revix.People
  alias Revix.Workers.PurgeBlockedWorker

  defp log_in_owner(conn) do
    person = person_fixture()
    {:ok, _} = People.set_person_role(person, :owner)
    log_in_person(conn, People.get_person!(person.id))
  end

  defp block!(kind, value) do
    {:ok, block} = Blocks.create_block(%{"kind" => kind, "value" => value})
    block
  end

  test "redirects a non-owner home", %{conn: conn} do
    conn = log_in_person(conn, person_fixture())

    assert {:error, {:redirect, %{to: "/", flash: flash}}} = live(conn, ~p"/settings/blocks")
    assert flash["error"] == "You do not have permission to access this page."
  end

  describe "as the owner" do
    setup %{conn: conn}, do: %{conn: log_in_owner(conn)}

    test "shows an empty state when nothing is blocked", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      assert has_element?(lv, "#block-form")
      assert has_element?(lv, "#blocks-empty")
      refute has_element?(lv, "#blocks li")
    end

    test "lists existing blocks", %{conn: conn} do
      user = block!("user", "https://remote.example/users/bob")
      domain = block!("domain", "blocked.test")

      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      assert has_element?(lv, "#block-#{user.id}", "https://remote.example/users/bob")
      assert has_element?(lv, "#block-#{user.id}", "User")
      assert has_element?(lv, "#block-#{domain.id}", "blocked.test")
      assert has_element?(lv, "#block-#{domain.id}", "Domain")
      refute has_element?(lv, "#blocks-empty")
    end

    test "adds a domain block", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      lv
      |> form("#block-form", block: %{kind: "domain", value: "https://Blocked.test/users/eve"})
      |> render_submit()

      assert [%{kind: :domain, value: "blocked.test"} = block] = Blocks.list_blocks()
      assert has_element?(lv, "#block-#{block.id}", "blocked.test")
      assert render(lv) =~ "Blocked blocked.test."
      refute_enqueued(worker: PurgeBlockedWorker)
    end

    test "adds a block and queues a purge when asked", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      lv
      |> form("#block-form",
        block: %{kind: "user", value: "https://remote.example/users/bob"},
        purge: "true"
      )
      |> render_submit()

      assert [block] = Blocks.list_blocks()
      assert_enqueued(worker: PurgeBlockedWorker, args: %{block_id: block.id})
    end

    test "shows errors for an invalid block and adds nothing", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      html =
        lv
        |> form("#block-form", block: %{kind: "domain", value: "co.uk"})
        |> render_submit()

      assert html =~ "is a public suffix"
      assert Blocks.list_blocks() == []
    end

    test "validates as the owner types", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      html =
        lv
        |> form("#block-form", block: %{kind: "user", value: "bob"})
        |> render_change()

      assert html =~ "must be an http or https URI"
    end

    test "starts on a user block, the narrower choice", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      assert has_element?(lv, "#block_kind option[value=user][selected]")
    end

    test "waits until the value field loses focus to validate it", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      assert has_element?(lv, "#block_value[phx-debounce=blur]")
    end

    test "warns that a person's URL as a domain block covers their whole server", %{
      conn: conn
    } do
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      lv
      |> form("#block-form", block: %{kind: "domain", value: "https://Social.example/users/eve"})
      |> render_change()

      assert has_element?(lv, "#block-domain-hint", "everyone on social.example")

      for value <- ["social.example", "https://social.example/", "co.uk"] do
        lv |> form("#block-form", block: %{kind: "domain", value: value}) |> render_change()
        refute has_element?(lv, "#block-domain-hint")
      end

      lv
      |> form("#block-form", block: %{kind: "user", value: "https://social.example/users/eve"})
      |> render_change()

      refute has_element?(lv, "#block-domain-hint")
    end

    test "keeps what the owner typed in the field rather than the normalized value", %{
      conn: conn
    } do
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")
      typed = "https://Social.example/users/eve"

      lv |> form("#block-form", block: %{kind: "domain", value: typed}) |> render_change()
      assert has_element?(lv, "#block_value[value='#{typed}']")

      lv |> form("#block-form", block: %{kind: "domain", value: "co.uk"}) |> render_submit()
      assert has_element?(lv, "#block_value[value='co.uk']")

      lv
      |> form("#block-form", block: %{kind: "domain", value: "Blocked.test"})
      |> render_submit()

      assert has_element?(lv, "#block_value[value='']")
    end

    test "notes when no known account has the URI given for a user block", %{conn: conn} do
      {:ok, _} =
        Revix.Federation.Actors.upsert_remote_person(%{
          uri: "https://remote.example/users/known",
          public_key: "fake-key",
          username: "known"
        })

      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      lv
      |> form("#block-form", block: %{kind: "user", value: "https://remote.example/@bob"})
      |> render_change()

      assert has_element?(lv, "#block-unknown-person")

      lv
      |> form("#block-form", block: %{kind: "user", value: "https://Remote.example/users/known"})
      |> render_change()

      refute has_element?(lv, "#block-unknown-person")

      for {kind, value} <- [{"user", "bob"}, {"domain", "remote.example"}] do
        lv |> form("#block-form", block: %{kind: kind, value: value}) |> render_change()
        refute has_element?(lv, "#block-unknown-person")
      end
    end

    test "clears the hints after a block is added", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")
      params = [block: %{kind: "user", value: "https://remote.example/@bob"}, purge: "true"]

      lv |> form("#block-form", params) |> render_change()
      lv |> form("#block-form", params) |> render_submit()

      refute has_element?(lv, "#block-unknown-person")
      refute has_element?(lv, "#block-purge-warning")
      assert has_element?(lv, "#block-form button[type=submit]", "Add block")
      refute has_element?(lv, "#block-form button[type=submit]", "delete")
    end

    test "says plainly when deleting stored content is chosen", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      refute has_element?(lv, "#block-purge-warning")
      refute has_element?(lv, "#block-form button[type=submit]", "delete")

      lv
      |> form("#block-form", block: %{kind: "domain", value: "blocked.test"}, purge: "true")
      |> render_change()

      assert has_element?(lv, "#block-purge-warning", "can't be restored")
      assert has_element?(lv, "#block-form button[type=submit]", "Add block and delete content")
    end

    test "returns focus to the list after a removal", %{conn: conn} do
      block = block!("domain", "blocked.test")
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      lv |> element("#remove-block-#{block.id}") |> render_click()

      assert has_element?(lv, "#remove-block-modal[data-confirm-dialog-return='#blocks']")
      assert has_element?(lv, "#blocks[tabindex='-1']")
    end

    test "removes a block after confirming", %{conn: conn} do
      block = block!("domain", "blocked.test")
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      lv |> element("#remove-block-#{block.id}") |> render_click()
      assert has_element?(lv, "#remove-block-modal", "blocked.test")

      render_click(lv, "confirm_remove", %{})

      refute has_element?(lv, "#remove-block-modal")
      refute has_element?(lv, "#block-#{block.id}")
      assert Blocks.list_blocks() == []
    end

    test "cancelling keeps the block", %{conn: conn} do
      block = block!("domain", "blocked.test")
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      lv |> element("#remove-block-#{block.id}") |> render_click()
      render_click(lv, "cancel_remove", %{})

      refute has_element?(lv, "#remove-block-modal")
      assert has_element?(lv, "#block-#{block.id}")
    end

    test "ignores a remove request for a block that no longer exists", %{conn: conn} do
      block = block!("domain", "blocked.test")
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      lv |> element("#remove-block-#{block.id}") |> render_click()
      {:ok, _} = Blocks.delete_block(block)
      render_click(lv, "confirm_remove", %{})

      refute has_element?(lv, "#block-#{block.id}")
    end

    test "confirming with nothing pending changes nothing", %{conn: conn} do
      block = block!("domain", "blocked.test")
      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      render_click(lv, "confirm_remove", %{})

      assert has_element?(lv, "#block-#{block.id}")
    end

    test "shows when a block was purged", %{conn: conn} do
      block = block!("domain", "blocked.test")
      {:ok, _} = Blocks.mark_purged(block)

      {:ok, lv, _html} = live(conn, ~p"/settings/blocks")

      assert has_element?(lv, "#block-#{block.id} [data-purged]")
    end
  end
end
