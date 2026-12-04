// The IANA zone the browser runs in, or undefined when it can't be resolved.
export function browserTimezone() {
  try {
    return Intl.DateTimeFormat().resolvedOptions().timeZone
  } catch {
    return undefined
  }
}

/**
 * LiveSocket connect params. LiveSocket calls the returned function on every
 * join, rejoins included, so a LiveView gets the zone the browser is in now,
 * not the one it was in when the page loaded.
 */
export function connectParams(csrfToken) {
  return () => ({ _csrf_token: csrfToken, timezone: browserTimezone() })
}

// Pushes the browser zone to a form LiveView once mounted; skipped when the
// browser can't resolve one, since the event's handler needs a zone.
export function createTimezoneHook() {
  return {
    mounted() {
      const timezone = browserTimezone()
      if (timezone) this.pushEvent("set_timezone", { timezone })
    }
  }
}
