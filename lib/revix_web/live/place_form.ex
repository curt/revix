defmodule RevixWeb.Live.PlaceForm do
  @moduledoc """
  The new-place and edit-place forms' fields: their current values as
  string-keyed params, so an OpenStreetMap sync or a search can rebuild the
  form from them, and the submitted params limited to them.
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

  @doc "The submitted `params` for the shared fields and `extra_fields` only."
  def permitted(params, extra_fields \\ []) do
    Map.take(params, Enum.map(@fields ++ extra_fields, &to_string/1))
  end
end
