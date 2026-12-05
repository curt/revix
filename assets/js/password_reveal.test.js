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
      <button type="button" data-password-reveal aria-controls="pw" aria-pressed="false">
        <span class="icon"></span> Show password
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

it("shows and hides the password", () => {
  const { input, button } = page()

  button.click()
  expect(input.type).toBe("text")
  expect(button.getAttribute("aria-pressed")).toBe("true")

  button.click()
  expect(input.type).toBe("password")
  expect(button.getAttribute("aria-pressed")).toBe("false")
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
  expect(button.getAttribute("aria-pressed")).toBe("false")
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
  expect(button.getAttribute("aria-pressed")).toBe("false")
})

it("stops handling clicks once uninstalled", () => {
  const { input, button } = page()
  uninstall()
  uninstall = null

  button.click()

  expect(input.type).toBe("password")
})
