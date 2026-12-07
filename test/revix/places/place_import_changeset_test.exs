defmodule Revix.Places.PlaceImportChangesetTest do
  use ExUnit.Case, async: true

  alias Revix.Places.Place

  defp errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, _opts} -> msg end)
  end

  @attrs %{
    "name" => "Blue Bird Café",
    "latitude" => 39.75,
    "longitude" => -104.99,
    "altitude" => 1609.0,
    "content" => "Good *coffee*"
  }

  test "builds coordinates, a slug, and rendered content" do
    changeset = Place.import_changeset(%Place{}, @attrs)

    assert changeset.valid?
    assert Ecto.Changeset.get_change(changeset, :name) == "Blue Bird Café"

    assert Ecto.Changeset.get_change(changeset, :coordinates) ==
             %Geo.Point{coordinates: {-104.99, 39.75}, srid: 4326}

    assert Ecto.Changeset.get_change(changeset, :altitude) == 1609.0
    assert Ecto.Changeset.get_change(changeset, :slug) == "blue-bird-cafe"
    assert Ecto.Changeset.get_change(changeset, :content) == "Good *coffee*"
    assert Ecto.Changeset.get_change(changeset, :content_html) =~ "<em>coffee</em>"
  end

  test "doesn't need content or altitude" do
    changeset = Place.import_changeset(%Place{}, Map.drop(@attrs, ["content", "altitude"]))

    assert changeset.valid?
    refute Map.has_key?(changeset.changes, :content_html)
  end

  test "clears the rendered content along with the content" do
    place = %Place{content: "Old", content_html: "<p>Old</p>"}

    changeset = Place.import_changeset(place, Map.put(@attrs, "content", nil))

    assert Ecto.Changeset.get_change(changeset, :content_html, :unchanged) == nil
  end

  test "requires a name and coordinates in range" do
    assert %{name: ["can't be blank"], latitude: ["can't be blank"]} =
             errors(Place.import_changeset(%Place{}, %{"longitude" => 1.0}))

    assert %{latitude: [_], longitude: [_]} =
             errors(
               Place.import_changeset(%Place{}, %{@attrs | "latitude" => 91, "longitude" => -181})
             )
  end

  test "ignores fields the caller may not set" do
    attrs = Map.merge(@attrs, %{"osm_type" => "node", "osm_id" => 5, "uri" => "x", "slug" => "y"})

    changes = Place.import_changeset(%Place{}, attrs).changes

    refute Map.has_key?(changes, :osm_type)
    refute Map.has_key?(changes, :osm_id)
    refute Map.has_key?(changes, :uri)
    assert changes.slug == "blue-bird-cafe"
  end
end
