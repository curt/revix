/**
 * Tests for flash_close.js — dismissing flash toasts
 *
 * Run with: npm test (from assets/ directory)
 */
import { it, expect, afterEach } from "vitest"
import { installFlashClose } from "./flash_close.js"

let uninstall

afterEach(() => {
  uninstall?.()
  uninstall = null
  document.body.innerHTML = ""
})

function addFlash() {
  document.body.insertAdjacentHTML(
    "beforeend",
    '<div id="flash-info" role="alert" data-flash><p>Saved.</p><button aria-label="close">x</button></div>'
  )
  return document.getElementById("flash-info")
}

it("hides a flash that appeared after the page loaded", () => {
  uninstall = installFlashClose(document)
  const flash = addFlash()

  flash.querySelector("button").click()

  expect(flash.hidden).toBe(true)
})

it("leaves other alerts alone", () => {
  uninstall = installFlashClose(document)
  document.body.innerHTML = '<div role="alert" id="other"><button>x</button></div>'

  document.querySelector("#other button").click()

  expect(document.getElementById("other").hidden).toBe(false)
})

it("stops once uninstalled", () => {
  installFlashClose(document)()
  const flash = addFlash()

  flash.click()

  expect(flash.hidden).toBe(false)
})
