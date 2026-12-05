/**
 * ConfirmDialog LiveView hook — opens `<.confirm_dialog>` as a real modal.
 *
 * `showModal()` puts the dialog in the top layer, so it is announced and Tab
 * stays inside it. Cancel is focused first, so the safe choice is the default.
 * Escape fires `cancel`; instead of letting the browser close the dialog
 * behind LiveView's back, it clicks Cancel so the server event and target are
 * exactly those of the button. When the server removes the dialog, focus goes
 * back to the button that opened it, if that is still on the page, or else to
 * the element `data-confirm-dialog-return` names (e.g. the list a removed row
 * was in), so keyboard users aren't sent back to the top of the page.
 */
const publishSubmitters = new WeakMap()

export function installConfirmDialogTriggers(doc = document) {
  const rememberSubmitter = event => {
    if (event.submitter?.matches("[data-publish-trigger]")) {
      publishSubmitters.set(event.target, event.submitter)
    }
  }

  // LiveView disables and blurs form controls after the submit event starts.
  doc.addEventListener("submit", rememberSubmitter, true)
  return () => doc.removeEventListener("submit", rememberSubmitter, true)
}

export function createConfirmDialogHook() {
  return {
    mounted() {
      const doc = this.el.ownerDocument
      const form = doc.getElementById(this.el.dataset.confirmDialogForm)
      this.trigger = publishSubmitters.get(form) || doc.activeElement
      publishSubmitters.delete(form)
      const cancel = this.el.querySelector("[data-confirm-dialog-cancel]")

      this.el.addEventListener("cancel", e => {
        e.preventDefault()
        cancel.click()
      })

      this.el.showModal()

      // daisyUI fades the modal in from visibility:hidden, and a hidden button
      // refuses focus, so try now and again as each transition ends, until
      // focus is inside the dialog. Never pull it back once it is.
      const focusCancel = () => {
        if (!this.el.contains(document.activeElement)) cancel.focus()
        if (this.el.contains(document.activeElement)) {
          this.el.removeEventListener("transitionend", focusCancel)
        }
      }
      this.el.addEventListener("transitionend", focusCancel)
      focusCancel()
    },

    destroyed() {
      const doc = this.el.ownerDocument
      const selector = this.el.dataset.confirmDialogReturn
      const target = this.trigger?.isConnected
        ? this.trigger
        : selector && doc.querySelector(selector)
      target?.focus()
    }
  }
}
