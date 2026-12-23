/**
 * Tests for reply_dialog.js — ReplyDialog LiveView hook
 *
 * Run with: npm test (from assets/ directory)
 */
import { describe, it, expect, vi, afterEach } from "vitest"
import { createReplyDialogHook } from "./reply_dialog.js"

// jsdom has no HTMLDialogElement.showModal, so each dialog gets a stub.
function setup({ text = "", returnFocus = "reply-to-entry" } = {}) {
  const trigger = document.createElement("button")
  trigger.id = "reply-to-entry"
  document.body.appendChild(trigger)

  const el = document.createElement("dialog")
  if (returnFocus) el.dataset.returnFocus = returnFocus
  el.innerHTML = `
    <button type="button" data-dialog-close>Close</button>
    <textarea data-dialog-initial-focus></textarea>
  `
  el.querySelector("textarea").value = text
  // Browsers leave the cursor at the start of server-rendered text.
  el.querySelector("textarea").setSelectionRange(0, 0)
  el.showModal = vi.fn(() => el.setAttribute("open", ""))
  document.body.appendChild(el)

  const hook = createReplyDialogHook()
  hook.el = el
  hook.mounted()

  return {
    hook,
    el,
    trigger,
    close: el.querySelector("[data-dialog-close]"),
    textarea: el.querySelector("textarea")
  }
}

afterEach(() => {
  vi.restoreAllMocks()
  document.body.innerHTML = ""
})

describe("ReplyDialog hook", () => {
  it("opens the dialog as a modal", () => {
    const { el } = setup()
    expect(el.showModal).toHaveBeenCalledTimes(1)
  })

  it("focuses the text box", () => {
    const { textarea } = setup()
    expect(document.activeElement).toBe(textarea)
  })

  it("puts the cursor after existing text, for an edit", () => {
    const { textarea } = setup({ text: "Already here" })
    expect(textarea.selectionStart).toBe("Already here".length)
    expect(textarea.selectionEnd).toBe("Already here".length)
  })

  // daisyUI fades the modal in from visibility:hidden, and a hidden element
  // refuses focus, so the hook tries again as transitions end.
  it("focuses the text box once the fade-in transition ends", () => {
    const realFocus = HTMLElement.prototype.focus
    let fading = true
    vi.spyOn(HTMLElement.prototype, "focus").mockImplementation(function (...args) {
      if (fading && this.matches("[data-dialog-initial-focus]")) return
      return realFocus.apply(this, args)
    })

    const { el, textarea } = setup()
    expect(document.activeElement).not.toBe(textarea)

    el.dispatchEvent(new Event("transitionend"))
    expect(document.activeElement).not.toBe(textarea)

    fading = false
    el.dispatchEvent(new Event("transitionend"))
    expect(document.activeElement).toBe(textarea)
  })

  it("stops pulling focus back once it is inside the dialog", () => {
    const { el, close, textarea } = setup()
    expect(document.activeElement).toBe(textarea)

    close.focus()
    el.dispatchEvent(new Event("transitionend"))

    expect(document.activeElement).toBe(close)
  })

  it("does not pull focus back if the person moved within the dialog while it faded in", () => {
    const realFocus = HTMLElement.prototype.focus
    let fading = true
    vi.spyOn(HTMLElement.prototype, "focus").mockImplementation(function (...args) {
      if (fading && this.matches("[data-dialog-initial-focus]")) return
      return realFocus.apply(this, args)
    })
    const { el, close } = setup()
    close.focus()

    fading = false
    el.dispatchEvent(new Event("transitionend"))

    expect(document.activeElement).toBe(close)
  })

  it("stops steering focus once the text box has had it", () => {
    const { el, textarea } = setup()
    textarea.blur()

    el.dispatchEvent(new Event("transitionend"))

    expect(document.activeElement).toBe(document.body)
  })

  it("turns Escape into a click on Close, so the server closes it", () => {
    const { el, close } = setup()
    const clicked = vi.fn()
    close.addEventListener("click", clicked)

    const cancel = new Event("cancel", { cancelable: true })
    el.dispatchEvent(cancel)

    expect(cancel.defaultPrevented).toBe(true)
    expect(clicked).toHaveBeenCalledTimes(1)
  })

  it("returns focus to the button that opened it when it goes away", () => {
    const { hook, trigger } = setup()
    hook.destroyed()
    expect(document.activeElement).toBe(trigger)
  })

  it("does nothing on the way out when that button is gone", () => {
    const { hook, trigger, textarea } = setup()
    trigger.remove()
    expect(() => hook.destroyed()).not.toThrow()
    expect(document.activeElement).toBe(textarea)
  })

  it("does nothing on the way out when no button was named", () => {
    const { hook, textarea } = setup({ returnFocus: null })
    expect(() => hook.destroyed()).not.toThrow()
    expect(document.activeElement).toBe(textarea)
  })
})
