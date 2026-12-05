/**
 * Moves focus to the element a LiveView names with
 * `push_event(socket, "focus-element", %{id: id})`, e.g. the first invalid
 * field after a failed submit, or the button that opened a form after the
 * form is saved and removed.
 */
export function installFocusElement(doc = document) {
  const view = doc.defaultView
  const focus = ({ detail: { id } }) => {
    // Let LiveView restore the submitter's focus before moving it.
    view.requestAnimationFrame(() => doc.getElementById(id)?.focus())
  }

  view.addEventListener("phx:focus-element", focus)
  return () => view.removeEventListener("phx:focus-element", focus)
}
