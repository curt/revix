// Clusters a map's pins so nearby ones don't pile up when zoomed out. The
// focus pin (the place on its own page, say) stays out of the cluster so it
// always shows.

export const CLUSTER_OPTIONS = { showCoverageOnHover: false, spiderfyOnMaxZoom: true }

/** Adds a marker cluster group and a plain group for focus pins to `map`. */
export function createPinLayers(L, map) {
  return {
    cluster: L.markerClusterGroup(CLUSTER_OPTIONS).addTo(map),
    focus: L.featureGroup().addTo(map),
  }
}

/**
 * Draws GeoJSON point features as pins with popups from `popup(feature)`:
 * focus features in `focus` with `focusIcon` on top, the rest in `cluster`.
 */
export function addGeoFeatures(L, data, { cluster, focus }, { focusIcon, popup }) {
  const layers = L.geoJSON(data, {
    pointToLayer: (feature, latlng) => pin(L, feature, latlng, focusIcon),
    onEachFeature: (feature, layer) => layer.bindPopup(popup(feature)),
  }).getLayers()

  layers.filter(isFocus).forEach((layer) => focus.addLayer(layer))
  cluster.addLayers(layers.filter((layer) => !isFocus(layer)))
}

function pin(L, feature, latlng, focusIcon) {
  return feature.properties.focus ? L.marker(latlng, { icon: focusIcon, zIndexOffset: 1000 }) : L.marker(latlng)
}

function isFocus(layer) {
  return Boolean(layer.feature.properties.focus)
}

/** Waypoints cluster on a map of several traces; a lone trace's stay on its line. */
export function clustersWaypoints(traces) {
  return traces.length > 1
}
