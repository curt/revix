/**
 * Tests for focus_element.js — server-pushed focus moves
 *
 * Run with: npm test (from assets/ directory)
 */
import { it, expect, vi, afterEach } from "vitest"
import { installFocusElement } from "./focus_element.js"

let uninstall

afterEach(() => {
  uninstall?.()
  uninstall = null
  vi.useRealTimers()
  document.body.innerHTML = ""
})

function push(id) {
  window.dispatchEvent(new CustomEvent("phx:focus-element", { detail: { id } }))
}

it("focuses the pushed element after LiveView restores the submitter's focus", () => {
  vi.useFakeTimers()
  document.body.innerHTML = '<input id="target"><button>Save</button>'
  const submit = document.querySelector("button")
  uninstall = installFocusElement(document)

  push("target")
  submit.focus()
  vi.advanceTimersToNextFrame()

  expect(document.activeElement).toBe(document.getElementById("target"))
})

it("ignores an id that isn't on the page", () => {
  vi.useFakeTimers()
  document.body.innerHTML = "<button>Save</button>"
  const submit = document.querySelector("button")
  uninstall = installFocusElement(document)

  submit.focus()
  push("missing")
  vi.advanceTimersToNextFrame()

  expect(document.activeElement).toBe(submit)
})

it("stops listening once uninstalled", () => {
  vi.useFakeTimers()
  document.body.innerHTML = '<input id="target">'
  installFocusElement(document)()

  push("target")
  vi.advanceTimersToNextFrame()

  expect(document.activeElement).toBe(document.body)
})
