const ONE_YEAR = 60 * 60 * 24 * 365

/**
 * Saves the language picked in the language menu as the `locale` cookie,
 * which sends later visits to the home page in that language. Delegated, so
 * it survives LiveView patches.
 */
export function installLocaleChoice(doc = document) {
  const onClick = event => {
    const locale = event.target.closest?.("[data-locale-choice]")?.dataset.localeChoice
    if (locale) doc.cookie = `locale=${locale}; path=/; max-age=${ONE_YEAR}; SameSite=Lax`
  }

  doc.addEventListener("click", onClick)
  return () => doc.removeEventListener("click", onClick)
}
