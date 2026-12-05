const menuTrigger = 'button[aria-controls="site-menu"]'
const themeKey = "phx:theme"
const themeButton = "button[data-phx-theme]"

export function installSiteNavigation(doc = document) {
  const view = doc.defaultView
  const selection = () => doc.documentElement.dataset.theme || "system"
  const syncThemeButtons = () => {
    for (const button of doc.querySelectorAll(themeButton)) {
      button.setAttribute("aria-pressed", String(button.dataset.phxTheme === selection()))
    }
  }

  const applyTheme = theme => {
    if (theme === "light" || theme === "dark") {
      doc.documentElement.dataset.theme = theme
    } else {
      delete doc.documentElement.dataset.theme
    }
    syncThemeButtons()
  }

  const setMenuOpen = (button, menu, open) => {
    button.setAttribute("aria-expanded", String(open))
    menu.hidden = !open
  }

  const closeOutside = event => {
    const button = doc.querySelector(menuTrigger)
    const menu = doc.getElementById("site-menu")
    if (button && menu && !menu.hidden && !button.contains(event.target) && !menu.contains(event.target)) {
      setMenuOpen(button, menu, false)
    }
  }

  const onClick = event => {
    const trigger = event.target.closest(menuTrigger)
    const menu = doc.getElementById("site-menu")
    if (trigger && menu) setMenuOpen(trigger, menu, menu.hidden)
    else closeOutside(event)

    const theme = event.target.closest(themeButton)?.dataset.phxTheme
    if (theme) {
      if (theme === "system") view.localStorage.removeItem(themeKey)
      else view.localStorage.setItem(themeKey, theme)
      applyTheme(theme)
    }
  }

  const onKeydown = event => {
    if (event.key !== "Escape" || event.defaultPrevented) return

    const button = doc.querySelector(menuTrigger)
    const menu = doc.getElementById("site-menu")
    if (!button || !menu || menu.hidden) return
    if (!button.contains(event.target) && !menu.contains(event.target)) return

    event.preventDefault()
    setMenuOpen(button, menu, false)
    button.focus()
  }

  const onStorage = event => {
    if (event.key === themeKey || event.key === null) applyTheme(event.newValue)
  }

  syncThemeButtons()
  doc.addEventListener("click", onClick)
  doc.addEventListener("keydown", onKeydown)
  doc.addEventListener("focusin", closeOutside)
  view.addEventListener("storage", onStorage)
  view.addEventListener("phx:page-loading-stop", syncThemeButtons)

  return () => {
    doc.removeEventListener("click", onClick)
    doc.removeEventListener("keydown", onKeydown)
    doc.removeEventListener("focusin", closeOutside)
    view.removeEventListener("storage", onStorage)
    view.removeEventListener("phx:page-loading-stop", syncThemeButtons)
  }
}
