/**
 * UnsavedChanges LiveView hook — warns before leaving a form whose changes
 * haven't been saved.
 *
 * With a `data-dirty` attribute, the server's own pending-edits flag decides
 * (so undoing an edit counts as clean). Without one, any input counts as a
 * change. Submitting clears the warning until the next input, so a save that
 * redirects doesn't prompt.
 *
 * Full page loads get the browser's beforeunload prompt; LiveView links
 * (`data-phx-link`) skip beforeunload, so they get a confirm() instead.
 */
export function createUnsavedChangesHook() {
  return {
    mounted() {
      this.typed = false
      this.submitted = false

      this.onInput = () => {
        this.typed = true
        this.submitted = false
      }
      this.onSubmit = () => {
        this.submitted = true
      }
      this.onBeforeUnload = event => {
        if (this.dirty()) event.preventDefault()
      }
      this.onClick = event => {
        const link = event.target.closest?.("a[data-phx-link]")
        if (!link || !this.dirty()) return
        if (window.confirm("You have unsaved changes. Leave this page?")) return
        event.preventDefault()
        event.stopImmediatePropagation()
      }

      this.el.addEventListener("input", this.onInput)
      this.el.addEventListener("submit", this.onSubmit)
      window.addEventListener("beforeunload", this.onBeforeUnload)
      // Capture, so this runs before LiveView's own link handling.
      document.addEventListener("click", this.onClick, true)
    },

    destroyed() {
      this.el.removeEventListener("input", this.onInput)
      this.el.removeEventListener("submit", this.onSubmit)
      window.removeEventListener("beforeunload", this.onBeforeUnload)
      document.removeEventListener("click", this.onClick, true)
    },

    dirty() {
      if (this.submitted) return false
      if ("dirty" in this.el.dataset) return this.el.dataset.dirty === "true"
      return this.typed
    }
  }
}
