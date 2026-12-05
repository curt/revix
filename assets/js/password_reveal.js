const toggleSelector = "button[data-password-reveal]"

/**
 * Wires every `[data-password-reveal]` button (see the `password_reveal`
 * component) to show or hide the password in the input its aria-controls
 * names. Delegated, so it works on controller-rendered pages and survives
 * LiveView patches. Submitting a form hides its passwords again, so password
 * managers see a password field.
 */
export function installPasswordReveal(doc = document) {
  const setRevealed = (button, input, revealed) => {
    input.type = revealed ? "text" : "password"
    button.setAttribute("aria-pressed", String(revealed))
  }

  const onClick = event => {
    const button = event.target.closest?.(toggleSelector)
    const input = button && doc.getElementById(button.getAttribute("aria-controls"))
    if (input) setRevealed(button, input, input.type === "password")
  }

  const onSubmit = event => {
    for (const button of event.target.querySelectorAll(toggleSelector)) {
      const input = doc.getElementById(button.getAttribute("aria-controls"))
      if (input) setRevealed(button, input, false)
    }
  }

  doc.addEventListener("click", onClick)
  doc.addEventListener("submit", onSubmit, true)
  return () => {
    doc.removeEventListener("click", onClick)
    doc.removeEventListener("submit", onSubmit, true)
  }
}
