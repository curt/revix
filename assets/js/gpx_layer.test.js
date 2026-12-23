import { describe, it, expect, vi, afterEach } from "vitest"
import {
  parseGpx,
  parseMapTraces,
  buildWaypointPopup,
  addGpxLayers,
  loadGpxLayers,
  combinedBounds,
} from "./gpx_layer.js"

const GPX = `<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="Revix" xmlns="http://www.topografix.com/GPX/1/1" xmlns:revix="urn:revix:gpx:1">
<metadata><name>Walk</name></metadata>
<wpt lat="40.0" lon="-105.0"><ele>1650.5</ele><time>2026-05-08T14:00:00Z</time><name>Start</name><type>start</type><extensions><revix:id>w1</revix:id></extensions></wpt>
<wpt lat="40.1" lon="-105.1"><type>stop</type><extensions><revix:id>w2</revix:id></extensions></wpt>
<wpt lat="40.2" lon="-105.2"><name>Bench</name><extensions><revix:id>w3</revix:id></extensions></wpt>
<trk>
<trkseg>
<trkpt lat="40.0" lon="-105.0"><ele>1650.5</ele><time>2026-05-08T14:00:00Z</time></trkpt>
<trkpt lat="40.05" lon="-105.05"><time>2026-05-08T14:01:00Z</time></trkpt>
</trkseg>
<trkseg></trkseg>
<trkseg>
<trkpt lat="40.2" lon="-105.2"><time>2026-05-08T14:05:00Z</time></trkpt>
<trkpt lat="north" lon="-105.3"><time>2026-05-08T14:06:00Z</time></trkpt>
</trkseg>
</trk>
</gpx>`

// A stand-in for Leaflet that records what the map was given.
function fakeLeaflet() {
  const bounds = (points = []) => ({
    points,
    isValid: () => points.length > 0,
    extend(other) {
      points.push(...(other.points ?? []))
      return this
    },
  })
  const layer = (kind, args) => ({ kind, args, popup: null, bindPopup(p) { this.popup = p; return this } })

  return {
    polyline: vi.fn((latlngs, options) => layer("polyline", { latlngs, options })),
    circleMarker: vi.fn((latlng, options) => layer("circleMarker", { latlng, options })),
    featureGroup: vi.fn((layers) => ({
      layers,
      addTo: vi.fn(function () { return this }),
      getBounds: () => bounds(layers.flatMap((l) => l.args.latlngs ?? [l.args.latlng])),
    })),
    latLngBounds: vi.fn(() => bounds()),
  }
}

afterEach(() => {
  vi.restoreAllMocks()
})

describe("parseGpx", () => {
  it("reads each non-empty segment's points with their elevation and time", () => {
    expect(parseGpx(GPX).segments).toEqual([
      [
        { lat: 40.0, lon: -105.0, ele: 1650.5, time: Date.UTC(2026, 4, 8, 14, 0, 0) },
        { lat: 40.05, lon: -105.05, ele: null, time: Date.UTC(2026, 4, 8, 14, 1, 0) },
      ],
      [{ lat: 40.2, lon: -105.2, ele: null, time: Date.UTC(2026, 4, 8, 14, 5, 0) }],
    ])
  })

  it("leaves out a time or elevation it cannot read", () => {
    const gpx = `<gpx><trk><trkseg><trkpt lat="40" lon="-105"><ele>high</ele><time>soon</time></trkpt></trkseg></trk></gpx>`
    expect(parseGpx(gpx).segments).toEqual([[{ lat: 40, lon: -105, ele: null, time: null }]])
  })

  it("does not read a blank position or elevation as zero", () => {
    const gpx = `<gpx><trk><trkseg>
      <trkpt lat=" " lon="-105"></trkpt>
      <trkpt lat="40" lon=""></trkpt>
      <trkpt lat="40" lon="-105"><ele></ele></trkpt>
    </trkseg></trk></gpx>`
    expect(parseGpx(gpx).segments).toEqual([[{ lat: 40, lon: -105, ele: null, time: null }]])
  })

  it("reads waypoints with their name, kind, elevation, and time", () => {
    expect(parseGpx(GPX).waypoints).toEqual([
      { id: "w1", lat: 40.0, lon: -105.0, ele: 1650.5, time: Date.UTC(2026, 4, 8, 14, 0, 0), name: "Start", kind: "start", endTime: null },
      { id: "w2", lat: 40.1, lon: -105.1, ele: null, time: null, name: null, kind: "stop", endTime: null },
      { id: "w3", lat: 40.2, lon: -105.2, ele: null, time: null, name: "Bench", kind: "marked", endTime: null },
    ])
  })

  it("reads a recording gap's end time from the Revix extension", () => {
    const gpx = `<gpx xmlns:revix="urn:revix:gpx:1"><wpt lat="40" lon="-105"><time>2026-05-08T14:23:20Z</time><type>gap</type><extensions><revix:id>g1</revix:id><revix:end>2026-05-08T15:20:56Z</revix:end></extensions></wpt></gpx>`
    expect(parseGpx(gpx).waypoints[0]).toMatchObject({
      id: "g1",
      kind: "gap",
      time: Date.UTC(2026, 4, 8, 14, 23, 20),
      endTime: Date.UTC(2026, 4, 8, 15, 20, 56),
    })
  })

  it("reads no id from a waypoint without the Revix extension", () => {
    const gpx = `<gpx><wpt lat="40" lon="-105"><extensions><id>other</id></extensions></wpt></gpx>`
    expect(parseGpx(gpx).waypoints[0].id).toBeNull()
  })

  it("reads an empty Revix id as no id", () => {
    const gpx = `<gpx xmlns:revix="urn:revix:gpx:1"><wpt lat="40" lon="-105"><extensions><revix:id> </revix:id></extensions></wpt></gpx>`
    expect(parseGpx(gpx).waypoints[0].id).toBeNull()
  })

  it("returns nothing for a document that is not XML", () => {
    expect(parseGpx("not <xml")).toEqual({ segments: [], waypoints: [] })
  })

  it("returns nothing for a document cut off part way", () => {
    const cut = `<gpx><wpt lat="40" lon="-105"/><trk><trkseg><trkpt lat="40" lon="-105"/></trkseg></trk>`
    expect(parseGpx(cut)).toEqual({ segments: [], waypoints: [] })
  })

  it("treats an empty name as no name", () => {
    const gpx = `<gpx><wpt lat="40" lon="-105"><name> </name></wpt></gpx>`
    expect(parseGpx(gpx).waypoints[0].name).toBeNull()
  })

  it("skips waypoints without a position", () => {
    const gpx = `<gpx><wpt lat="" lon="-105"><name>Nowhere</name></wpt><wpt lat="40" lon=""><name>Nor here</name></wpt></gpx>`
    expect(parseGpx(gpx).waypoints).toEqual([])
  })
})

describe("parseMapTraces", () => {
  it("reads a JSON list of traces", () => {
    const value = JSON.stringify([
      {
        url: "/uploads/traces/a/trace.gpx",
        timezone: "Europe/Paris",
        waypoints: [{ id: "w1", place: null }, { id: "w2", place: "/places/abc" }],
      },
    ])
    expect(parseMapTraces(value)).toEqual([
      {
        url: "/uploads/traces/a/trace.gpx",
        timezone: "Europe/Paris",
        waypoints: [{ id: "w1", place: null }, { id: "w2", place: "/places/abc" }],
      },
    ])
  })

  it("fills in what a trace leaves out and drops entries without a URL", () => {
    const value = JSON.stringify([
      { url: "/a.gpx" },
      { timezone: "UTC" },
      "/b.gpx",
      null,
      { url: "/c.gpx", waypoints: "x" },
      { url: "/d.gpx", waypoints: [null, "w1", { id: "w2" }] },
    ])
    expect(parseMapTraces(value)).toEqual([
      { url: "/a.gpx", timezone: null, waypoints: [] },
      { url: "/c.gpx", timezone: null, waypoints: [] },
      { url: "/d.gpx", timezone: null, waypoints: [{ id: null, place: null }, { id: null, place: null }, { id: "w2", place: null }] },
    ])
  })

  it("is empty when there are none or the value is not a list", () => {
    expect(parseMapTraces(undefined)).toEqual([])
    expect(parseMapTraces("not json")).toEqual([])
    expect(parseMapTraces('{"url": "x"}')).toEqual([])
  })
})

describe("buildWaypointPopup", () => {
  const details = (el) =>
    Object.fromEntries(
      Array.from(el.querySelectorAll("dt")).map((dt) => [dt.textContent, dt.nextElementSibling.textContent]),
    )

  const stop = {
    name: "Lunch",
    kind: "stop",
    lat: 44.990308596,
    lon: 3.742191353,
    ele: 1012.4,
    time: Date.UTC(2022, 4, 5, 10, 57, 44),
  }

  it("shows the name and kind", () => {
    const el = buildWaypointPopup({ name: "Bench", kind: "marked", lat: 40, lon: -105 })
    expect(el.querySelector("strong").textContent).toBe("Bench")
    expect(el.textContent).toContain("Waypoint")
  })

  it("names an unnamed waypoint after its kind", () => {
    const named = (kind) => buildWaypointPopup({ name: null, kind, lat: 40, lon: -105 }).querySelector("strong").textContent
    expect(named("stop")).toBe("Stop")
    expect(named("start")).toBe("Start")
    expect(named("end")).toBe("End")
    expect(named("gap")).toBe("Recording gap")
  })

  it("shows when a recording gap ended, after when it began", () => {
    const gap = { ...stop, name: null, kind: "gap", endTime: Date.UTC(2022, 4, 5, 11, 55, 20) }
    const shown = details(buildWaypointPopup(gap, { timezone: "Europe/Paris" }))
    expect(Object.keys(shown)).toEqual(["Time", "Until", "Elevation", "Position"])
    expect(shown.Until).toBe("2022-05-05 13:55:20 GMT+2")
  })

  it("shows the time in the trace's zone, the elevation, and the position", () => {
    expect(details(buildWaypointPopup(stop, { timezone: "Europe/Paris" }))).toEqual({
      Time: "2022-05-05 12:57:44 GMT+2",
      Elevation: "1012 m",
      Position: "44.990309, 3.742191",
    })
  })

  it("shows the time in UTC without a zone", () => {
    expect(details(buildWaypointPopup(stop)).Time).toBe("2022-05-05 10:57:44 UTC")
  })

  it("leaves out a time or elevation the file doesn't have", () => {
    expect(details(buildWaypointPopup({ ...stop, time: null, ele: null }))).toEqual({
      Position: "44.990309, 3.742191",
    })
  })

  it("links to the linked place's details", () => {
    const link = buildWaypointPopup(stop, { placeUrl: "http://localhost:4000/places/abc" }).querySelector("a")
    expect(link.textContent).toBe("Details")
    expect(link.getAttribute("href")).toBe("http://localhost:4000/places/abc")
  })

  it("has no link without a place, or with a URL that isn't http or a path", () => {
    expect(buildWaypointPopup(stop).querySelector("a")).toBeNull()
    expect(buildWaypointPopup(stop, { placeUrl: "javascript:alert(1)" }).querySelector("a")).toBeNull()
    expect(buildWaypointPopup(stop, { placeUrl: "//evil.example/x" }).querySelector("a")).toBeNull()
    expect(buildWaypointPopup(stop, { placeUrl: ["https://example.com/x"] }).querySelector("a")).toBeNull()
  })

  it("renders a hostile name as text, not markup", () => {
    const el = buildWaypointPopup({ name: '<img src=x onerror="alert(1)">', kind: "marked", lat: 40, lon: -105 })
    expect(el.querySelector("img")).toBeNull()
    expect(el.querySelector("strong").textContent).toBe('<img src=x onerror="alert(1)">')
  })

  it("shows an unknown kind as a plain waypoint", () => {
    const el = buildWaypointPopup({ name: null, kind: "pause", lat: 40, lon: -105 })
    expect(el.querySelector("strong").textContent).toBe("Waypoint")
  })
})

describe("addGpxLayers", () => {
  it("draws each segment as a line and each waypoint as a marker with a popup", () => {
    const L = fakeLeaflet()
    const map = {}

    const group = addGpxLayers(L, map, parseGpx(GPX), {
      url: "/a.gpx",
      timezone: "America/Denver",
      // Listed out of the file's order: places are matched by waypoint id.
      waypoints: [
        { id: "w2", place: "/places/abc" },
        { id: "w1", place: null },
        { id: "w3", place: null },
      ],
    })

    expect(L.polyline).toHaveBeenCalledTimes(2)
    expect(L.polyline.mock.calls[0][0]).toEqual([[40.0, -105.0], [40.05, -105.05]])
    expect(L.polyline.mock.calls[0][1]).toMatchObject({ weight: 4 })
    expect(L.circleMarker).toHaveBeenCalledTimes(3)
    expect(L.circleMarker.mock.calls[1][0]).toEqual([40.1, -105.1])
    expect(group.layers[2].popup.querySelector("strong").textContent).toBe("Start")
    expect(group.layers[2].popup.textContent).toContain("2026-05-08 08:00:00 MDT")
    expect(group.layers[2].popup.querySelector("a")).toBeNull()
    expect(group.layers[3].popup.querySelector("a").getAttribute("href")).toBe("/places/abc")
    expect(group.layers[4].popup.querySelector("a")).toBeNull()
    expect(group.addTo).toHaveBeenCalledWith(map)
  })

  it("matches places by position for a file written without waypoint ids", () => {
    const L = fakeLeaflet()
    const gpx = `<gpx><wpt lat="40" lon="-105"/><wpt lat="40.1" lon="-105.1"/></gpx>`
    const group = addGpxLayers(L, {}, parseGpx(gpx), {
      url: "/a.gpx",
      timezone: null,
      waypoints: [{ id: "w1", place: null }, { id: "w2", place: "/places/abc" }],
    })

    expect(group.layers[0].popup.querySelector("a")).toBeNull()
    expect(group.layers[1].popup.querySelector("a").getAttribute("href")).toBe("/places/abc")
  })

  it("draws a file with more waypoints than the page lists", () => {
    const gpx = `<gpx><wpt lat="40" lon="-105"/><wpt lat="40.1" lon="-105.1"/></gpx>`
    const group = addGpxLayers(fakeLeaflet(), {}, parseGpx(gpx), {
      url: "/a.gpx",
      timezone: null,
      waypoints: [{ id: "w1", place: "/places/abc" }],
    })

    expect(group.layers.map((layer) => layer.popup.querySelector("a")?.getAttribute("href"))).toEqual(["/places/abc", undefined])
  })

  it("links nothing for a waypoint id the page doesn't list", () => {
    const L = fakeLeaflet()
    const group = addGpxLayers(L, {}, parseGpx(GPX), {
      url: "/a.gpx",
      timezone: null,
      waypoints: [{ id: "elsewhere", place: "/places/abc" }],
    })

    expect(group.layers.slice(2).map((layer) => layer.popup.querySelector("a"))).toEqual([null, null, null])
  })

  it("puts waypoint markers in the given group and keeps only lines in the trace's group", () => {
    const L = fakeLeaflet()
    const waypointGroup = { addLayers: vi.fn() }
    const group = addGpxLayers(L, {}, parseGpx(GPX), { url: "/a.gpx", timezone: null, waypoints: [] }, waypointGroup)

    expect(group.layers.map((layer) => layer.kind)).toEqual(["polyline", "polyline"])
    expect(waypointGroup.addLayers).toHaveBeenCalledTimes(1)
    const markers = waypointGroup.addLayers.mock.calls[0][0]
    expect(markers.map((layer) => layer.kind)).toEqual(["circleMarker", "circleMarker", "circleMarker"])
    expect(markers[0].popup.querySelector("strong").textContent).toBe("Start")
  })
})

describe("loadGpxLayers", () => {
  it("fetches and draws every trace, skipping any that fail", async () => {
    const L = fakeLeaflet()
    const errors = vi.spyOn(console, "error").mockImplementation(() => {})
    const fetchImpl = vi.fn((url) => {
      if (url === "/ok.gpx") return Promise.resolve({ ok: true, text: () => Promise.resolve(GPX) })
      if (url === "/missing.gpx") return Promise.resolve({ ok: false, status: 404, text: () => Promise.resolve(GPX) })
      return Promise.reject(new Error("offline"))
    })

    const traces = ["/ok.gpx", "/missing.gpx", "/offline.gpx"].map((url) => ({
      url,
      timezone: null,
      waypoints: [{ id: "w1", place: "/places/abc" }],
    }))
    const groups = await loadGpxLayers(L, {}, traces, fetchImpl)

    expect(fetchImpl).toHaveBeenCalledWith("/ok.gpx")
    expect(fetchImpl).toHaveBeenCalledTimes(3)
    expect(groups).toHaveLength(1)
    expect(groups[0].layer.layers).toHaveLength(5)
    expect(groups[0].parsed).toEqual(parseGpx(GPX))
    expect(groups[0].layer.layers[2].popup.querySelector("a").getAttribute("href")).toBe("/places/abc")
    expect(errors).toHaveBeenCalledTimes(2)
  })

  it("passes the waypoint group on to each trace", async () => {
    const L = fakeLeaflet()
    const waypointGroup = { addLayers: vi.fn() }
    const fetchImpl = vi.fn(() => Promise.resolve({ ok: true, text: () => Promise.resolve(GPX) }))
    const traces = [{ url: "/ok.gpx", timezone: null, waypoints: [] }]
    const groups = await loadGpxLayers(L, {}, traces, fetchImpl, waypointGroup)

    expect(groups[0].layer.layers).toHaveLength(2)
    expect(waypointGroup.addLayers.mock.calls[0][0]).toHaveLength(3)
  })

  it("draws nothing when there are no traces", async () => {
    const fetchImpl = vi.fn()
    expect(await loadGpxLayers(fakeLeaflet(), {}, [], fetchImpl)).toEqual([])
    expect(fetchImpl).not.toHaveBeenCalled()
  })
})

describe("combinedBounds", () => {
  it("covers every layer that has points", () => {
    const L = fakeLeaflet()
    const a = { getBounds: () => ({ points: [[1, 1]], isValid: () => true }) }
    const empty = { getBounds: () => ({ points: [], isValid: () => false }) }
    const b = { getBounds: () => ({ points: [[2, 2]], isValid: () => true }) }

    const bounds = combinedBounds(L, [a, empty, null, b])

    expect(bounds.points).toEqual([[1, 1], [2, 2]])
    expect(bounds.isValid()).toBe(true)
  })

  it("is not valid when nothing has points", () => {
    expect(combinedBounds(fakeLeaflet(), []).isValid()).toBe(false)
  })
})

describe("buildWaypointPopup in another language", () => {
  afterEach(() => {
    delete document.body.dataset.i18n
  })

  it("translates the labels, the kind, and the link text", () => {
    document.body.dataset.i18n = JSON.stringify({ "Recording gap": "Interruption", Time: "Heure", Until: "Jusqu’à", Elevation: "Altitude", Details: "Détails" })
    const el = buildWaypointPopup(
      { name: null, kind: "gap", lat: 40, lon: -105, ele: 5, time: 0, endTime: 1000 },
      { placeUrl: "/places/1" },
    )
    expect(el.querySelector("strong").textContent).toBe("Interruption")
    expect(Array.from(el.querySelectorAll("dt")).map((dt) => dt.textContent)).toEqual([
      "Heure",
      "Jusqu’à",
      "Altitude",
      "Position",
    ])
    expect(el.querySelector("a").textContent).toBe("Détails")
  })
})
