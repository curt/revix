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
      <input id="search" name="companion_query" data-unsaved-ignore>
    </form>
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

function type(id = "name") {
  document.getElementById(id).dispatchEvent(new Event("input", { bubbles: true }))
}

function submit(form) {
  form.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }))
}

// LiveView 1.2 dispatches this, cancelable, before live navigation (links,
// back and forward). It already skips modifier and new-tab clicks.
function navigate({ patch = false } = {}) {
  const event = new CustomEvent("phx:before-navigate", {
    cancelable: true,
    detail: { href: "/elsewhere", patch, pop: false, direction: "forward" }
  })
  window.dispatchEvent(event)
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
    type()
    expect(unload().defaultPrevented).toBe(true)
  })

  it("ignores typing in search boxes that aren't saved", () => {
    hook = mountHook(buildForm())
    type("search")
    expect(unload().defaultPrevented).toBe(false)
  })

  // A save redirects, and LiveView destroys the hook before it navigates, so
  // a submit that leaves the form on the page saved nothing: a cancelled
  // publish confirmation or a validation error.
  it("keeps asking after a submit that leaves the form on the page", () => {
    const form = buildForm()
    hook = mountHook(form)
    type()
    submit(form)
    expect(unload().defaultPrevented).toBe(true)
  })

  it("keeps asking after a submit on an edit page with pending edits", () => {
    const form = buildForm({ dirty: "true" })
    hook = mountHook(form)
    submit(form)
    expect(unload().defaultPrevented).toBe(true)
  })

  it("follows the server's data-dirty when present", () => {
    const form = buildForm({ dirty: "true" })
    hook = mountHook(form)
    expect(unload().defaultPrevented).toBe(true)

    // Undoing the edits clears the server flag, even though input happened.
    type()
    form.dataset.dirty = "false"
    expect(unload().defaultPrevented).toBe(false)
  })

  it("treats data-dirty=false as clean on mount", () => {
    hook = mountHook(buildForm({ dirty: "false" }))
    expect(unload().defaultPrevented).toBe(false)
  })

  it("confirms before live navigation with unsaved changes", () => {
    hook = mountHook(buildForm())
    type()
    const confirm = vi.spyOn(window, "confirm").mockReturnValue(false)

    expect(navigate().defaultPrevented).toBe(true)
    expect(confirm).toHaveBeenCalledOnce()
    expect(unload().defaultPrevented).toBe(true)
  })

  it("navigates without a second prompt when the person confirms", () => {
    hook = mountHook(buildForm())
    type()
    vi.spyOn(window, "confirm").mockReturnValue(true)

    expect(navigate().defaultPrevented).toBe(false)
    // A navigation that ends in a full page load mustn't ask again.
    expect(unload().defaultPrevented).toBe(false)
  })

  it("doesn't confirm live navigation when clean", () => {
    hook = mountHook(buildForm())
    const confirm = vi.spyOn(window, "confirm")

    expect(navigate().defaultPrevented).toBe(false)
    expect(confirm).not.toHaveBeenCalled()
  })

  it("doesn't confirm a patch, which keeps the form on the page", () => {
    hook = mountHook(buildForm())
    type()
    const confirm = vi.spyOn(window, "confirm")

    expect(navigate({ patch: true }).defaultPrevented).toBe(false)
    expect(confirm).not.toHaveBeenCalled()
  })

  it("removes its listeners when destroyed", () => {
    hook = mountHook(buildForm())
    type()
    const confirm = vi.spyOn(window, "confirm").mockReturnValue(false)
    hook.destroyed()

    expect(unload().defaultPrevented).toBe(false)
    expect(navigate().defaultPrevented).toBe(false)
    expect(confirm).not.toHaveBeenCalled()
    hook = null
  })

  it("stops tracking input once destroyed", () => {
    hook = mountHook(buildForm())
    hook.destroyed()
    type()

    expect(hook.dirty()).toBe(false)
    hook = null
  })
})

describe("UnsavedChanges hook in another language", () => {
  afterEach(() => {
    delete document.body.dataset.i18n
    vi.restoreAllMocks()
    document.body.innerHTML = ""
  })

  it("asks in the page's language", () => {
    document.body.dataset.i18n = JSON.stringify({ "You have unsaved changes. Leave this page?": "Quitter ?" })
    const hook = mountHook(buildForm())
    type()
    const confirm = vi.spyOn(window, "confirm").mockReturnValue(false)

    navigate()
    expect(confirm).toHaveBeenCalledWith("Quitter ?")
    hook.destroyed()
  })
})
