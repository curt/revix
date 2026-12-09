defmodule RevixWeb.Live.PlaceForm do
  @moduledoc """
  The current values of the new-place and edit-place forms as string-keyed
  params, so an OpenStreetMap sync or a search can rebuild the form from them.
  """
  alias Phoenix.HTML.Form
  alias Revix.Places.Place

  @fields ~w(name latitude longitude osm_type osm_id country city secondary)a ++
            Place.address_fields()

  @doc """
  Every place field the forms share, plus `extra_fields`, each as a string
  (blank when unset).
  """
  def params(form, extra_fields \\ []) do
    Map.new(@fields ++ extra_fields, fn field ->
      {to_string(field), Form.input_value(form, field) |> to_string()}
    end)
  end
end
