import { afterEach, beforeEach, describe, expect, it } from "vitest"
import {
  DARK_CLASS,
  DARK_FILTER_ID,
  DARK_MEDIA_QUERY,
  ensureDarkFilter,
  isDarkTheme,
  setupMapTheme,
} from "./map_theme.js"

// A fake window whose OS color scheme the test controls. `legacy` gives the
// MediaQueryList only addListener/removeListener, as in Safari before 14.
function fakeView(initialMatches, { legacy = false } = {}) {
  const state = { matches: initialMatches }
  const listeners = new Set()
  const add = (fn) => listeners.add(fn)
  const remove = (fn) => listeners.delete(fn)
  const subscription = legacy
    ? { addListener: add, removeListener: remove }
    : {
        addEventListener: (type, fn) => type === "change" && add(fn),
        removeEventListener: (type, fn) => type === "change" && remove(fn),
      }

  return {
    view: {
      MutationObserver: window.MutationObserver,
      matchMedia(query) {
        expect(query).toBe(DARK_MEDIA_QUERY)
        return {
          get matches() {
            return state.matches
          },
          ...subscription,
        }
      },
    },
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

const isMapDark = (map) => map.container.classList.contains(DARK_CLASS)

const flushObserver = () => new Promise((resolve) => setTimeout(resolve, 0))

beforeEach(() => {
  document.documentElement.removeAttribute("data-theme")
})

afterEach(() => {
  document.documentElement.removeAttribute("data-theme")
  document.body.innerHTML = ""
})

describe("ensureDarkFilter", () => {
  it("injects the SVG filter definition into the body, once", () => {
    expect(document.getElementById(DARK_FILTER_ID)).toBeNull()
    ensureDarkFilter(document)
    const filter = document.getElementById(DARK_FILTER_ID)
    expect(filter).not.toBeNull()
    expect(filter.tagName.toLowerCase()).toBe("filter")
    expect(filter.closest("svg").classList.contains("revix-svg-defs")).toBe(true)

    ensureDarkFilter(document)
    expect(document.querySelectorAll(`#${DARK_FILTER_ID}`).length).toBe(1)
  })
})

describe("isDarkTheme", () => {
  it("is dark when data-theme is dark, whatever the OS says", () => {
    const os = fakeView(false)
    document.documentElement.setAttribute("data-theme", "dark")
    expect(isDarkTheme(document, os.view)).toBe(true)
    os.setOSDark(true)
    expect(isDarkTheme(document, os.view)).toBe(true)
  })

  it("is light when data-theme is light, even when the OS is dark", () => {
    document.documentElement.setAttribute("data-theme", "light")
    expect(isDarkTheme(document, fakeView(true).view)).toBe(false)
  })

  it("follows the OS color scheme when no theme is set", () => {
    const os = fakeView(false)
    expect(isDarkTheme(document, os.view)).toBe(false)
    os.setOSDark(true)
    expect(isDarkTheme(document, os.view)).toBe(true)
  })
})

describe("setupMapTheme", () => {
  it("injects the dark filter definition", () => {
    const map = fakeMap()
    setupMapTheme(map, document, fakeView(false).view)
    expect(document.getElementById(DARK_FILTER_ID)).not.toBeNull()
  })

  it("leaves the map light when the theme is light", () => {
    const map = fakeMap()
    setupMapTheme(map, document, fakeView(false).view)
    expect(isMapDark(map)).toBe(false)
  })

  it("marks the map dark when the theme is dark", () => {
    document.documentElement.setAttribute("data-theme", "dark")
    const map = fakeMap()
    setupMapTheme(map, document, fakeView(false).view)
    expect(isMapDark(map)).toBe(true)
  })

  it("follows the OS scheme on the system theme", () => {
    const map = fakeMap()
    setupMapTheme(map, document, fakeView(true).view)
    expect(isMapDark(map)).toBe(true)
  })

  it("toggles the class when data-theme changes", async () => {
    const map = fakeMap()
    setupMapTheme(map, document, fakeView(false).view)
    expect(isMapDark(map)).toBe(false)

    document.documentElement.setAttribute("data-theme", "dark")
    await flushObserver()
    expect(isMapDark(map)).toBe(true)

    document.documentElement.setAttribute("data-theme", "light")
    await flushObserver()
    expect(isMapDark(map)).toBe(false)
  })

  it("toggles the class when the OS scheme changes on the system theme", () => {
    const os = fakeView(false)
    const map = fakeMap()
    setupMapTheme(map, document, os.view)
    expect(isMapDark(map)).toBe(false)

    os.setOSDark(true)
    expect(isMapDark(map)).toBe(true)
  })

  it("ignores OS scheme changes when a theme is set explicitly", () => {
    const os = fakeView(false)
    document.documentElement.setAttribute("data-theme", "light")
    const map = fakeMap()
    setupMapTheme(map, document, os.view)
    os.setOSDark(true)
    expect(isMapDark(map)).toBe(false)
  })

  it("cleans up the listeners", async () => {
    const os = fakeView(false)
    const map = fakeMap()
    const cleanup = setupMapTheme(map, document, os.view)
    expect(os.listenerCount()).toBe(1)

    cleanup()
    expect(os.listenerCount()).toBe(0)

    document.documentElement.setAttribute("data-theme", "dark")
    await flushObserver()
    expect(isMapDark(map)).toBe(false)
  })

  it("follows OS changes where MediaQueryList lacks addEventListener", () => {
    const os = fakeView(false, { legacy: true })
    const map = fakeMap()
    const cleanup = setupMapTheme(map, document, os.view)

    os.setOSDark(true)
    expect(isMapDark(map)).toBe(true)

    cleanup()
    expect(os.listenerCount()).toBe(0)
  })
})
