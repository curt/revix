// Interface text for scripts. The server renders the current locale's
// catalog into <body data-i18n>, keyed by the English text.

function catalog() {
  try {
    return JSON.parse(document.body?.dataset.i18n ?? "{}")
  } catch {
    return {}
  }
}

/** `key` in the page's language, with `%{name}` bindings filled from `vars`; English when untranslated. */
export function t(key, vars = {}) {
  const template = catalog()[key] || key
  return template.replace(/%\{(\w+)\}/g, (binding, name) => (name in vars ? String(vars[name]) : binding))
}
