import { describe, it, expect, vi, afterEach } from "vitest"
import {
  EARTH_RADIUS_METERS,
  buildProfile,
  pointAt,
  formatElapsed,
  formatTime,
  describePosition,
  nearbyWaypoint,
  buildPositionContent,
  setupTraceSlider,
} from "./trace_slider.js"

const T0 = Date.UTC(2026, 4, 8, 14, 0, 0)
const p = (lat, lon, seconds, ele = null) => ({ lat, lon, ele, time: seconds === null ? null : T0 + seconds * 1000 })

// Haversine on the same sphere as the server's distance (Haversine package).
function haversine(a, b) {
  const rad = (d) => (d * Math.PI) / 180
  const h =
    Math.sin(rad(b.lat - a.lat) / 2) ** 2 +
    Math.cos(rad(a.lat)) * Math.cos(rad(b.lat)) * Math.sin(rad(b.lon - a.lon) / 2) ** 2
  return 2 * Math.atan2(Math.sqrt(h), Math.sqrt(1 - h)) * EARTH_RADIUS_METERS
}

afterEach(() => {
  vi.restoreAllMocks()
})

describe("buildProfile", () => {
  it("adds up distance along each segment, but not across the gap between segments", () => {
    const a = p(40.0, -105.0, 0)
    const b = p(40.01, -105.0, 60)
    const c = p(41.0, -105.0, 3600)
    const d = p(41.02, -105.0, 3700)

    const profile = buildProfile([[a, b], [c, d]])

    expect(profile.points.map((point) => point.distance)).toEqual([
      0,
      haversine(a, b),
      haversine(a, b),
      haversine(a, b) + haversine(c, d),
    ])
    expect(profile.total).toBe(haversine(a, b) + haversine(c, d))
    expect(profile.points[3]).toMatchObject({ lat: 41.02, lon: -105.0, time: T0 + 3700 * 1000 })
  })

  it("measures east-west distance too", () => {
    // From the equator to any point 90 degrees of longitude away is a quarter
    // of the way around the globe, whatever its latitude.
    const profile = buildProfile([[p(0, 0, 0), p(60, 90, 60)]])
    expect(profile.total).toBeCloseTo((EARTH_RADIUS_METERS * Math.PI) / 2, 3)
  })

  it("is empty without points", () => {
    expect(buildProfile([])).toEqual({ points: [], total: 0 })
  })

  it("uses the server's Earth radius", () => {
    expect(EARTH_RADIUS_METERS).toBe(6371008.8)
  })
})

describe("pointAt", () => {
  const profile = buildProfile([[p(40.0, -105.0, 0), p(40.01, -105.0, 60), p(40.02, -105.0, 120)]])

  it("is the first point at or past that share of the distance", () => {
    expect(pointAt(profile, 0)).toBe(profile.points[0])
    expect(pointAt(profile, 0.25)).toBe(profile.points[1])
    expect(pointAt(profile, profile.points[1].distance / profile.total)).toBe(profile.points[1])
    expect(pointAt(profile, 0.75)).toBe(profile.points[2])
    expect(pointAt(profile, 1)).toBe(profile.points[2])
  })

  it("stays within the trace", () => {
    expect(pointAt(profile, -1)).toBe(profile.points[0])
    expect(pointAt(profile, 2)).toBe(profile.points[2])
  })

  it("is nothing for an empty trace", () => {
    expect(pointAt(buildProfile([]), 0.5)).toBeNull()
  })
})

describe("formatElapsed", () => {
  it("is hours, minutes, and seconds", () => {
    expect(formatElapsed(0)).toBe("0:00:00")
    expect(formatElapsed(59_999)).toBe("0:00:59")
    expect(formatElapsed((3 * 3600 + 7 * 60 + 5) * 1000)).toBe("3:07:05")
    expect(formatElapsed(26 * 3600 * 1000)).toBe("26:00:00")
  })
})

describe("formatTime", () => {
  it("is the date and time in the trace's time zone", () => {
    expect(formatTime(T0 + 3 * 1000, "America/Denver")).toBe("2026-05-08 08:00:03 MDT")
  })

  it("falls back to UTC for an unknown time zone", () => {
    expect(formatTime(T0, "Mars/Olympus")).toBe("2026-05-08 14:00:00 UTC")
    expect(formatTime(T0, undefined)).toBe("2026-05-08 14:00:00 UTC")
  })
})

describe("describePosition", () => {
  it("gives the time, elapsed time, elevation, distance, and position", () => {
    const profile = buildProfile([[p(40.0, -105.0, 0, 1600), p(40.01, -105.0, 3725, 1650.6)]])

    expect(describePosition(profile.points[1], profile, "America/Denver")).toEqual([
      ["Time", "2026-05-08 09:02:05 MDT"],
      ["Elapsed", "1:02:05"],
      ["Elevation", "1651 m"],
      ["Distance", `${(profile.total / 1000).toFixed(2)} km`],
      ["Position", "40.010000, -105.000000"],
    ])
  })

  it("leaves out what the trace did not record", () => {
    const profile = buildProfile([[p(40.0, -105.0, null), p(40.01, -105.0, null)]])

    expect(describePosition(profile.points[1], profile, "UTC").map(([label]) => label)).toEqual([
      "Distance",
      "Position",
    ])
  })

  it("leaves out the elapsed time when the start has no time", () => {
    const profile = buildProfile([[p(40.0, -105.0, null), p(40.01, -105.0, 60)]])

    expect(describePosition(profile.points[1], profile, "UTC").map(([label]) => label)).toEqual([
      "Time",
      "Distance",
      "Position",
    ])
  })

  it("leaves out both times when only the start has one", () => {
    const profile = buildProfile([[p(40.0, -105.0, 0), p(40.01, -105.0, null)]])

    expect(describePosition(profile.points[1], profile, "UTC").map(([label]) => label)).toEqual([
      "Distance",
      "Position",
    ])
  })

  it("starts with the name of a waypoint it is near, or its kind", () => {
    const profile = buildProfile([[p(40.0, -105.0, 0), p(40.01, -105.0, 60)]])
    const lunch = { ...p(40.01, -105.0, 60), name: "Lunch Break", kind: "stop" }
    const unnamed = { ...p(40.0, -105.0, 0), name: null, kind: "start" }

    expect(describePosition(profile.points[1], profile, "UTC", [unnamed, lunch])[0]).toEqual(["Near", "Lunch Break"])
    expect(describePosition(profile.points[0], profile, "UTC", [unnamed, lunch])[0]).toEqual(["Near", "Start"])
    expect(describePosition(profile.points[1], profile, "UTC")[0][0]).toBe("Time")
  })

  it("keeps a zero elevation", () => {
    const profile = buildProfile([[p(0.0, 0.0, 0, 0)]])
    expect(describePosition(profile.points[0], profile, "UTC")).toContainEqual(["Elevation", "0 m"])
  })
})

describe("nearbyWaypoint", () => {
  const here = p(40.0, -105.0, 600)
  // 0.0004 degrees of latitude is about 44 m; 0.0005 is about 56 m.
  const waypoint = (lat, seconds, name = null, kind = "marked") => ({ ...p(lat, -105.0, seconds), name, kind })

  it("is the waypoint within 50 meters", () => {
    const bench = waypoint(40.0004, 600, "Bench")
    expect(nearbyWaypoint(here, [waypoint(40.01, 600, "Far"), bench])).toBe(bench)
  })

  it("is nothing past 50 meters or without waypoints", () => {
    expect(nearbyWaypoint(here, [waypoint(40.0005, 600, "Just Past")])).toBeNull()
    expect(nearbyWaypoint(here, [])).toBeNull()
  })

  it("prefers the waypoint nearest in time, as at the start and end of a loop", () => {
    const start = waypoint(40.0001, 0, null, "start")
    const end = waypoint(40.0, 7200, null, "end")
    expect(nearbyWaypoint(p(40.0, -105.0, 30), [end, start])).toBe(start)
    expect(nearbyWaypoint(p(40.0, -105.0, 7100), [start, end])).toBe(end)
  })

  it("picks the same waypoint whatever order they come in", () => {
    const sooner = waypoint(40.0003, 700, "Sooner")
    const later = waypoint(40.0, 5000, "Later")
    expect(nearbyWaypoint(here, [sooner, later])).toBe(sooner)
    expect(nearbyWaypoint(here, [later, sooner])).toBe(sooner)

    const near = waypoint(40.0001, null, "Near")
    const far = waypoint(40.0003, null, "Far")
    expect(nearbyWaypoint(here, [near, far])).toBe(near)
    expect(nearbyWaypoint(here, [far, near])).toBe(near)
  })

  it("does not take a missing time for the start of 1970", () => {
    const untimed = waypoint(40.0, null, "Untimed")
    const timed = waypoint(40.0003, 5000, "Timed")
    const early = { ...here, time: 1000 }
    expect(nearbyWaypoint(early, [untimed, timed])).toBe(timed)
  })

  it("prefers a timed waypoint, then the nearest in distance", () => {
    const untimed = waypoint(40.0, null, "Untimed")
    const timed = waypoint(40.0003, 5000, "Timed")
    const closer = waypoint(40.0001, null, "Closer")
    expect(nearbyWaypoint(here, [untimed, timed])).toBe(timed)
    expect(nearbyWaypoint(here, [waypoint(40.0003, null), closer])).toBe(closer)
    expect(nearbyWaypoint(p(40.0, -105.0, null), [waypoint(40.0003, 600), closer])).toBe(closer)
  })
})

describe("buildPositionContent", () => {
  it("lists each detail as a term and its value", () => {
    const el = buildPositionContent([
      ["Elevation", "1651 m"],
      ["Distance", "<b>1</b> km"],
    ])

    expect(Array.from(el.querySelectorAll("dt")).map((dt) => dt.textContent)).toEqual(["Elevation", "Distance"])
    expect(Array.from(el.querySelectorAll("dd")).map((dd) => dd.textContent)).toEqual(["1651 m", "<b>1</b> km"])
    expect(el.querySelector("b")).toBeNull()
  })
})

describe("setupTraceSlider", () => {
  function fakeLeaflet() {
    const marker = {
      setLatLng: vi.fn(function () { return this }),
      bindPopup: vi.fn(function () { return this }),
      openPopup: vi.fn(function () { return this }),
      addTo: vi.fn(function () { return this }),
      remove: vi.fn(),
    }
    return { marker: vi.fn(() => marker), markerInstance: marker }
  }

  function setup(segments, value = "0", waypoints = []) {
    document.body.innerHTML = `<input id="slider" type="range" min="0" max="1000" value="${value}" disabled><p id="info"></p>`
    const L = fakeLeaflet()
    const map = {}
    const slider = document.getElementById("slider")
    const info = document.getElementById("info")
    const teardown = setupTraceSlider({ L, map, slider, info, segments, waypoints, timezone: "America/Denver" })
    return { L, map, slider, info, teardown }
  }

  const segments = [[p(40.0, -105.0, 0, 1600), p(40.01, -105.0, 60, 1610), p(40.02, -105.0, 120, 1620)]]

  it("puts a marker at the start and enables the slider", () => {
    const { L, map, slider } = setup(segments)

    expect(L.marker).toHaveBeenCalledWith([40.0, -105.0])
    expect(L.markerInstance.addTo).toHaveBeenCalledWith(map)
    expect(slider.disabled).toBe(false)
  })

  it("moves the marker along the trace and describes where it is", () => {
    const { L, slider, info } = setup(segments)

    slider.value = "250"
    slider.dispatchEvent(new Event("input"))

    expect(L.markerInstance.setLatLng).toHaveBeenLastCalledWith([40.01, -105.0])
    expect(L.markerInstance.openPopup).toHaveBeenCalled()
    const popup = L.markerInstance.bindPopup.mock.lastCall[0]
    expect(popup.querySelector("dd").textContent).toBe("2026-05-08 08:01:00 MDT")
    const distance = (buildProfile(segments).points[1].distance / 1000).toFixed(2)
    expect(info.textContent).toBe(
      `Time: 2026-05-08 08:01:00 MDT · Elapsed: 0:01:00 · Elevation: 1610 m · Distance: ${distance} km · Position: 40.010000, -105.000000`,
    )

    slider.value = "1000"
    slider.dispatchEvent(new Event("input"))
    expect(L.markerInstance.setLatLng).toHaveBeenLastCalledWith([40.02, -105.0])
  })

  it("names a waypoint the slider is near", () => {
    const lunch = { ...p(40.02, -105.0, 120), name: "Lunch", kind: "stop" }
    const { L, slider, info } = setup(segments, "0", [lunch])

    slider.value = "1000"
    slider.dispatchEvent(new Event("input"))

    expect(L.markerInstance.bindPopup.mock.lastCall[0].querySelector("dd").textContent).toBe("Lunch")
    expect(info.textContent).toMatch(/^Near: Lunch · Time:/)
  })

  it("stops following the slider after teardown", () => {
    const { L, slider, teardown } = setup(segments)

    teardown()
    slider.value = "500"
    slider.dispatchEvent(new Event("input"))

    expect(L.markerInstance.setLatLng).not.toHaveBeenCalled()
    expect(L.markerInstance.remove).toHaveBeenCalled()
  })

  it("leaves the slider disabled for a trace without points", () => {
    const { L, slider } = setup([])

    expect(L.marker).not.toHaveBeenCalled()
    expect(slider.disabled).toBe(true)
  })
})

describe("describePosition in another language", () => {
  afterEach(() => {
    delete document.body.dataset.i18n
  })

  it("translates the labels and a nearby waypoint's kind", () => {
    document.body.dataset.i18n = JSON.stringify({ Near: "Près de", Time: "Heure", Elapsed: "Écoulé", Elevation: "Altitude", Distance: "Parcouru", Position: "Coordonnées", Start: "Départ" })
    const profile = buildProfile([[p(40.0, -105.0, 0, 1600), p(40.01, -105.0, 60, 1650)]])
    const start = { ...p(40.0, -105.0, 0), name: null, kind: "start" }

    expect(describePosition(profile.points[0], profile, "UTC", [start]).map(([label]) => label)).toEqual([
      "Près de",
      "Heure",
      "Écoulé",
      "Altitude",
      "Parcouru",
      "Coordonnées",
    ])
    expect(describePosition(profile.points[0], profile, "UTC", [start])[0][1]).toBe("Départ")
  })
})
