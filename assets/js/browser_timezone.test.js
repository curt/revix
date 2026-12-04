import { describe, it, expect, vi, afterEach } from "vitest"
import { browserTimezone, connectParams, createTimezoneHook } from "./browser_timezone.js"

function mockZone(timeZone) {
  return vi.spyOn(Intl, "DateTimeFormat").mockImplementation(() => ({
    resolvedOptions: () => ({ timeZone })
  }))
}

function mockNoZone() {
  vi.spyOn(Intl, "DateTimeFormat").mockImplementation(() => {
    throw new RangeError("no zone")
  })
}

describe("browserTimezone", () => {
  afterEach(() => vi.restoreAllMocks())

  it("returns the zone the browser resolves", () => {
    mockZone("America/Denver")
    expect(browserTimezone()).toBe("America/Denver")
  })

  it("returns undefined when the browser cannot resolve a zone", () => {
    mockNoZone()
    expect(browserTimezone()).toBeUndefined()
  })
})

describe("connectParams", () => {
  afterEach(() => vi.restoreAllMocks())

  it("sends the CSRF token and the browser zone", () => {
    mockZone("America/Denver")
    expect(connectParams("tok")()).toEqual({ _csrf_token: "tok", timezone: "America/Denver" })
  })

  it("reads the zone again on each join", () => {
    const params = connectParams("tok")
    mockZone("America/Denver")
    expect(params().timezone).toBe("America/Denver")

    vi.restoreAllMocks()
    mockZone("America/New_York")
    expect(params().timezone).toBe("America/New_York")
  })
})

describe("Timezone hook", () => {
  afterEach(() => vi.restoreAllMocks())

  function mountHook() {
    const hook = createTimezoneHook()
    hook.pushEvent = vi.fn()
    hook.mounted()
    return hook
  }

  it("pushes set_timezone with the browser zone", () => {
    mockZone("Europe/Paris")
    expect(mountHook().pushEvent).toHaveBeenCalledWith("set_timezone", { timezone: "Europe/Paris" })
  })

  it("pushes nothing when the browser cannot resolve a zone", () => {
    mockNoZone()
    expect(mountHook().pushEvent).not.toHaveBeenCalled()
  })
})
