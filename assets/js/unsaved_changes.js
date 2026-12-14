import { t } from "./i18n.js"

/**
 * UnsavedChanges LiveView hook — warns before leaving a form whose changes
 * haven't been saved.
 *
 * With a `data-dirty` attribute, the server's own pending-edits flag decides
 * (so undoing an edit counts as clean), once it has answered the latest
 * typing: until then, or while the socket is down, typing counts. Without
 * one, any input counts as a change. Fields marked `data-unsaved-ignore`
 * (search boxes whose text is never saved) never count.
 *
 * Submitting doesn't clear the warning. Without `data-dirty`, every save must
 * end in a server redirect (LiveView destroys hooks before it navigates), so
 * a submit that leaves the form on the page saved nothing. A page that saves
 * without leaving it sets `data-dirty`.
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
      // Typing the server hasn't answered: input since the change event in
      // flight (phx-change-loading) was sent.
      this.unanswered = false
      this.inputCount = 0
      this.sentCount = 0

      this.onInput = event => {
        if (event.target.closest?.("[data-unsaved-ignore]")) return
        this.typed = true
        this.unanswered = true
        this.inputCount++
      }
      this.observer = new MutationObserver(() => this.trackChange())
      this.observer.observe(this.el, { attributes: true, attributeFilter: ["class"] })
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

    // Form recovery sent the form's values before the rejoin finished.
    reconnected() {
      this.unanswered = false
    },

    destroyed() {
      this.observer.disconnect()
      this.el.removeEventListener("input", this.onInput)
      window.removeEventListener("beforeunload", this.onBeforeUnload)
      window.removeEventListener("phx:before-navigate", this.onBeforeNavigate)
    },

    dirty() {
      if (this.leaving) return false
      if ("dirty" in this.el.dataset) return this.el.dataset.dirty === "true" || this.unanswered
      return this.typed
    },

    changeLoading() {
      return this.el.classList.contains("phx-change-loading")
    },

    trackChange() {
      const loading = this.changeLoading()
      if (loading && !this.loading) this.sentCount = this.inputCount
      if (!loading && this.loading && this.sentCount === this.inputCount) {
        this.unanswered = false
      }
      this.loading = loading
    }
  }
}
