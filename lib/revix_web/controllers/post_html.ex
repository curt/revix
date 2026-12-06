defmodule RevixWeb.PostHTML do
  use RevixWeb, :html

  embed_templates "post_html/*"

  @doc """
  The place to link to OpenStreetMap under a post's map: its only place,
  when the map shows nothing else (no traces). Otherwise nil, which
  `osm_link/1` renders as nothing.
  """
  def map_osm_place([%{place: place}], []), do: place
  def map_osm_place(_entry_places, _traces), do: nil
end
