import { afterEach, describe, expect, it } from "vitest"
import { t } from "./i18n.js"

afterEach(() => {
  delete document.body.dataset.i18n
})

describe("t", () => {
  it("returns the translation from the body's catalog", () => {
    document.body.dataset.i18n = JSON.stringify({ Details: "Détails" })
    expect(t("Details")).toBe("Détails")
  })

  it("falls back to the English key without a catalog", () => {
    expect(t("Details")).toBe("Details")
  })

  it("falls back to the key when the catalog lacks it or is empty", () => {
    document.body.dataset.i18n = JSON.stringify({ Details: "" })
    expect(t("Details")).toBe("Details")
    expect(t("Time")).toBe("Time")
  })

  it("falls back to the key when the catalog is not JSON", () => {
    document.body.dataset.i18n = "{oops"
    expect(t("Details")).toBe("Details")
  })

  it("fills %{name} bindings, leaving unknown ones as written", () => {
    document.body.dataset.i18n = JSON.stringify({ "Located (±%{meters}m)": "Localisé (±%{meters} m)" })
    expect(t("Located (±%{meters}m)", { meters: 0 })).toBe("Localisé (±0 m)")
    expect(t("Error: %{message} %{other}", { message: "x" })).toBe("Error: x %{other}")
  })
})
