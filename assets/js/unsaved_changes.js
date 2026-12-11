import { t } from "./i18n.js"

/**
 * UnsavedChanges LiveView hook — warns before leaving a form whose changes
 * haven't been saved.
 *
 * With a `data-dirty` attribute, the server's own pending-edits flag decides
 * (so undoing an edit counts as clean). Without one, any input counts as a
 * change, except in fields marked `data-unsaved-ignore` (search boxes whose
 * text is never saved).
 *
 * Submitting doesn't clear the warning: every save ends in a server redirect,
 * and LiveView destroys hooks before it navigates, so a submit that leaves
 * the form on the page (a cancelled publish confirmation, a validation
 * error) saved nothing.
 *
 * Full page loads get the browser's beforeunload prompt. Live navigation
 * skips beforeunload, so LiveView's cancelable `phx:before-navigate` gets a
 * confirm() instead; LiveView doesn't send it for new-tab clicks.
 */
export function createUnsavedChangesHook() {
  return {
    mounted() {
      this.typed = false
      this.leaving = false

      this.onInput = event => {
        if (!event.target.closest?.("[data-unsaved-ignore]")) this.typed = true
      }
      this.onBeforeUnload = event => {
        if (this.dirty()) event.preventDefault()
      }
      this.onBeforeNavigate = event => {
        if (event.detail?.patch || !this.dirty()) return
        if (window.confirm(t("You have unsaved changes. Leave this page?"))) {
          // The navigation may end in a full page load; don't ask twice.
          this.leaving = true
        } else {
          event.preventDefault()
        }
      }

      this.el.addEventListener("input", this.onInput)
      window.addEventListener("beforeunload", this.onBeforeUnload)
      window.addEventListener("phx:before-navigate", this.onBeforeNavigate)
    },

    destroyed() {
      this.el.removeEventListener("input", this.onInput)
      window.removeEventListener("beforeunload", this.onBeforeUnload)
      window.removeEventListener("phx:before-navigate", this.onBeforeNavigate)
    },

    dirty() {
      if (this.leaving) return false
      if ("dirty" in this.el.dataset) return this.el.dataset.dirty === "true"
      return this.typed
    }
  }
}
