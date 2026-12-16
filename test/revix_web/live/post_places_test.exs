defmodule RevixWeb.Live.PostPlacesTest do
  use Revix.DataCase, async: true

  import Revix.PlacesFixtures

  alias Phoenix.LiveView.Socket
  alias RevixWeb.Live.PostPlaces

  defp socket(assigns), do: %Socket{assigns: Map.put(assigns, :__changed__, %{})}

  describe "search/2" do
    test "lists matching places and keeps the query" do
      place = place_fixture(%{name: "Blue Door Bakery"})
      socket = socket(%{}) |> PostPlaces.search("blue door")

      assert Enum.map(socket.assigns.place_results, & &1.uri) == [place.uri]
      assert socket.assigns.place_query == "blue door"
    end

    test "lists nothing for a blank query" do
      place_fixture(%{name: "Blue Door Bakery"})
      assert PostPlaces.search(socket(%{}), "  ").assigns.place_results == []
    end
  end

  describe "pick/2" do
    setup do
      %{place: %{uri: "https://x.test/places/a"}}
    end

    test "returns a searched place not yet chosen", %{place: place} do
      socket = socket(%{place_results: [place], selected_places: []})
      assert PostPlaces.pick(socket, place.uri) == {:ok, place}
    end

    test "refuses a place the search didn't list", %{place: place} do
      socket = socket(%{place_results: [], selected_places: []})
      assert PostPlaces.pick(socket, place.uri) == :error
    end

    test "refuses a place already chosen", %{place: place} do
      socket = socket(%{place_results: [place], selected_places: [place]})
      assert PostPlaces.pick(socket, place.uri) == :error
    end
  end

  test "clear_search/1 empties the results and query" do
    socket = socket(%{place_results: [:a], place_query: "q"}) |> PostPlaces.clear_search()
    assert {socket.assigns.place_results, socket.assigns.place_query} == {[], ""}
  end
end
