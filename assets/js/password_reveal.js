import { t } from "./i18n.js"

const toggleSelector = "button[data-password-reveal]"

/**
 * Wires every `[data-password-reveal]` button (see the `password_reveal`
 * component) to show or hide the password in the input its aria-controls
 * names. Delegated, so it works on controller-rendered pages and survives
 * LiveView patches. Submitting a form hides its passwords again, so password
 * managers see a password field.
 */
export function installPasswordReveal(doc = document) {
  // The label says what a click will do, so it changes with the state.
  const setRevealed = (button, input, revealed) => {
    input.type = revealed ? "text" : "password"
    const label = button.querySelector("[data-password-reveal-label]")
    if (label) label.textContent = t(revealed ? "Hide password" : "Show password")
    const icon = button.querySelector("[data-password-reveal-icon]")
    icon?.classList.toggle("hero-eye", !revealed)
    icon?.classList.toggle("hero-eye-slash", revealed)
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
