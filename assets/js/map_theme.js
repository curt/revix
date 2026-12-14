// Keeps the map in step with the app's theme: in dark mode the map element
// gets the DARK_CLASS, which app.css uses to turn the light OpenStreetMap
// tiles into a true dark basemap — a hue-preserving invert (invert flips the
// hue by 180°, hue-rotate(180deg) flips it back, so parks stay green and
// water stays blue, just dark) applied to the tile pane only, leaving pins,
// traces and popups in their true colors. The app is effectively dark when
// data-theme="dark" is set on <html>, or — when no theme is picked — when
// the OS prefers dark.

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

  const media = view.matchMedia(DARK_MEDIA_QUERY)
  const observer = new view.MutationObserver(sync)
  observer.observe(doc.documentElement, { attributes: true, attributeFilter: ["data-theme"] })
  media.addEventListener("change", sync)

  return () => {
    observer.disconnect()
    media.removeEventListener("change", sync)
  }
}
