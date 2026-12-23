import { afterEach, beforeEach, describe, expect, it } from "vitest"
import { installSiteNavigation } from "./site_navigation.js"

let menu
let button
let link
let cleanup

beforeEach(() => {
  document.body.innerHTML = `
    <nav>
      <button aria-controls="site-menu" aria-expanded="false">Menu</button>
      <ul id="site-menu" hidden><li><a href="/posts">Posts</a></li></ul>
    </nav>
    <details id="theme-menu" open>
      <summary>Theme</summary>
      <button data-phx-theme="system" aria-pressed="true">System</button>
      <button data-phx-theme="light" aria-pressed="false">Light</button>
      <button data-phx-theme="dark" aria-pressed="false">Dark</button>
    </details>
  `
  menu = document.getElementById("site-menu")
  button = document.querySelector("[aria-controls=site-menu]")
  link = menu.querySelector("a")
})

afterEach(() => {
  cleanup?.()
  cleanup = undefined
  document.body.innerHTML = ""
  document.documentElement.removeAttribute("data-theme")
  localStorage.clear()
})

async function install() {
  cleanup = installSiteNavigation(document)
}

function escape(target) {
  const event = new KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true })
  target.dispatchEvent(event)
  return event
}

function otherTabSets(key, newValue) {
  window.dispatchEvent(new StorageEvent("storage", { key, newValue }))
}

function uncaughtErrors(action) {
  const errors = []
  const onError = event => {
    errors.push(event.error)
    event.preventDefault()
  }
  window.addEventListener("error", onError)
  action()
  window.removeEventListener("error", onError)
  return errors
}

const selectedTheme = () => document.querySelector("[data-phx-theme][aria-pressed=true]").dataset.phxTheme

describe("site navigation", () => {
  it("closes on a click outside, but not inside, the menu", async () => {
    await install()
    button.click()
    menu.querySelector("li").click()
    expect(menu.hidden).toBe(false)

    document.body.click()
    expect(menu.hidden).toBe(true)
    expect(button.getAttribute("aria-expanded")).toBe("false")
  })

  it("closes on a second click of the button", async () => {
    await install()
    button.click()
    button.click()
    expect(menu.hidden).toBe(true)
  })

  it("closes on Escape from the button, and claims the key", async () => {
    await install()
    button.click()
    expect(escape(button).defaultPrevented).toBe(true)
    expect(menu.hidden).toBe(true)
  })

  it("leaves Escape alone when the menu is closed, or focus is elsewhere", async () => {
    await install()
    expect(escape(button).defaultPrevented).toBe(false)

    button.click()
    expect(escape(document.querySelector("summary")).defaultPrevented).toBe(false)
    expect(menu.hidden).toBe(false)
  })

  it("ignores other keys, and an Escape something else handled", async () => {
    await install()
    button.click()
    link.dispatchEvent(new KeyboardEvent("keydown", { key: "a", bubbles: true }))
    expect(menu.hidden).toBe(false)

    link.addEventListener("keydown", event => event.preventDefault())
    escape(link)
    expect(menu.hidden).toBe(false)
  })

  it("does nothing on a page without the menu", async () => {
    await install()
    document.querySelector("nav").remove()
    expect(uncaughtErrors(() => {
      document.body.click()
      escape(document.body)
    })).toEqual([])
  })

  it("does nothing when only the button is on the page", async () => {
    await install()
    menu.remove()
    expect(uncaughtErrors(() => {
      button.click()
      escape(button)
    })).toEqual([])
  })

  it("forgets the stored theme when the system theme is chosen", async () => {
    await install()
    document.querySelector("[data-phx-theme=dark]").click()
    document.querySelector("[data-phx-theme=system]").click()
    expect(localStorage.getItem("phx:theme")).toBeNull()
  })

  it("keeps the theme on clicks elsewhere", async () => {
    await install()
    document.querySelector("[data-phx-theme=dark]").click()
    document.body.click()
    expect(localStorage.getItem("phx:theme")).toBe("dark")
    expect(document.documentElement.dataset.theme).toBe("dark")
  })

  it("follows a theme chosen in another tab", async () => {
    await install()
    otherTabSets("phx:theme", "dark")
    expect(document.documentElement.dataset.theme).toBe("dark")
    expect(selectedTheme()).toBe("dark")

    otherTabSets("unrelated", "light")
    expect(selectedTheme()).toBe("dark")

    // Clearing all storage sends a null key.
    otherTabSets(null, null)
    expect(document.documentElement.hasAttribute("data-theme")).toBe(false)
    expect(selectedTheme()).toBe("system")
  })

  it("marks the current theme again after live navigation", async () => {
    await install()
    document.documentElement.dataset.theme = "light"
    window.dispatchEvent(new Event("phx:page-loading-stop"))
    expect(selectedTheme()).toBe("light")
  })

  it("stops listening once cleaned up", async () => {
    await install()
    button.click()
    cleanup()
    cleanup = undefined

    escape(link)
    document.querySelector("[data-phx-theme=dark]").focus()
    document.querySelector("[data-phx-theme=dark]").click()
    otherTabSets("phx:theme", "dark")
    document.documentElement.dataset.theme = "light"
    window.dispatchEvent(new Event("phx:page-loading-stop"))

    expect(menu.hidden).toBe(false)
    expect(localStorage.getItem("phx:theme")).toBeNull()
    expect(selectedTheme()).toBe("system")
  })

  it("opens on button activation and closes on Escape from inside the menu", async () => {
    await install()
    button.focus()
    expect(menu.hidden).toBe(true)
    button.click()
    expect(menu.hidden).toBe(false)
    expect(button.getAttribute("aria-expanded")).toBe("true")

    link.focus()
    link.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }))
    expect(menu.hidden).toBe(true)
    expect(button.getAttribute("aria-expanded")).toBe("false")
    expect(document.activeElement).toBe(button)
  })

  it("closes when focus moves outside the navigation disclosure", async () => {
    await install()
    button.click()
    document.querySelector("[data-phx-theme=light]").focus()
    expect(menu.hidden).toBe(true)
  })

  it("initializes and updates the pressed state from the active theme", async () => {
    document.documentElement.setAttribute("data-theme", "dark")
    await install()
    const selected = () => document.querySelector("[data-phx-theme][aria-pressed=true]").dataset.phxTheme
    expect(selected()).toBe("dark")

    document.querySelector("[data-phx-theme=light]").click()
    expect(document.documentElement.dataset.theme).toBe("light")
    expect(localStorage.getItem("phx:theme")).toBe("light")
    expect(selected()).toBe("light")

    document.querySelector("[data-phx-theme=system]").click()
    expect(document.documentElement.hasAttribute("data-theme")).toBe(false)
    expect(selected()).toBe("system")
  })

  it("keeps a patched theme button's pressed state on the page's theme", async () => {
    document.documentElement.setAttribute("data-theme", "dark")
    const { preserveThemeState } = await import("./site_navigation.js")
    const patched = (theme, pressed) => {
      const el = document.createElement("button")
      el.dataset.phxTheme = theme
      el.setAttribute("aria-pressed", pressed)
      preserveThemeState(document.querySelector(`[data-phx-theme=${theme}]`), el)
      return el.getAttribute("aria-pressed")
    }
    expect(patched("system", "true")).toBe("false")
    expect(patched("dark", "false")).toBe("true")

    const other = document.createElement("a")
    preserveThemeState(link, other)
    expect(other.hasAttribute("aria-pressed")).toBe(false)
  })

  it("closes the theme dropdown once a theme is chosen", async () => {
    await install()
    const dropdown = document.getElementById("theme-menu")
    document.querySelector("[data-phx-theme=dark]").click()
    expect(dropdown.open).toBe(false)
  })
})
