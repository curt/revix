/**
 * Tests for password_reveal.js — Show password toggles
 *
 * Run with: npm test (from assets/ directory)
 */
import { it, expect, afterEach } from "vitest"
import { installPasswordReveal } from "./password_reveal.js"

let uninstall

afterEach(() => {
  uninstall?.()
  uninstall = null
  document.body.innerHTML = ""
})

function page() {
  document.body.innerHTML = `
    <form id="f">
      <input id="pw" type="password">
      <button type="button" data-password-reveal aria-controls="pw">
        <span class="icon hero-eye" data-password-reveal-icon></span>
        <span data-password-reveal-label>Show password</span>
      </button>
    </form>
  `
  uninstall = installPasswordReveal(document)
  return {
    form: document.getElementById("f"),
    input: document.getElementById("pw"),
    button: document.querySelector("[data-password-reveal]")
  }
}

function label() {
  return document.querySelector("[data-password-reveal-label]").textContent
}

function icon() {
  return document.querySelector("[data-password-reveal-icon]").classList
}

it("shows and hides the password", () => {
  const { input, button } = page()

  button.click()
  expect(input.type).toBe("text")
  expect(label()).toBe("Hide password")
  expect([...icon()]).toEqual(expect.arrayContaining(["hero-eye-slash"]))
  expect(icon().contains("hero-eye")).toBe(false)

  button.click()
  expect(input.type).toBe("password")
  expect(label()).toBe("Show password")
  expect(icon().contains("hero-eye")).toBe(true)
  expect(icon().contains("hero-eye-slash")).toBe(false)
})

it("works when the click lands on the button's icon", () => {
  const { input } = page()

  document.querySelector(".icon").dispatchEvent(new MouseEvent("click", { bubbles: true }))

  expect(input.type).toBe("text")
})

it("hides the password again when the form is submitted", () => {
  const { form, input, button } = page()
  button.click()

  form.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }))

  expect(input.type).toBe("password")
  expect(label()).toBe("Show password")
})

it("ignores a toggle whose input is missing, and clicks elsewhere", () => {
  const { input, button } = page()
  button.setAttribute("aria-controls", "nope")

  const errors = []
  const onError = event => {
    errors.push(event.error)
    event.preventDefault()
  }
  window.addEventListener("error", onError)
  button.click()
  document.body.click()
  window.removeEventListener("error", onError)

  expect(errors).toEqual([])
  expect(input.type).toBe("password")
  expect(label()).toBe("Show password")
})

it("hides the password even if the form's own handler stops the submit event", () => {
  const { form, input, button } = page()
  form.addEventListener("submit", event => event.stopPropagation())
  button.click()

  form.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }))

  expect(input.type).toBe("password")
})

it("submits a form whose toggle has no input", () => {
  const { form, button } = page()
  button.setAttribute("aria-controls", "nope")

  const errors = []
  const onError = event => {
    errors.push(event.error)
    event.preventDefault()
  }
  window.addEventListener("error", onError)
  form.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }))
  window.removeEventListener("error", onError)

  expect(errors).toEqual([])
})

it("leaves submits alone once uninstalled", () => {
  const { form, input, button } = page()
  button.click()
  uninstall()
  uninstall = null

  form.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }))

  expect(input.type).toBe("text")
})

it("stops handling clicks once uninstalled", () => {
  const { input, button } = page()
  uninstall()
  uninstall = null

  button.click()

  expect(input.type).toBe("password")
})

it("labels the toggle in the page's language", () => {
  document.body.dataset.i18n = JSON.stringify({ "Hide password": "Masquer le mot de passe", "Show password": "Afficher le mot de passe" })
  const { button } = page()

  button.click()
  expect(label()).toBe("Masquer le mot de passe")
  button.click()
  expect(label()).toBe("Afficher le mot de passe")
  delete document.body.dataset.i18n
})
