import { describe, it, expect, vi } from "vitest"
import { CLUSTER_OPTIONS, createPinLayers, addGeoFeatures, clustersWaypoints } from "./map_cluster.js"

// A stand-in for Leaflet and leaflet.markercluster that records what it was given.
function fakeLeaflet() {
  const group = (kind, options) => ({
    kind,
    options,
    layers: [],
    addLayer: vi.fn(function (layer) { this.layers.push(layer); return this }),
    addLayers: vi.fn(function (layers) { this.layers.push(...layers); return this }),
    addTo: vi.fn(function () { return this }),
  })

  return {
    markerClusterGroup: vi.fn((options) => group("cluster", options)),
    featureGroup: vi.fn(() => group("featureGroup")),
    marker: vi.fn((latlng, options) => ({ latlng, options, popup: null, bindPopup(p) { this.popup = p; return this } })),
    latLng: (lat, lng) => [lat, lng],
    // Like L.geoJSON for points: a layer per feature, from pointToLayer, then onEachFeature.
    geoJSON: vi.fn((data, { pointToLayer, onEachFeature }) => {
      const layers = data.features.map((feature) => {
        const [lng, lat] = feature.geometry.coordinates
        const layer = pointToLayer(feature, [lat, lng])
        layer.feature = feature
        onEachFeature(feature, layer)
        return layer
      })
      return { getLayers: () => layers }
    }),
  }
}

const point = (lng, lat, properties = {}) => ({
  type: "Feature",
  geometry: { type: "Point", coordinates: [lng, lat] },
  properties,
})

describe("createPinLayers", () => {
  it("adds a cluster group and a separate focus group to the map", () => {
    const L = fakeLeaflet()
    const map = {}

    const { cluster, focus } = createPinLayers(L, map)

    expect(L.markerClusterGroup).toHaveBeenCalledWith(CLUSTER_OPTIONS)
    expect(cluster.kind).toBe("cluster")
    expect(cluster.addTo).toHaveBeenCalledWith(map)
    expect(focus.kind).toBe("featureGroup")
    expect(focus.addTo).toHaveBeenCalledWith(map)
  })

  it("clusters without coverage outlines and spiderfies at the last zoom", () => {
    expect(CLUSTER_OPTIONS).toEqual({ showCoverageOnHover: false, spiderfyOnMaxZoom: true })
  })
})

describe("addGeoFeatures", () => {
  function setup() {
    const L = fakeLeaflet()
    const pins = { cluster: L.markerClusterGroup(CLUSTER_OPTIONS), focus: L.featureGroup() }
    const focusIcon = { icon: "red" }
    const popup = vi.fn((feature) => `popup for ${feature.properties.name}`)
    const data = {
      type: "FeatureCollection",
      features: [
        point(-105, 40, { name: "Cafe" }),
        point(3.88, 45.04, { name: "Le Puy", focus: true }),
        point(-105.1, 40.1, { name: "Park", focus: false }),
      ],
    }
    addGeoFeatures(L, data, pins, { focusIcon, popup })
    return { L, pins, focusIcon, popup }
  }

  it("clusters every pin but the focus one, in one bulk add", () => {
    const { pins } = setup()

    expect(pins.cluster.addLayers).toHaveBeenCalledTimes(1)
    expect(pins.cluster.layers.map((layer) => layer.feature.properties.name)).toEqual(["Cafe", "Park"])
    expect(pins.cluster.layers.map((layer) => layer.latlng)).toEqual([[40, -105], [40.1, -105.1]])
    expect(pins.cluster.layers.map((layer) => layer.options)).toEqual([undefined, undefined])
  })

  it("keeps the focus pin out of the cluster, with the focus icon on top", () => {
    const { pins, focusIcon } = setup()

    expect(pins.focus.layers.map((layer) => layer.feature.properties.name)).toEqual(["Le Puy"])
    expect(pins.focus.layers[0].latlng).toEqual([45.04, 3.88])
    expect(pins.focus.layers[0].options).toEqual({ icon: focusIcon, zIndexOffset: 1000 })
  })

  it("gives every pin its popup", () => {
    const { pins, popup } = setup()

    expect(popup).toHaveBeenCalledTimes(3)
    expect(pins.cluster.layers.map((layer) => layer.popup)).toEqual(["popup for Cafe", "popup for Park"])
    expect(pins.focus.layers[0].popup).toBe("popup for Le Puy")
  })

  it("adds nothing for an empty collection", () => {
    const L = fakeLeaflet()
    const pins = { cluster: L.markerClusterGroup(CLUSTER_OPTIONS), focus: L.featureGroup() }

    addGeoFeatures(L, { type: "FeatureCollection", features: [] }, pins, { focusIcon: {}, popup: vi.fn() })

    expect(pins.cluster.layers).toEqual([])
    expect(pins.focus.layers).toEqual([])
  })
})

describe("clustersWaypoints", () => {
  it("leaves a lone trace's waypoints on its line", () => {
    expect(clustersWaypoints([])).toBe(false)
    expect(clustersWaypoints([{ url: "/a.gpx" }])).toBe(false)
  })

  it("clusters waypoints on a map of several traces", () => {
    expect(clustersWaypoints([{ url: "/a.gpx" }, { url: "/b.gpx" }])).toBe(true)
  })
})
