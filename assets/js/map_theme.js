// Toggles DARK_CLASS on the map to match the app's effective theme.

export const DARK_CLASS = "map-dark"

export const DARK_MEDIA_QUERY = "(prefers-color-scheme: dark)"

/** Whether the app is effectively dark: an explicit data-theme wins, else the OS scheme. */
export function isDarkTheme(doc, view) {
  const theme = doc.documentElement.dataset.theme
  if (theme === "dark") return true
  if (theme === "light") return false
  return view.matchMedia(DARK_MEDIA_QUERY).matches
}

/**
 * Toggles DARK_CLASS on `map`'s container to match the effective theme, and
 * keeps it in step with theme changes: data-theme edits on <html> and OS
 * color-scheme changes while on the system theme. Returns a cleanup function
 * that removes the listeners.
 */
export function setupMapTheme(map, doc = document, view = doc.defaultView) {
  const sync = () => map.getContainer().classList.toggle(DARK_CLASS, isDarkTheme(doc, view))
  sync()

  const observer = new view.MutationObserver(sync)
  observer.observe(doc.documentElement, { attributes: true, attributeFilter: ["data-theme"] })
  const unsubscribe = onMediaChange(view.matchMedia(DARK_MEDIA_QUERY), sync)

  return () => {
    observer.disconnect()
    unsubscribe()
  }
}

// Safari before 14 has only the deprecated addListener/removeListener.
function onMediaChange(media, fn) {
  if (media.addEventListener) {
    media.addEventListener("change", fn)
    return () => media.removeEventListener("change", fn)
  }

  media.addListener(fn)
  return () => media.removeListener(fn)
}
