// Toggles DARK_CLASS on the map to match the app's effective theme.

export const DARK_CLASS = "map-dark"

export const DARK_MEDIA_QUERY = "(prefers-color-scheme: dark)"

export const DARK_FILTER_ID = "revix-map-dark-filter"

const SVG_NS = "http://www.w3.org/2000/svg"

// invert, then the CSS hue-rotate(180deg) matrix (hue-preserving darkening),
// both in sRGB like CSS filter functions.
const INVERT_MATRIX = "-1 0 0 0 1  0 -1 0 0 1  0 0 -1 0 1  0 0 0 1 0"
const HUE_180_MATRIX =
  "-0.574 1.43 0.144 0 0  0.426 0.43 0.144 0 0  0.426 1.43 -0.856 0 0  0 0 0 1 0"

// The filter, as markup: darken, then replace warm pixels (R - B large) with
// their grey (luma), blended by the warm mask. brightness(0.95) contrast(0.9)
// folded into the final transfer: out = in * 0.855 + 0.05.
const FILTER_MARKUP = `
<defs>
  <filter id="${DARK_FILTER_ID}" color-interpolation-filters="sRGB">
    <feColorMatrix in="SourceGraphic" type="matrix" values="${INVERT_MATRIX}" result="inv"/>
    <feColorMatrix in="inv" type="matrix" values="${HUE_180_MATRIX}" result="dark"/>
    <feColorMatrix in="SourceGraphic" type="matrix"
      values="1 0 -1 0 0  0 0 0 0 0  0 0 0 0 0  0 0 0 1 0" result="rb"/>
    <feComponentTransfer in="rb" result="mask1">
      <feFuncR type="linear" slope="6" intercept="-0.55"/>
      <feFuncG type="linear" slope="0" intercept="0"/>
      <feFuncB type="linear" slope="0" intercept="0"/>
      <feFuncA type="linear" slope="1" intercept="0"/>
    </feComponentTransfer>
    <feColorMatrix in="mask1" type="matrix"
      values="1 0 0 0 0  1 0 0 0 0  1 0 0 0 0  0 0 0 1 0" result="mask"/>
    <feColorMatrix in="dark" type="matrix"
      values="0.2126 0.7152 0.0722 0 0  0.2126 0.7152 0.0722 0 0  0.2126 0.7152 0.0722 0 0  0 0 0 1 0"
      result="luma"/>
    <feComposite in="dark" in2="luma" operator="arithmetic" k1="0" k2="1" k3="-1" k4="0" result="cdiff"/>
    <feComposite in="mask" in2="mask" operator="arithmetic" k1="0" k2="0" k3="-1" k4="1" result="onem"/>
    <feComposite in="cdiff" in2="onem" operator="arithmetic" k1="1" k2="0" k3="0" k4="0" result="cdm"/>
    <feComposite in="luma" in2="cdm" operator="arithmetic" k1="0" k2="1" k3="1" k4="0" result="desat"/>
    <feComponentTransfer in="desat">
      <feFuncR type="linear" slope="0.855" intercept="0.05"/>
      <feFuncG type="linear" slope="0.855" intercept="0.05"/>
      <feFuncB type="linear" slope="0.855" intercept="0.05"/>
      <feFuncA type="linear" slope="1" intercept="0"/>
    </feComponentTransfer>
  </filter>
</defs>`

/**
 * Injects the dark-tile SVG filter into the document once, so app.css's
 * `filter: url(#...)` on the tile pane resolves. No-op when already present.
 */
export function ensureDarkFilter(doc) {
  if (doc.getElementById(DARK_FILTER_ID)) return
  const svg = doc.createElementNS(SVG_NS, "svg")
  svg.setAttribute("class", "revix-svg-defs")
  svg.setAttribute("aria-hidden", "true")
  svg.innerHTML = FILTER_MARKUP
  doc.body.appendChild(svg)
}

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
  ensureDarkFilter(doc)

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
