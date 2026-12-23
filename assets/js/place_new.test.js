import { afterEach, describe, expect, it, vi } from "vitest"
import { createPlaceNewHook } from "./place_new.js"

function mountHook() {
  document.body.innerHTML = `
    <div id="hook">
      <button type="button" id="locate-btn">Locate me</button>
      <span id="locate-status"></span>
    </div>
  `
  const hook = createPlaceNewHook()
  hook.el = document.getElementById("hook")
  hook.pushEvent = vi.fn()
  hook.mounted()
  return hook
}

const status = () => document.getElementById("locate-status").textContent
const button = () => document.getElementById("locate-btn")

function stubGeolocation(value) {
  Object.defineProperty(navigator, "geolocation", { value, configurable: true })
}

describe("PlaceNew hook", () => {
  afterEach(() => {
    delete document.body.dataset.i18n
    document.body.innerHTML = ""
  })

  it("pushes the position and reports its accuracy", () => {
    stubGeolocation({
      getCurrentPosition: (success) => success({ coords: { latitude: 40, longitude: -105, accuracy: 7.6 } })
    })
    const hook = mountHook()

    button().click()

    expect(hook.pushEvent).toHaveBeenCalledWith("locate", { lat: 40, lon: -105, accuracy: 7.6 })
    expect(status()).toBe("Located (±8m)")
    expect(button().disabled).toBe(true)
  })

  it("says it is locating until the browser answers", () => {
    stubGeolocation({ getCurrentPosition: vi.fn() })
    mountHook()

    button().click()

    expect(status()).toBe("Locating...")
  })

  it("shows the error and re-enables the button when locating fails", () => {
    stubGeolocation({ getCurrentPosition: (_success, failure) => failure({ message: "denied" }) })
    mountHook()

    button().click()

    expect(status()).toBe("Error: denied")
    expect(button().disabled).toBe(false)
  })

  it("says so when the browser has no geolocation", () => {
    stubGeolocation(undefined)
    mountHook()

    button().click()

    expect(status()).toBe("Geolocation not supported")
  })

  it("reports in the page's language", () => {
    document.body.dataset.i18n = JSON.stringify({
      "Located (±%{meters}m)": "Localisé (±%{meters} m)",
      "Error: %{message}": "Erreur : %{message}",
      "Geolocation not supported": "Géolocalisation indisponible"
    })
    stubGeolocation({
      getCurrentPosition: (success) => success({ coords: { latitude: 40, longitude: -105, accuracy: 3 } })
    })
    mountHook()
    button().click()
    expect(status()).toBe("Localisé (±3 m)")

    stubGeolocation({ getCurrentPosition: (_success, failure) => failure({ message: "x" }) })
    mountHook()
    button().click()
    expect(status()).toBe("Erreur : x")

    stubGeolocation(undefined)
    mountHook()
    button().click()
    expect(status()).toBe("Géolocalisation indisponible")
  })

  it("asks for a precise position, for up to 15 seconds", () => {
    const getCurrentPosition = vi.fn()
    stubGeolocation({ getCurrentPosition })
    mountHook()

    button().click()

    expect(getCurrentPosition.mock.calls[0][2]).toEqual({ enableHighAccuracy: true, timeout: 15000 })
  })

  it("re-enables the button after an update", () => {
    stubGeolocation({ getCurrentPosition: vi.fn() })
    const hook = mountHook()
    button().click()

    hook.updated()

    expect(button().disabled).toBe(false)
  })
})
