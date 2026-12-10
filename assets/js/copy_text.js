import { t } from "./i18n.js"

const MESSAGE_MS = 3000

/**
 * Copies a `[data-copy-text]` button's text to the clipboard when clicked,
 * reporting the result in the `[data-copy-status]` element beside it.
 */
export function installCopyText(doc = document) {
  const onClick = (event) => {
    const button = event.target.closest?.("[data-copy-text]")
    if (!button) return

    const status = button.parentElement.querySelector("[data-copy-status]")

    // The executor turns a missing clipboard API (insecure origins) into a rejection.
    new Promise((resolve) => resolve(navigator.clipboard.writeText(button.dataset.copyText)))
      .then(() => report(status, t("Copied")))
      .catch(() => report(status, t("Copy failed")))
  }

  doc.addEventListener("click", onClick)
  return () => doc.removeEventListener("click", onClick)
}

function report(status, message) {
  if (!status) return

  status.textContent = message
  clearTimeout(status.copyTextTimer)
  status.copyTextTimer = setTimeout(() => (status.textContent = ""), MESSAGE_MS)
}
