const flashSelector = "[role=alert][data-flash]"

/**
 * Hides a flash toast when it's clicked. Delegated, so it covers toasts that
 * LiveView adds after the page loads as well as controller-rendered ones; on
 * LiveView pages the flash's own phx-click also clears it on the server.
 */
export function installFlashClose(doc = document) {
  const onClick = event => {
    const flash = event.target.closest?.(flashSelector)
    if (flash) flash.setAttribute("hidden", "")
  }

  doc.addEventListener("click", onClick)
  return () => doc.removeEventListener("click", onClick)
}
