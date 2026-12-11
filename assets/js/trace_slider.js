// The trace page's slider: drag along a trace to see where it was, when, and
// at what elevation. Carried over from Klaxon's trace page, which moves by
// share of the distance travelled and stops at the first recorded point at or
// past it. Unlike Klaxon, it follows every segment rather than the last line
// drawn, shows times in the trace's own time zone, and names a waypoint it
// passes.

import { waypointName } from "./waypoint_kind.js"
import { t } from "./i18n.js"

// The sphere the server's Haversine package uses, so the slider's distance at
// the end matches the distance on the page.
export const EARTH_RADIUS_METERS = 6371008.8

// The processor's stop radius: a waypoint this close is where the trace is.
export const NEARBY_METERS = 50

const rad = (degrees) => (degrees * Math.PI) / 180

function distance(a, b) {
  const h =
    Math.sin(rad(b.lat - a.lat) / 2) ** 2 +
    Math.cos(rad(a.lat)) * Math.cos(rad(b.lat)) * Math.sin(rad(b.lon - a.lon) / 2) ** 2
  return 2 * Math.atan2(Math.sqrt(h), Math.sqrt(1 - h)) * EARTH_RADIUS_METERS
}

/**
 * Lays the trace's points end to end with the distance travelled to each.
 * Distance adds up within a segment; the gap between segments adds nothing.
 */
export function buildProfile(segments) {
  const points = []
  let total = 0

  for (const segment of segments) {
    segment.forEach((point, index) => {
      if (index > 0) total += distance(segment[index - 1], point)
      points.push({ ...point, distance: total })
    })
  }

  return { points, total }
}

/** The first point at or past `fraction` (0 to 1) of the distance travelled. */
export function pointAt(profile, fraction) {
  if (profile.points.length === 0) return null
  // Past the end (fraction over 1), no point is far enough: use the last.
  const target = profile.total * fraction
  return profile.points.find((point) => point.distance >= target) ?? profile.points.at(-1)
}

export function formatElapsed(milliseconds) {
  const seconds = Math.floor(milliseconds / 1000)
  const pad = (n) => String(n).padStart(2, "0")
  return `${Math.floor(seconds / 3600)}:${pad(Math.floor((seconds % 3600) / 60))}:${pad(seconds % 60)}`
}

function timeParts(milliseconds, timeZone) {
  return new Intl.DateTimeFormat("en-US", {
    timeZone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
    hourCycle: "h23",
    timeZoneName: "short",
  }).formatToParts(new Date(milliseconds))
}

/** A time as "YYYY-MM-DD HH:MM:SS ZONE" in `timeZone`, or in UTC if that zone is unknown. */
export function formatTime(milliseconds, timeZone) {
  let parts
  try {
    parts = timeParts(milliseconds, timeZone || "UTC")
  } catch {
    parts = timeParts(milliseconds, "UTC")
  }
  const part = Object.fromEntries(parts.map(({ type, value }) => [type, value]))
  return `${part.year}-${part.month}-${part.day} ${part.hour}:${part.minute}:${part.second} ${part.timeZoneName}`
}

/**
 * The waypoint within `NEARBY_METERS` of `point`, or null. Where several are
 * (a loop's start and end), the one nearest in time wins, then the nearest.
 */
export function nearbyWaypoint(point, waypoints) {
  return waypoints
    .map((waypoint) => ({ waypoint, meters: distance(point, waypoint), seconds: timeApart(point, waypoint) }))
    .filter(({ meters }) => meters <= NEARBY_METERS)
    .reduce((best, candidate) => (best === null || closer(candidate, best) ? candidate : best), null)?.waypoint ?? null
}

function timeApart(a, b) {
  return a.time == null || b.time == null ? Infinity : Math.abs(a.time - b.time)
}

function closer(a, b) {
  return a.seconds !== b.seconds ? a.seconds < b.seconds : a.meters < b.meters
}

/**
 * `[label, value]` pairs describing a point, leaving out what was not
 * recorded, and starting with the waypoint it is near, if any.
 */
export function describePosition(point, profile, timeZone, waypoints = []) {
  const start = profile.points[0]
  const details = []
  const near = nearbyWaypoint(point, waypoints)

  if (near) details.push([t("Near"), waypointName(near)])

  if (point.time !== null) details.push([t("Time"), formatTime(point.time, timeZone)])
  if (point.time !== null && start.time !== null) details.push([t("Elapsed"), formatElapsed(point.time - start.time)])
  if (point.ele !== null) details.push([t("Elevation"), `${point.ele.toFixed(0)} m`])
  details.push([t("Distance"), `${(point.distance / 1000).toFixed(2)} km`])
  details.push([t("Position"), `${point.lat.toFixed(6)}, ${point.lon.toFixed(6)}`])

  return details
}

/** The popup for a position: a definition list built from DOM nodes, never HTML. */
export function buildPositionContent(details) {
  const list = document.createElement("dl")
  list.className = "grid grid-cols-[auto_1fr] gap-x-2 m-0"
  for (const [label, value] of details) {
    const term = document.createElement("dt")
    term.className = "font-semibold"
    term.textContent = label
    const description = document.createElement("dd")
    description.textContent = value
    list.append(term, description)
  }
  return list
}

/**
 * Wires the slider to a marker on the map. `segments` and `waypoints` are the
 * trace's parsed segments and waypoints; `info` is a live region that repeats
 * the popup as text. Returns a teardown function.
 */
export function setupTraceSlider({ L, map, slider, info, segments, waypoints = [], timezone }) {
  const profile = buildProfile(segments)
  if (profile.points.length === 0) return () => {}

  const start = profile.points[0]
  const marker = L.marker([start.lat, start.lon]).addTo(map)

  const onInput = () => {
    const point = pointAt(profile, Number(slider.value) / Number(slider.max))
    const details = describePosition(point, profile, timezone, waypoints)
    marker.setLatLng([point.lat, point.lon]).bindPopup(buildPositionContent(details)).openPopup()
    info.textContent = details.map(([label, value]) => `${label}: ${value}`).join(" · ")
  }

  slider.addEventListener("input", onInput)
  slider.disabled = false

  return () => {
    slider.removeEventListener("input", onInput)
    marker.remove()
  }
}
