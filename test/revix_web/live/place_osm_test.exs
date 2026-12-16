defmodule RevixWeb.Live.PlaceOsmTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Phoenix.LiveView.Socket
  alias RevixWeb.Live.PlaceOsm

  @form %{place: nil, params: nil, put: nil}

  defp socket(assigns), do: %Socket{assigns: Map.put(assigns, :__changed__, %{})}

  test "a crashed search stops loading and logs why" do
    log =
      capture_log(fn ->
        socket =
          PlaceOsm.handle_async(:osm_search, {:exit, :boom}, socket(%{osm_loading: true}), @form)

        refute socket.assigns.osm_loading
      end)

    assert log =~ "task exited: :boom"
  end

  test "a crashed sync stops loading and says so" do
    capture_log(fn ->
      socket =
        PlaceOsm.handle_async(:osm_sync, {:exit, :boom}, socket(%{osm_sync_loading: true}), @form)

      refute socket.assigns.osm_sync_loading
      assert socket.assigns.osm_sync_error =~ "failed unexpectedly"
    end)
  end

  test "ignores a cancelled search or sync" do
    socket = socket(%{osm_sync_error: nil})

    assert PlaceOsm.handle_async(:osm_sync, {:exit, {:shutdown, :cancel}}, socket, @form) ==
             socket
  end

  test "an unreachable search shows no results and an error" do
    socket =
      PlaceOsm.handle_async(
        :osm_search,
        {:ok, {:error, :osm_unavailable}},
        socket(%{osm_results: [:old]}),
        @form
      )

    assert socket.assigns.osm_results == []
    assert socket.assigns.osm_search_error
  end

  test "ignores a search without coordinates" do
    socket = socket(%{})
    assert PlaceOsm.search(socket, nil, 1.0) == socket
  end

  describe "select_result/3" do
    @result %{osm_type: :node, osm_id: 42}
    defp picking do
      %{
        place: %Revix.Places.Place{},
        params: fn _form -> %{"name" => "Cafe", "osm_type" => "", "osm_id" => ""} end,
        put: &Phoenix.Component.assign(&1, :form, &2)
      }
    end

    test "links the chosen result and closes the list" do
      socket =
        %{osm_results: [@result], osm_list_open: true, form: nil}
        |> socket()
        |> PlaceOsm.select_result("0", picking())

      assert socket.assigns.osm_form_id == "42"
      refute socket.assigns.osm_list_open
    end

    test "ignores a negative index" do
      socket = socket(%{osm_results: [@result], osm_list_open: true, form: nil})
      assert PlaceOsm.select_result(socket, "-1", picking()) == socket
    end
  end

  test "sync ignores a malformed id" do
    socket = socket(%{osm_form_type: "node", osm_form_id: "12x"})
    assert PlaceOsm.sync(socket) == socket
  end
end
