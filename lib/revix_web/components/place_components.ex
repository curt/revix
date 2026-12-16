defmodule RevixWeb.PlaceComponents do
  @moduledoc """
  Places as pages show them: search result names, h-card markup,
  addresses, and OpenStreetMap links.
  """

  use Phoenix.Component

  use RevixWeb, :localized_routes
  use Gettext, backend: RevixWeb.Gettext
  import RevixWeb.LocalizedPaths, only: [localized_url: 1]
  import RevixWeb.CoreComponents, only: [icon: 1]

  @doc """
  Renders a place search result's name, leading with its preferred
  (e.g. English) name when one differs from the local name.
  """
  attr :place, :map, required: true

  def place_result_name(%{place: %{preferred_name: preferred}} = assigns)
      when is_binary(preferred) do
    ~H"""
    <span class="font-medium">{@place.preferred_name}</span>
    <span class="text-base-content/60">({@place.name})</span>
    """
  end

  def place_result_name(assigns) do
    ~H"""
    <span class="font-medium">{@place.name}</span>
    """
  end

  @doc """
  A place as a nested `h-card` (for example the `p-location` of an entry):
  its name linked to its page, with its coordinates and address as hidden
  data.
  """
  attr :place, :map, required: true
  attr :class, :string, default: "p-location"

  def place_hcard(assigns) do
    assigns =
      assigns
      |> assign(:coordinates, place_coordinates(assigns.place))
      |> assign(:address, address_parts(assigns.place))

    ~H"""
    <span class={[@class, "h-card"]}>
      <a class="u-url p-name" href={localized_url(@place.url)}>{@place.name}</a>
      <%= if @coordinates do %>
        <data class="p-latitude" value={elem(@coordinates, 1)}></data>
        <data class="p-longitude" value={elem(@coordinates, 0)}></data>
      <% end %>
      <data :for={{class, value, _separator} <- @address} class={class} value={value}></data>
    </span>
    """
  end

  defp place_coordinates(%{coordinates: %Geo.Point{coordinates: coordinates}}), do: coordinates
  defp place_coordinates(_place), do: nil

  @doc """
  An "OSM" badge linking a place to its OpenStreetMap object. Renders nothing
  for a place with no OSM type and id.
  """
  attr :place, :map, required: true

  def osm_link(%{place: %{osm_type: type, osm_id: id}} = assigns)
      when not is_nil(type) and not is_nil(id) do
    ~H"""
    <a
      href={"https://www.openstreetmap.org/#{@place.osm_type}/#{@place.osm_id}"}
      target="_blank"
      rel="noopener"
      class="badge badge-ghost my-2"
    >
      <.icon name="hero-map" class="w-3 h-3 mr-1" /> OSM
    </a>
    """
  end

  def osm_link(assigns), do: ~H""

  @address_parts [
    street_address: "p-street-address",
    locality: "p-locality",
    region: "p-region",
    postal_code: "p-postal-code",
    country_name: "p-country-name"
  ]

  @doc """
  A place's postal address as an `h-adr`, its parts separated by commas.
  Renders nothing when the place has no address.
  """
  attr :place, :map, required: true
  attr :class, :string, default: nil

  def place_address(assigns) do
    assigns = assign(assigns, :parts, address_parts(assigns.place))

    ~H"""
    <p :if={@parts != []} class={["p-adr h-adr", @class]}>
      <span :for={{class, value, separator} <- @parts}><span class={class}>{value}</span>{separator}</span>
    </p>
    """
  end

  # Each part but the last is followed by ", ", outside its p-* element so
  # the separator is not part of the property's value.
  defp address_parts(place) do
    parts =
      for {field, class} <- @address_parts, value = Map.get(place, field), do: {class, value}

    last = length(parts) - 1

    parts
    |> Enum.with_index()
    |> Enum.map(fn {{class, value}, i} -> {class, value, if(i < last, do: ", ")} end)
  end
end
