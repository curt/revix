import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"
import { DARK_CLASS, DARK_MEDIA_QUERY, isDarkTheme, setupMapTheme } from "./map_theme.js"

// jsdom has no matchMedia, so install a controllable one on window.
function stubMatchMedia(initialMatches) {
  const state = { matches: initialMatches }
  const listeners = new Set()
  window.matchMedia = vi.fn((query) => {
    expect(query).toBe(DARK_MEDIA_QUERY)
    return {
      get matches() {
        return state.matches
      },
      addEventListener: (_type, fn) => listeners.add(fn),
      removeEventListener: (_type, fn) => listeners.delete(fn),
    }
  })
  return {
    setOSDark(matches) {
      state.matches = matches
      for (const fn of [...listeners]) fn({ matches })
    },
    listenerCount: () => listeners.size,
  }
}

function fakeMap() {
  const container = document.createElement("div")
  container.id = "map"
  document.body.appendChild(container)
  return { container, getContainer: () => container }
}

const flushObserver = () => new Promise((resolve) => setTimeout(resolve, 0))

beforeEach(() => {
  document.documentElement.removeAttribute("data-theme")
})

afterEach(() => {
  document.documentElement.removeAttribute("data-theme")
  document.body.innerHTML = ""
  vi.restoreAllMocks()
})

describe("isDarkTheme", () => {
  it("is dark when data-theme is dark, whatever the OS says", () => {
    const os = stubMatchMedia(false)
    document.documentElement.setAttribute("data-theme", "dark")
    expect(isDarkTheme(document, window)).toBe(true)
    os.setOSDark(true)
    expect(isDarkTheme(document, window)).toBe(true)
  })

  it("is light when data-theme is light, even when the OS is dark", () => {
    stubMatchMedia(true)
    document.documentElement.setAttribute("data-theme", "light")
    expect(isDarkTheme(document, window)).toBe(false)
  })

  it("follows the OS color scheme when no theme is set", () => {
    const os = stubMatchMedia(false)
    expect(isDarkTheme(document, window)).toBe(false)
    os.setOSDark(true)
    expect(isDarkTheme(document, window)).toBe(true)
  })
})

describe("setupMapTheme", () => {
  it("leaves the map light when the theme is light", () => {
    stubMatchMedia(false)
    const map = fakeMap()
    setupMapTheme(map)
    expect(map.container.classList.contains(DARK_CLASS)).toBe(false)
  })

  it("marks the map dark when the theme is dark", () => {
    stubMatchMedia(false)
    document.documentElement.setAttribute("data-theme", "dark")
    const map = fakeMap()
    setupMapTheme(map)
    expect(map.container.classList.contains(DARK_CLASS)).toBe(true)
  })

  it("follows the OS scheme on the system theme", () => {
    const os = stubMatchMedia(true)
    const map = fakeMap()
    setupMapTheme(map)
    expect(map.container.classList.contains(DARK_CLASS)).toBe(true)
  })

  it("toggles the class when data-theme changes", async () => {
    stubMatchMedia(false)
    const map = fakeMap()
    setupMapTheme(map)
    expect(map.container.classList.contains(DARK_CLASS)).toBe(false)

    document.documentElement.setAttribute("data-theme", "dark")
    await flushObserver()
    expect(map.container.classList.contains(DARK_CLASS)).toBe(true)

    document.documentElement.setAttribute("data-theme", "light")
    await flushObserver()
    expect(map.container.classList.contains(DARK_CLASS)).toBe(false)
  })

  it("toggles the class when the OS scheme changes on the system theme", () => {
    const os = stubMatchMedia(false)
    const map = fakeMap()
    setupMapTheme(map)
    expect(map.container.classList.contains(DARK_CLASS)).toBe(false)

    os.setOSDark(true)
    expect(map.container.classList.contains(DARK_CLASS)).toBe(true)
  })

  it("ignores OS scheme changes when a theme is set explicitly", () => {
    const os = stubMatchMedia(false)
    document.documentElement.setAttribute("data-theme", "light")
    const map = fakeMap()
    setupMapTheme(map)
    os.setOSDark(true)
    expect(map.container.classList.contains(DARK_CLASS)).toBe(false)
  })

  it("cleans up the listeners", async () => {
    const os = stubMatchMedia(false)
    const map = fakeMap()
    const cleanup = setupMapTheme(map)
    expect(os.listenerCount()).toBe(1)

    cleanup()
    expect(os.listenerCount()).toBe(0)

    document.documentElement.setAttribute("data-theme", "dark")
    await flushObserver()
    expect(map.container.classList.contains(DARK_CLASS)).toBe(false)
  })
})
