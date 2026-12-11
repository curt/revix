import { afterEach, beforeEach, describe, expect, it } from "vitest"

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
  const { installSiteNavigation } = await import("./site_navigation.js")
  cleanup = installSiteNavigation(document)
}

describe("site navigation", () => {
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
