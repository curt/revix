const pad = (n) => String(n).padStart(2, "0")

// The browser-local YYYY-MM-DD date of an ISO datetime, or null if it isn't one.
export function localDate(iso) {
  const date = new Date(iso ?? NaN)
  if (Number.isNaN(date.getTime())) return null
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`
}

function localizeDate(el) {
  const date = localDate(el.getAttribute("datetime"))
  if (date) el.textContent = date
}

// Rewrites every <time data-local-date> under root to the browser's local date.
// For controller-rendered pages, which have no hooks.
export function localizeDates(root) {
  root.querySelectorAll("time[data-local-date]").forEach(localizeDate)
}

// The same for one element in a LiveView, again after each patch resets its text.
export function createLocalDateHook() {
  return {
    mounted() {
      localizeDate(this.el)
    },
    updated() {
      localizeDate(this.el)
    }
  }
}
