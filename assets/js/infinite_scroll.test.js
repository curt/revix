/**
 * Tests for infinite_scroll.js — InfiniteScroll LiveView hook
 *
 * Run with: npm test (from assets/ directory)
 */
import { describe, it, expect, vi, beforeEach, afterEach } from "vitest"
import { createInfiniteScrollHook } from "./infinite_scroll.js"

// jsdom does not implement IntersectionObserver, so stub a minimal
// controllable version: capture the callback and expose a way to fire it.
let observedElements
let lastCallback
let lastOptions

class FakeIntersectionObserver {
  constructor(callback, options) {
    lastCallback = callback
    lastOptions = options
    this.observed = []
  }
  observe(el) {
    this.observed.push(el)
    observedElements.push(el)
  }
  disconnect() {
    this.disconnected = true
  }
}

function mountHook(el, { autoReply = false } = {}) {
  const hook = createInfiniteScrollHook()
  hook.el = el
  hook.pushEvent = vi.fn((event, payload, callback) => {
    if (autoReply) callback?.()
  })
  hook.mounted()
  return hook
}

describe("InfiniteScroll hook", () => {
  beforeEach(() => {
    observedElements = []
    vi.stubGlobal("IntersectionObserver", FakeIntersectionObserver)
  })

  afterEach(() => {
    vi.unstubAllGlobals()
    document.body.innerHTML = ""
  })

  it("observes its element on mount", () => {
    const el = document.createElement("div")
    document.body.appendChild(el)
    mountHook(el)

    expect(observedElements).toContain(el)
  })

  it("starts loading 200px before the sentinel is visible", () => {
    mountHook(document.createElement("div"))

    expect(lastOptions).toEqual({ rootMargin: "200px" })
  })

  it("pushes load_more when the sentinel intersects", () => {
    const el = document.createElement("div")
    document.body.appendChild(el)
    const hook = mountHook(el)

    lastCallback([{ isIntersecting: true }])

    expect(hook.pushEvent).toHaveBeenCalledOnce()
    expect(hook.pushEvent.mock.calls[0][0]).toBe("load_more")
    expect(hook.pushEvent.mock.calls[0][1]).toEqual({})
  })

  it("does not push load_more when not intersecting", () => {
    const el = document.createElement("div")
    document.body.appendChild(el)
    const hook = mountHook(el)

    lastCallback([{ isIntersecting: false }])

    expect(hook.pushEvent).not.toHaveBeenCalled()
  })

  it("allows load_more again after the server replies to the previous push", () => {
    const el = document.createElement("div")
    document.body.appendChild(el)
    const hook = mountHook(el, { autoReply: true })

    lastCallback([{ isIntersecting: true }])
    lastCallback([{ isIntersecting: true }])

    expect(hook.pushEvent).toHaveBeenCalledTimes(2)
  })

  it("does not allow load_more again before the server has replied", () => {
    const el = document.createElement("div")
    document.body.appendChild(el)
    const hook = mountHook(el, { autoReply: false })

    lastCallback([{ isIntersecting: true }])
    lastCallback([{ isIntersecting: true }])

    expect(hook.pushEvent).toHaveBeenCalledTimes(1)
  })

  it("disconnects the observer on destroyed()", () => {
    const el = document.createElement("div")
    document.body.appendChild(el)
    const hook = mountHook(el)

    hook.destroyed()

    expect(hook.observer.disconnected).toBe(true)
  })

  describe("with a Load more button and status", () => {
    function sentinel() {
      document.body.innerHTML = `
        <div id="activity-feed-sentinel">
          <button type="button" id="load-more">Load more</button>
          <span id="activity-feed-status" role="status"></span>
        </div>
      `
      return document.getElementById("activity-feed-sentinel")
    }

    const status = () => document.getElementById("activity-feed-status").textContent

    it("loads the next page when the button is clicked", () => {
      const hook = mountHook(sentinel())

      document.getElementById("load-more").click()

      expect(hook.pushEvent).toHaveBeenCalledOnce()
      expect(hook.pushEvent.mock.calls[0][0]).toBe("load_more")
    })

    it("says it's loading until the server replies", () => {
      const hook = mountHook(sentinel())

      lastCallback([{ isIntersecting: true }])
      expect(status()).toBe("Loading more…")

      hook.pushEvent.mock.calls[0][2]()
      expect(status()).toBe("")
    })

    it("says it's loading in the page's language", () => {
      document.body.dataset.i18n = JSON.stringify({ "Loading more…": "Chargement…" })
      mountHook(sentinel())

      lastCallback([{ isIntersecting: true }])
      expect(status()).toBe("Chargement…")
      delete document.body.dataset.i18n
    })

    it("shares the in-flight guard between scrolling and clicking", () => {
      const hook = mountHook(sentinel())

      lastCallback([{ isIntersecting: true }])
      document.getElementById("load-more").click()

      expect(hook.pushEvent).toHaveBeenCalledOnce()
    })

    function lastPage(hook) {
      // The server removes the sentinel and renders the end message.
      document.body.insertAdjacentHTML(
        "beforeend",
        '<p id="activity-feed-end" tabindex="-1">That\'s everything.</p>'
      )
      hook.el.remove()
      hook.destroyed()
    }

    it("moves focus to the end message when the focused button goes away", () => {
      const hook = mountHook(sentinel())
      const button = document.getElementById("load-more")
      button.focus()
      button.click()

      lastPage(hook)

      expect(document.activeElement).toBe(document.getElementById("activity-feed-end"))
    })

    it("leaves focus alone when the person moved on while it loaded", () => {
      const hook = mountHook(sentinel())
      const button = document.getElementById("load-more")
      button.focus()
      button.click()
      document.body.insertAdjacentHTML("beforeend", '<a id="elsewhere" href="#">x</a>')
      document.getElementById("elsewhere").focus()

      lastPage(hook)

      expect(document.activeElement.id).toBe("elsewhere")
    })

    it("leaves focus alone when scrolling loaded the last page", () => {
      const hook = mountHook(sentinel())
      lastCallback([{ isIntersecting: true }])
      lastPage(hook)

      expect(document.activeElement).toBe(document.body)
    })

    it("stops listening to the button on destroyed()", () => {
      const hook = mountHook(sentinel())
      hook.destroyed()

      document.getElementById("load-more").click()

      expect(hook.pushEvent).not.toHaveBeenCalled()
    })
  })
})
