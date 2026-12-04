import { describe, it, expect, beforeEach } from "vitest"
import { localDate, localizeDates, createLocalDateHook } from "./local_date.js"

// Builds the ISO string for a local wall-clock time, so the expected date holds
// whatever zone the test runner is in.
function isoAt(year, monthIndex, day, hour) {
  return new Date(year, monthIndex, day, hour, 0, 0).toISOString()
}

describe("localDate", () => {
  it("formats an ISO datetime as the local YYYY-MM-DD date", () => {
    expect(localDate(isoAt(2026, 4, 26, 23))).toBe("2026-05-26")
  })

  it("pads single-digit months and days", () => {
    expect(localDate(isoAt(2026, 0, 5, 0))).toBe("2026-01-05")
  })

  it("returns null for a value that is not a date", () => {
    expect(localDate("not a date")).toBeNull()
    expect(localDate(null)).toBeNull()
  })
})

describe("localizeDates", () => {
  beforeEach(() => {
    document.body.innerHTML = ""
  })

  it("rewrites only times marked data-local-date", () => {
    document.body.innerHTML = `
      <time id="marked" data-local-date datetime="${isoAt(2026, 4, 26, 23)}">2026-05-27</time>
      <time id="plain" datetime="${isoAt(2026, 4, 26, 23)}">2026-05-27</time>
      <time id="bad" data-local-date datetime="nope">2026-05-27</time>`

    localizeDates(document)

    expect(document.getElementById("marked").textContent).toBe("2026-05-26")
    expect(document.getElementById("plain").textContent).toBe("2026-05-27")
    expect(document.getElementById("bad").textContent).toBe("2026-05-27")
  })
})

describe("LocalDate hook", () => {
  it("localizes its element on mount and again after a patch", () => {
    const el = document.createElement("time")
    el.setAttribute("datetime", isoAt(2026, 4, 26, 23))
    el.textContent = "2026-05-27"

    const hook = createLocalDateHook()
    hook.el = el
    hook.mounted()
    expect(el.textContent).toBe("2026-05-26")

    el.textContent = "2026-05-27"
    hook.updated()
    expect(el.textContent).toBe("2026-05-26")
  })
})
