import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"
import { setupCooperativeTouch } from "./map_touch.js"

function createMapStub() {
  let enabled = true
  const container = document.createElement("div")
  container.id = "map"
  document.body.appendChild(container)

  return {
    container,
    dragging: {
      enable: vi.fn(() => {
        enabled = true
      }),
      disable: vi.fn(() => {
        enabled = false
      }),
      enabled: vi.fn(() => enabled),
    },
    getContainer: vi.fn(() => container),
  }
}

function dispatchTouchEvent(container, type, touchesCount) {
  const event = new Event(type)
  Object.defineProperty(event, "touches", {
    configurable: true,
    value: Array.from({ length: touchesCount }, () => ({})),
  })
  container.dispatchEvent(event)
}

describe("setupCooperativeTouch", () => {
  beforeEach(() => {
    vi.useFakeTimers()
    sessionStorage.clear()

    Object.defineProperty(navigator, "maxTouchPoints", {
      configurable: true,
      value: 1,
    })
  })

  afterEach(() => {
    vi.restoreAllMocks()
    vi.useRealTimers()
    document.body.innerHTML = ""
    sessionStorage.clear()
  })

  it("disables dragging initially on touch-capable devices", () => {
    const map = createMapStub()

    setupCooperativeTouch(map)

    expect(map.dragging.enabled()).toBe(false)
  })

  it("leaves the map alone on devices without touch", () => {
    // jsdom defines ontouchstart, so hide it to look like a mouse-only browser.
    const owner = [window, Object.getPrototypeOf(window)].find((o) => Object.hasOwn(o, "ontouchstart"))
    const descriptor = owner && Object.getOwnPropertyDescriptor(owner, "ontouchstart")
    if (owner) delete owner.ontouchstart
    Object.defineProperty(navigator, "maxTouchPoints", { configurable: true, value: 0 })

    try {
      const map = createMapStub()
      setupCooperativeTouch(map)
      expect(map.dragging.enabled()).toBe(true)
      expect(map.container.children).toHaveLength(0)

      Object.defineProperty(navigator, "maxTouchPoints", { configurable: true, value: 1 })
      setupCooperativeTouch(map)
      expect(map.dragging.enabled()).toBe(false)
    } finally {
      if (owner) Object.defineProperty(owner, "ontouchstart", descriptor)
    }
  })

  it("shows hint on first single-finger touch and stores session flag", () => {
    const map = createMapStub()
    setupCooperativeTouch(map)

    const hint = map.container.querySelector("div")
    expect(hint.classList.contains("hidden")).toBe(true)

    dispatchTouchEvent(map.container, "touchstart", 1)

    expect(hint.classList.contains("hidden")).toBe(false)
    expect(sessionStorage.getItem("revix:map-two-finger-hint-shown")).toBe("1")

    vi.advanceTimersByTime(1200)
    expect(hint.classList.contains("hidden")).toBe(true)
  })

  it("does not re-show hint after session flag is set", () => {
    const map = createMapStub()
    setupCooperativeTouch(map)
    const hint = map.container.querySelector("div")

    dispatchTouchEvent(map.container, "touchstart", 1)
    vi.advanceTimersByTime(1200)
    expect(hint.classList.contains("hidden")).toBe(true)

    dispatchTouchEvent(map.container, "touchstart", 1)
    expect(hint.classList.contains("hidden")).toBe(true)
  })

  it("enables dragging for two-finger gesture and disables it when touch count drops", () => {
    const map = createMapStub()
    setupCooperativeTouch(map)

    dispatchTouchEvent(map.container, "touchstart", 2)
    expect(map.dragging.enabled()).toBe(true)

    dispatchTouchEvent(map.container, "touchend", 1)
    expect(map.dragging.enabled()).toBe(false)
  })

  it("follows fingers that join or leave mid-gesture", () => {
    const map = createMapStub()
    setupCooperativeTouch(map)

    dispatchTouchEvent(map.container, "touchmove", 2)
    expect(map.dragging.enabled()).toBe(true)

    dispatchTouchEvent(map.container, "touchmove", 1)
    expect(map.dragging.enabled()).toBe(false)
  })

  it("saves the hint for a one-finger touch", () => {
    const map = createMapStub()
    setupCooperativeTouch(map)
    const hint = map.container.querySelector("div")

    dispatchTouchEvent(map.container, "touchstart", 2)
    dispatchTouchEvent(map.container, "touchend", 0)
    expect(hint.classList.contains("hidden")).toBe(true)

    dispatchTouchEvent(map.container, "touchstart", 1)
    expect(hint.classList.contains("hidden")).toBe(false)
  })

  it("disables dragging on touchcancel", () => {
    const map = createMapStub()
    setupCooperativeTouch(map)

    dispatchTouchEvent(map.container, "touchstart", 2)
    dispatchTouchEvent(map.container, "touchcancel", 0)

    expect(map.dragging.enabled()).toBe(false)
  })
})

describe("setupCooperativeTouch in another language", () => {
  afterEach(() => {
    delete document.body.dataset.i18n
    document.body.innerHTML = ""
  })

  it("translates the hint", () => {
    document.body.dataset.i18n = JSON.stringify({ "Use two fingers to move the map": "Utilisez deux doigts" })
    Object.defineProperty(navigator, "maxTouchPoints", { configurable: true, value: 1 })
    const map = createMapStub()
    setupCooperativeTouch(map)

    expect(map.container.querySelector("div").textContent).toBe("Utilisez deux doigts")
  })
})
