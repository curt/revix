import { afterEach, describe, it, expect } from "vitest"
import { buildPopupContent } from "./map_popup.js"

function feature(properties, coordinates = [-105.12345, 40.98765]) {
  return { properties, geometry: { type: "Point", coordinates } }
}

describe("buildPopupContent", () => {
  it("shows the name, coordinates, and a details link", () => {
    const el = buildPopupContent(feature({ name: "Cafe", url: "https://revix.example/places/1" }))

    expect(el.querySelector("strong").textContent).toBe("Cafe")
    expect(el.textContent).toContain("40.988, -105.123")
    const link = el.querySelector("a")
    expect(link.textContent).toBe("Details")
    expect(link.getAttribute("href")).toBe("https://revix.example/places/1")
  })

  it("uses the feature's own link text when it has one", () => {
    const el = buildPopupContent(feature({ name: "Lunch", url: "/traces/abc", link_text: "Mesa Loop" }))

    const link = el.querySelector("a")
    expect(link.textContent).toBe("Mesa Loop")
    expect(link.getAttribute("href")).toBe("/traces/abc")
  })

  it("falls back to Details for link text that isn't a non-empty string", () => {
    for (const link_text of ["", 5, null]) {
      expect(buildPopupContent(feature({ name: "X", url: "/p", link_text })).querySelector("a").textContent).toBe("Details")
    }
  })

  it("renders a hostile name as text, not markup", () => {
    const el = buildPopupContent(feature({ name: '<img src=x onerror="alert(1)">', url: "/p" }))

    expect(el.querySelector("img")).toBeNull()
    expect(el.querySelector("strong").textContent).toBe('<img src=x onerror="alert(1)">')
  })

  it("drops a link whose url is not http(s) or a local path", () => {
    const el = buildPopupContent(feature({ name: "Bad", url: "javascript:alert(1)" }))

    expect(el.querySelector("a")).toBeNull()
  })

  it("drops a protocol-relative link to another host", () => {
    const el = buildPopupContent(feature({ name: "Elsewhere", url: "//evil.example/x" }))

    expect(el.querySelector("a")).toBeNull()
  })

  it("keeps a local path link", () => {
    const el = buildPopupContent(feature({ name: "Local", url: "/places/1" }))

    expect(el.querySelector("a").getAttribute("href")).toBe("/places/1")
  })
})

describe("buildPopupContent in another language", () => {
  afterEach(() => {
    delete document.body.dataset.i18n
  })

  it("translates the default link text", () => {
    document.body.dataset.i18n = JSON.stringify({ Details: "Détails" })
    expect(buildPopupContent(feature({ name: "X", url: "/p" })).querySelector("a").textContent).toBe("Détails")
  })
})
