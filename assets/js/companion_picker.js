/**
 * Picker LiveView hooks — keyboard support for the companion and tag searches.
 *
 * Each search box sits inside the checkin, post or trace form, so a bare
 * Enter would submit that form with its first button (Save as Draft). Enter
 * in the box instead picks the first result by clicking its button, and never
 * submits. It only picks results found for the text now in the box: the
 * search waits for typing to pause, so Enter can arrive before the results
 * catch up.
 *
 * ArrowDown moves from the box into the results; ArrowDown/ArrowUp move
 * between them; ArrowUp on the first result or Escape returns to the box.
 * Enter or Space on a focused result is the button's own click.
 *
 * A picker named `name` finds its parts by `data-<name>-search`,
 * `data-<name>-result` and `data-<name>-query`. Listens on the hook element,
 * so results LiveView re-renders keep working.
 */
export function createCompanionPickerHook() {
  return createPickerHook("companion")
}

export function createTagPickerHook() {
  return createPickerHook("tag")
}

function createPickerHook(name) {
  const search = `[data-${name}-search]`
  const result = `[data-${name}-result]`
  const queryAttr = `data-${name}-query`

  return {
    mounted() {
      this.el.addEventListener("keydown", e => {
        const results = [...this.el.querySelectorAll(result)]

        if (e.target.matches(search)) {
          onSearchKey(e, currentResults(this.el, queryAttr, e.target, results))
        } else if (e.target.matches(result)) {
          onResultKey(e, results, this.el.querySelector(search))
        }
      })
    }
  }
}

// Results are tagged with the query they answer (data-<name>-query); none
// count while they're for older text.
function currentResults(el, queryAttr, search, results) {
  const list = el.querySelector(`[${queryAttr}]`)
  return list && list.getAttribute(queryAttr) === search.value ? results : []
}

function onSearchKey(e, results) {
  if (e.key === "Enter") {
    e.preventDefault()
    pick(results[0], e.target)
  } else if (e.key === "ArrowDown" && results.length > 0) {
    e.preventDefault()
    results[0].focus()
  }
}

// LiveView doesn't overwrite a focused input, so the box would keep the typed
// text after the server clears the query.
function pick(result, search) {
  if (!result) return
  result.click()
  search.value = ""
}

function onResultKey(e, results, search) {
  const index = results.indexOf(e.target)

  if (e.key === "ArrowDown") {
    e.preventDefault()
    results[index + 1]?.focus()
  } else if (e.key === "ArrowUp") {
    e.preventDefault()
    ;(index === 0 ? search : results[index - 1]).focus()
  } else if (e.key === "Escape") {
    e.preventDefault()
    search.focus()
  }
}
