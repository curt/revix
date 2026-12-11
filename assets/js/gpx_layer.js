// Draws trace GPX files (served from media storage) on a Leaflet map. Waypoint
// names come from uploaded files, so popups are built from DOM nodes rather
// than an HTML string.

import { SAFE_URL } from "./map_popup.js"
import { buildPositionContent, formatTime } from "./trace_slider.js"
import { kindLabel, waypointName } from "./waypoint_kind.js"
import { t } from "./i18n.js"

// Revix writes each waypoint's stored id as <extensions><revix:id>, and a
// recording gap's end time as <revix:end>.
const REVIX_NS = "urn:revix:gpx:1"

const LINE_STYLE = { color: "#2563eb", weight: 4, opacity: 0.8 }
const WAYPOINT_STYLE = { radius: 6, color: "#1e3a8a", fillColor: "#ffffff", fillOpacity: 1, weight: 2 }

function coordinate(el, attribute) {
  const text = (el.getAttribute(attribute) ?? "").trim()
  const value = Number(text)
  return text !== "" && Number.isFinite(value) ? value : null
}

function position(el) {
  const lat = coordinate(el, "lat")
  const lon = coordinate(el, "lon")
  return lat === null || lon === null ? null : [lat, lon]
}

function number(text) {
  const value = Number(text)
  return text !== null && text !== "" && Number.isFinite(value) ? value : null
}

function timestamp(text) {
  const value = text ? Date.parse(text) : NaN
  return Number.isNaN(value) ? null : value
}

function trackpoint(trkpt) {
  const point = position(trkpt)
  if (!point) return []
  const [lat, lon] = point
  return [{ lat, lon, ele: number(childText(trkpt, "ele")), time: timestamp(childText(trkpt, "time")) }]
}

function revixText(wpt, tag) {
  return wpt.getElementsByTagNameNS(REVIX_NS, tag)[0]?.textContent.trim() || null
}

function childText(el, tag) {
  const child = el.getElementsByTagName(tag)[0]
  return child ? child.textContent.trim() : null
}

/**
 * Reads a GPX document into `{segments, waypoints}`: each non-empty track
 * segment as a list of `{lat, lon, ele, time}` (time in epoch milliseconds;
 * ele and time null when missing), and each waypoint as
 * `{id, lat, lon, ele, time, name, kind, endTime}`, where kind comes from
 * `<type>` (Revix writes start, end, stop, gap, or marked) and defaults to
 * marked, id is the stored waypoint's id from Revix's extension, or null, and
 * endTime is when a recording gap ended (epoch milliseconds), or null. Points without a
 * usable position are skipped; a document that is not XML yields nothing.
 */
export function parseGpx(text) {
  const doc = new DOMParser().parseFromString(text, "application/xml")
  if (doc.getElementsByTagName("parsererror").length > 0) return { segments: [], waypoints: [] }

  const segments = Array.from(doc.getElementsByTagName("trkseg"))
    .map((segment) => Array.from(segment.getElementsByTagName("trkpt")).flatMap(trackpoint))
    .filter((points) => points.length > 0)

  const waypoints = Array.from(doc.getElementsByTagName("wpt")).flatMap((wpt) => {
    const point = position(wpt)
    if (!point) return []
    const [lat, lon] = point
    return [
      {
        id: revixText(wpt, "id"),
        lat,
        lon,
        ele: number(childText(wpt, "ele")),
        time: timestamp(childText(wpt, "time")),
        name: childText(wpt, "name") || null,
        kind: childText(wpt, "type") || "marked",
        endTime: timestamp(revixText(wpt, "end")),
      },
    ]
  })

  return { segments, waypoints }
}

/**
 * Reads the map element's `data-traces` JSON list into
 * `{url, timezone, waypoints}` entries, each waypoint `{id, place}` with its
 * linked place's URL or null. Entries without a URL are dropped and anything
 * that is not a list is no traces.
 */
export function parseMapTraces(value) {
  let traces
  try {
    traces = JSON.parse(value ?? "[]")
  } catch {
    return []
  }
  return Array.isArray(traces) ? traces.flatMap(mapTrace) : []
}

function mapTrace(trace) {
  if (typeof trace?.url !== "string") return []
  return [
    {
      url: trace.url,
      timezone: trace.timezone ?? null,
      waypoints: Array.isArray(trace.waypoints) ? trace.waypoints.map(mapWaypoint) : [],
    },
  ]
}

function mapWaypoint(waypoint) {
  return { id: waypoint?.id ?? null, place: waypoint?.place ?? null }
}

// The place a drawn waypoint links to: by id, or, for a file written before
// Revix stored ids in it, by position.
function placeFinder(waypoints) {
  const byId = new Map(waypoints.map(({ id, place }) => [id, place]))
  return (waypoint, index) =>
    waypoint.id === null ? (waypoints[index]?.place ?? null) : (byId.get(waypoint.id) ?? null)
}

function waypointDetails(waypoint, timezone) {
  const details = []
  if (waypoint.time != null) details.push([t("Time"), formatTime(waypoint.time, timezone)])
  if (waypoint.endTime != null) details.push([t("Until"), formatTime(waypoint.endTime, timezone)])
  if (waypoint.ele != null) details.push([t("Elevation"), `${waypoint.ele.toFixed(0)} m`])
  details.push([t("Position"), `${waypoint.lat.toFixed(6)}, ${waypoint.lon.toFixed(6)}`])
  return details
}

/**
 * A waypoint's popup: its name and kind, its time (in `timezone`, else UTC),
 * elevation and position, and a Details link to `placeUrl` when the
 * waypoint is linked to a place. Built from DOM nodes, never HTML.
 */
export function buildWaypointPopup(waypoint, { timezone = null, placeUrl = null } = {}) {
  const container = document.createElement("div")

  const nameRow = document.createElement("div")
  const strong = document.createElement("strong")
  strong.textContent = waypointName(waypoint)
  nameRow.appendChild(strong)
  container.appendChild(nameRow)

  const kindRow = document.createElement("div")
  kindRow.textContent = kindLabel(waypoint.kind)
  container.appendChild(kindRow)

  container.appendChild(buildPositionContent(waypointDetails(waypoint, timezone)))

  if (typeof placeUrl === "string" && SAFE_URL.test(placeUrl)) {
    const linkRow = document.createElement("div")
    const link = document.createElement("a")
    link.href = placeUrl
    link.textContent = t("Details")
    linkRow.appendChild(link)
    container.appendChild(linkRow)
  }

  return container
}

/**
 * Adds the parsed trace's lines and waypoint markers to `map` as one group.
 * `trace` (from `parseMapTraces`) gives the zone for waypoint times and the
 * place each waypoint links to. Given a `waypointGroup` (a marker cluster
 * group, say), the waypoint markers go there instead and the returned group
 * holds only the lines.
 */
export function addGpxLayers(L, map, parsed, trace = { timezone: null, waypoints: [] }, waypointGroup = null) {
  const placeOf = placeFinder(trace.waypoints)
  const lines = parsed.segments.map((points) =>
    L.polyline(
      points.map(({ lat, lon }) => [lat, lon]),
      LINE_STYLE,
    ),
  )
  const markers = parsed.waypoints.map((waypoint, index) =>
    L.circleMarker([waypoint.lat, waypoint.lon], WAYPOINT_STYLE).bindPopup(
      buildWaypointPopup(waypoint, { timezone: trace.timezone, placeUrl: placeOf(waypoint, index) }),
    ),
  )
  return L.featureGroup(traceLayers(lines, markers, waypointGroup)).addTo(map)
}

function traceLayers(lines, markers, waypointGroup) {
  if (!waypointGroup) return [...lines, ...markers]
  waypointGroup.addLayers(markers)
  return lines
}

/**
 * Fetches each trace's GPX (from `parseMapTraces`) and draws it, with its
 * waypoints in `waypointGroup` when one is given (see `addGpxLayers`).
 * Resolves to `{layer, parsed}` for each trace drawn; a trace that can't be
 * fetched or read is logged and left off.
 */
export function loadGpxLayers(L, map, traces, fetchImpl = fetch, waypointGroup = null) {
  return Promise.all(
    traces.map((trace) =>
      fetchImpl(trace.url)
        .then((response) => (response.ok ? response.text() : Promise.reject(new Error(`${response.status} ${trace.url}`))))
        .then((text) => {
          const parsed = parseGpx(text)
          return { layer: addGpxLayers(L, map, parsed, trace, waypointGroup), parsed }
        })
        .catch((error) => {
          console.error("Error loading GPX:", error)
          return null
        }),
    ),
  ).then((traces) => traces.filter(Boolean))
}

/** One bounds covering every layer; Leaflet ignores the empty ones when extending. */
export function combinedBounds(L, layers) {
  return layers
    .filter(Boolean)
    .map((layer) => layer.getBounds())
    .reduce((all, bounds) => all.extend(bounds), L.latLngBounds([]))
}
