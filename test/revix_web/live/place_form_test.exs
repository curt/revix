defmodule RevixWeb.Live.PlaceFormTest do
  use ExUnit.Case, async: true

  alias Revix.Places
  alias RevixWeb.Live.PlaceForm

  defp form(attrs),
    do: attrs |> Places.change_new_place() |> Phoenix.Component.to_form(as: :place)

  describe "params/2" do
    test "gives every place field as a string, blank when unset" do
      params =
        PlaceForm.params(form(%{"name" => "Cafe", "latitude" => 40.0, "locality" => "Boulder"}))

      assert params == %{
               "name" => "Cafe",
               "latitude" => "40.0",
               "longitude" => "",
               "osm_type" => "",
               "osm_id" => "",
               "country" => "",
               "city" => "",
               "secondary" => "",
               "street_address" => "",
               "locality" => "Boulder",
               "region" => "",
               "postal_code" => "",
               "country_name" => ""
             }
    end

    test "adds the extra fields asked for" do
      form =
        %Revix.Places.Place{}
        |> Places.change_place_update(%{"name" => "Cafe", "slug" => "my-cafe"})
        |> Phoenix.Component.to_form(as: :place)

      params = PlaceForm.params(form, [:slug])

      assert params["slug"] == "my-cafe"
      assert params["name"] == "Cafe"
    end
  end

  describe "permitted/2" do
    test "keeps the form's fields and the extra ones asked for" do
      params = %{
        "name" => "Cafe",
        "postal_code" => "80302",
        "slug" => "cafe",
        "uri" => "https://elsewhere.example/places/1",
        "_target" => ["place", "name"]
      }

      assert PlaceForm.permitted(params) == %{"name" => "Cafe", "postal_code" => "80302"}

      assert PlaceForm.permitted(params, [:slug]) ==
               %{"name" => "Cafe", "postal_code" => "80302", "slug" => "cafe"}
    end
  end
end
