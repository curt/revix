/**
 * ReplyDialog LiveView hook — opens the conversation's reply dialog as a
 * real modal.
 *
 * `showModal()` puts the dialog in the top layer, so it is announced and Tab
 * stays inside it. Focus goes to the text box, with the cursor after any text
 * already there (an edit). Escape fires `cancel`; instead of letting the
 * browser close the dialog behind LiveView's back, it clicks Close so the
 * server sees the same event as a click. When the server removes the dialog,
 * focus goes back to the element `data-return-focus` names (the button that
 * opened it), if that is still on the page.
 */
export function createReplyDialogHook() {
  return {
    mounted() {
      const close = this.el.querySelector("[data-dialog-close]")
      const field = this.el.querySelector("[data-dialog-initial-focus]")

      this.el.addEventListener("cancel", e => {
        e.preventDefault()
        close.click()
      })

      this.el.showModal()

      // daisyUI fades the modal in from visibility:hidden, and a hidden field
      // refuses focus, so try now and again as each transition ends, until
      // focus is inside the dialog. Never pull it back once it is.
      const focusField = () => {
        if (!this.el.contains(document.activeElement)) {
          field.focus()
          field.setSelectionRange(field.value.length, field.value.length)
        }
        if (this.el.contains(document.activeElement)) {
          this.el.removeEventListener("transitionend", focusField)
        }
      }
      this.el.addEventListener("transitionend", focusField)
      focusField()
    },

    destroyed() {
      const id = this.el.dataset.returnFocus
      if (id) document.getElementById(id)?.focus()
    }
  }
}
