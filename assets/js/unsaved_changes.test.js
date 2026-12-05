/**
 * Tests for unsaved_changes.js — UnsavedChanges LiveView hook
 *
 * Run with: npm test (from assets/ directory)
 */
import { describe, it, expect, vi, afterEach } from "vitest"
import { createUnsavedChangesHook } from "./unsaved_changes.js"

function buildForm({ dirty } = {}) {
  document.body.innerHTML = `
    <form id="f">
      <input id="name" name="name">
    </form>
    <a id="away" href="/elsewhere" data-phx-link="redirect">Away</a>
    <a id="plain" href="/plain">Plain</a>
  `
  const form = document.getElementById("f")
  if (dirty !== undefined) form.dataset.dirty = dirty
  return form
}

function mountHook(el) {
  const hook = createUnsavedChangesHook()
  hook.el = el
  hook.mounted()
  return hook
}

function unload() {
  const event = new Event("beforeunload", { cancelable: true })
  window.dispatchEvent(event)
  return event
}

function type(el) {
  el.dispatchEvent(new Event("input", { bubbles: true }))
}

function clickAway(id = "away") {
  const event = new MouseEvent("click", { bubbles: true, cancelable: true })
  document.getElementById(id).dispatchEvent(event)
  return event
}

describe("UnsavedChanges hook", () => {
  let hook

  afterEach(() => {
    hook?.destroyed()
    hook = null
    vi.restoreAllMocks()
    document.body.innerHTML = ""
  })

  it("lets the page unload when nothing was typed", () => {
    hook = mountHook(buildForm())
    expect(unload().defaultPrevented).toBe(false)
  })

  it("asks before unloading after typing", () => {
    hook = mountHook(buildForm())
    type(document.getElementById("name"))
    expect(unload().defaultPrevented).toBe(true)
  })

  it("stops asking once the form is submitted", () => {
    const form = buildForm()
    hook = mountHook(form)
    type(document.getElementById("name"))
    form.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }))
    expect(unload().defaultPrevented).toBe(false)
  })

  it("asks again when typing resumes after a submit", () => {
    const form = buildForm()
    hook = mountHook(form)
    form.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }))
    type(document.getElementById("name"))
    expect(unload().defaultPrevented).toBe(true)
  })

  it("follows the server's data-dirty when present", () => {
    const form = buildForm({ dirty: "true" })
    hook = mountHook(form)
    expect(unload().defaultPrevented).toBe(true)

    // Undoing the edits clears the server flag, even though input happened.
    type(document.getElementById("name"))
    form.dataset.dirty = "false"
    expect(unload().defaultPrevented).toBe(false)
  })

  it("treats data-dirty=false as clean on mount", () => {
    hook = mountHook(buildForm({ dirty: "false" }))
    expect(unload().defaultPrevented).toBe(false)
  })

  it("confirms before following a LiveView link with unsaved changes", () => {
    hook = mountHook(buildForm())
    type(document.getElementById("name"))
    const confirm = vi.spyOn(window, "confirm").mockReturnValue(false)

    expect(clickAway().defaultPrevented).toBe(true)
    expect(confirm).toHaveBeenCalledOnce()
  })

  it("keeps a cancelled click away from LiveView's own link handling", () => {
    hook = mountHook(buildForm())
    type(document.getElementById("name"))
    vi.spyOn(window, "confirm").mockReturnValue(false)
    const liveViewNav = vi.fn()
    window.addEventListener("click", liveViewNav)

    clickAway()
    window.removeEventListener("click", liveViewNav)
    expect(liveViewNav).not.toHaveBeenCalled()
  })

  it("stops tracking input once destroyed", () => {
    const form = buildForm()
    hook = mountHook(form)
    hook.destroyed()
    type(document.getElementById("name"))

    expect(hook.dirty()).toBe(false)
    hook = null
  })

  it("follows the link when the person confirms", () => {
    hook = mountHook(buildForm())
    type(document.getElementById("name"))
    vi.spyOn(window, "confirm").mockReturnValue(true)

    expect(clickAway().defaultPrevented).toBe(false)
  })

  it("doesn't confirm LiveView links when clean", () => {
    hook = mountHook(buildForm())
    const confirm = vi.spyOn(window, "confirm")

    expect(clickAway().defaultPrevented).toBe(false)
    expect(confirm).not.toHaveBeenCalled()
  })

  it("leaves plain links to the beforeunload prompt", () => {
    hook = mountHook(buildForm())
    type(document.getElementById("name"))
    const confirm = vi.spyOn(window, "confirm")

    clickAway("plain")
    expect(confirm).not.toHaveBeenCalled()
  })

  it("removes its listeners when destroyed", () => {
    hook = mountHook(buildForm())
    type(document.getElementById("name"))
    const confirm = vi.spyOn(window, "confirm").mockReturnValue(false)
    hook.destroyed()
    hook = null

    expect(unload().defaultPrevented).toBe(false)
    expect(clickAway().defaultPrevented).toBe(false)
    expect(confirm).not.toHaveBeenCalled()
  })
})
