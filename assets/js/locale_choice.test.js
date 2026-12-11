import { afterEach, expect, it } from "vitest"
import { installLocaleChoice } from "./locale_choice.js"

let uninstall

afterEach(() => {
  uninstall?.()
  uninstall = null
  document.cookie = "locale=; path=/; max-age=0"
  document.body.innerHTML = ""
})

function page() {
  document.body.innerHTML = `
    <a href="#" data-locale-choice="fr"><span>Français</span></a>
    <a href="#" id="other">Elsewhere</a>
  `
  uninstall = installLocaleChoice(document)
}

it("saves the chosen language in a cookie for the whole site", () => {
  page()
  document.querySelector("[data-locale-choice] span").click()
  expect(document.cookie).toContain("locale=fr")
})

it("keeps the choice for a year on every path", () => {
  const written = []
  const doc = {
    addEventListener: (...args) => document.addEventListener(...args),
    removeEventListener: (...args) => document.removeEventListener(...args),
    set cookie(value) {
      written.push(value)
    }
  }
  document.body.innerHTML = `<a href="#" data-locale-choice="fr">Français</a>`
  uninstall = installLocaleChoice(doc)

  document.querySelector("[data-locale-choice]").click()

  expect(written).toEqual(["locale=fr; path=/; max-age=31536000; SameSite=Lax"])
})

it("ignores other clicks", () => {
  page()
  document.getElementById("other").click()
  expect(document.cookie).not.toContain("locale=")
})

it("stops saving once uninstalled", () => {
  page()
  uninstall()
  document.querySelector("[data-locale-choice]").click()
  expect(document.cookie).not.toContain("locale=")
})
