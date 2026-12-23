/**
 * Tests for copy_text.js — copy buttons' text to the clipboard
 *
 * Run with: npm test (from assets/ directory)
 */
import { it, expect, vi, afterEach, beforeEach } from "vitest"
import { installCopyText } from "./copy_text.js"

let uninstall
let writeText

beforeEach(() => {
  writeText = vi.fn(() => Promise.resolve())
  Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true })
  document.body.innerHTML = `
    <div>
      <button data-copy-text="![a](attachment:Ab3dEf5GhJk)"><span>Copy inline link</span></button>
      <span data-copy-status></span>
    </div>
    <button id="other">Other</button>`
  uninstall = installCopyText(document)
})

afterEach(() => {
  uninstall?.()
  vi.useRealTimers()
  vi.restoreAllMocks()
  document.body.innerHTML = ""
})

const status = () => document.querySelector("[data-copy-status]").textContent

it("copies the button's text and says so", async () => {
  document.querySelector("[data-copy-text] span").click()

  expect(writeText).toHaveBeenCalledWith("![a](attachment:Ab3dEf5GhJk)")
  await vi.waitFor(() => expect(status()).toBe("Copied"))
})

it("clears the message after a few seconds", async () => {
  vi.useFakeTimers()
  document.querySelector("[data-copy-text]").click()
  await vi.advanceTimersByTimeAsync(0)
  expect(status()).toBe("Copied")

  vi.advanceTimersByTime(2999)
  expect(status()).toBe("Copied")
  vi.advanceTimersByTime(1)
  expect(status()).toBe("")
})

it("restarts the countdown when copying again", async () => {
  vi.useFakeTimers()
  const button = document.querySelector("[data-copy-text]")
  button.click()
  await vi.advanceTimersByTimeAsync(2000)
  button.click()

  await vi.advanceTimersByTimeAsync(2999)
  expect(status()).toBe("Copied")
  await vi.advanceTimersByTimeAsync(1)
  expect(status()).toBe("")
})

it("says when the copy fails", async () => {
  writeText.mockImplementation(() => Promise.reject(new Error("denied")))
  document.querySelector("[data-copy-text]").click()

  await vi.waitFor(() => expect(status()).toBe("Copy failed"))
})

it("says the copy failed when the clipboard API is missing", async () => {
  Object.defineProperty(navigator, "clipboard", { value: undefined, configurable: true })
  document.querySelector("[data-copy-text]").click()

  await vi.waitFor(() => expect(status()).toBe("Copy failed"))
})

it("ignores other clicks", () => {
  const errors = []
  const onError = (event) => {
    errors.push(event.error)
    event.preventDefault()
  }
  window.addEventListener("error", onError)

  document.getElementById("other").click()

  window.removeEventListener("error", onError)
  expect(writeText).not.toHaveBeenCalled()
  expect(errors).toEqual([])
})

it("still copies when the button has no status element", async () => {
  document.body.innerHTML = '<div><button data-copy-text="x">Copy</button></div>'
  document.querySelector("button").click()

  // Throwing here would surface as an unhandled rejection and fail the run.
  await writeText.mock.results[0].value
  await Promise.resolve()
  expect(writeText).toHaveBeenCalledWith("x")
})

it("stops listening once uninstalled", () => {
  uninstall()
  uninstall = null
  document.querySelector("[data-copy-text]").click()
  expect(writeText).not.toHaveBeenCalled()
})

it("reports in the page's language", async () => {
  document.body.dataset.i18n = JSON.stringify({ Copied: "Copié", "Copy failed": "Échec de la copie" })
  document.querySelector("[data-copy-text]").click()
  await vi.waitFor(() => expect(status()).toBe("Copié"))

  writeText.mockImplementation(() => Promise.reject(new Error("denied")))
  document.querySelector("[data-copy-text]").click()
  await vi.waitFor(() => expect(status()).toBe("Échec de la copie"))
  delete document.body.dataset.i18n
})
