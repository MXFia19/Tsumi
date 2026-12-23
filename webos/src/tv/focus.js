// Remote moves of the TV interface, handled before the app's spatial navigation (modules/click.js listens on document):
// - a row ([data-row], action `row`) goes left / right through its items ([data-item]), past the edge of the screen too;
// - a page (action `rows`) goes up / down from row to row, back to the item last focused in that row;
// - left on the first item of a row goes to the menu (when the row asks for it), right in the menu goes back to the page,
//   up / down in the menu stay in it.
// Elsewhere (the keyboard of the search, the windows of the app) the spatial navigation of click.js does the work.

/** @param {Element} row */
function items (row) {
  return [...row.querySelectorAll('[data-item]')]
}

/** The item of a row to focus when coming back to it: the one focused last, else the first. */
export function rowTarget (row) {
  const list = items(row)
  return list.find(item => item.dataset.last === 'true') || list[0]
}

/**
 * Focus an item and bring it into view.
 * @param {HTMLElement | undefined} item
 * @param {ScrollLogicalPosition} block
 */
export function focusItem (item, block = 'nearest') {
  if (!item) return false
  item.focus({ preventScroll: true })
  item.scrollIntoView({ block, inline: 'nearest', behavior: 'smooth' })
  return document.activeElement === item
}

/** The menu entry of the page shown. */
export function focusMenu () {
  const entry = document.querySelector('[data-menu] [aria-current="page"]') || document.querySelector('[data-menu] [data-item]')
  return focusItem(/** @type {HTMLElement} */ (entry))
}

// The control of the page focused last: → in the menu goes back to it (the key of the search keyboard, a setting...).
let lastInPage = null
document.addEventListener('focusin', event => {
  const target = event.target
  if (target instanceof HTMLElement && target.closest('[data-page]')) lastInPage = target
})

// The controls of a page without items (a page of the PC app shown on the TV).
const CONTROLS = 'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])'

/** @param {Element} page */
function firstControl (page) {
  return [...page.querySelectorAll(CONTROLS)].find(control => control.getClientRects().length && getComputedStyle(control).visibility !== 'hidden')
}

/** The item of the page to go back to from the menu. */
export function focusPage () {
  const page = document.querySelector('[data-page]')
  if (!page) return false
  if (lastInPage?.isConnected && page.contains(lastInPage) && focusItem(lastInPage, 'nearest')) return true
  const last = page.querySelector('[data-row] [data-item][data-last="true"]')
  const rows = [...page.querySelectorAll('[data-row]')].filter(row => items(row).length)
  return focusItem(/** @type {HTMLElement} */ (last || (rows[0] && rowTarget(rows[0])) || page.querySelector('[data-item]') || firstControl(page)), 'center')
}

function stop (event) {
  event.preventDefault()
  event.stopPropagation()
}

/**
 * Svelte action of a row: ← / → through its items. Remembers the item focused last (data-last).
 * @param {HTMLElement} node
 * @param {{ menu?: boolean }} [options] ← on the first item goes to the menu
 */
export function row (node, options = {}) {
  let { menu } = options
  function onKey (event) {
    const step = event.key === 'ArrowRight' ? 1 : event.key === 'ArrowLeft' ? -1 : 0
    if (!step) return
    const list = items(node)
    const index = list.indexOf(event.target.closest?.('[data-item]'))
    if (index === -1) return
    stop(event)
    const next = list[index + step]
    if (next) focusItem(next)
    else if (step < 0 && menu) focusMenu()
  }
  function onFocus (event) {
    const item = event.target.closest?.('[data-item]')
    if (!item || !node.contains(item)) return
    for (const other of node.querySelectorAll('[data-item][data-last]')) other.removeAttribute('data-last')
    item.dataset.last = 'true'
  }
  node.addEventListener('keydown', onKey)
  node.addEventListener('focusin', onFocus)
  return {
    update (next = {}) { menu = next.menu },
    destroy () {
      node.removeEventListener('keydown', onKey)
      node.removeEventListener('focusin', onFocus)
    }
  }
}

/**
 * Svelte action of a page or a panel: ↑ / ↓ from row to row ([data-row] holding items), to the item focused last there.
 * Up from the first row and down from the last one stay where they are.
 * @param {HTMLElement} node
 */
export function rows (node) {
  function onKey (event) {
    const step = event.key === 'ArrowDown' ? 1 : event.key === 'ArrowUp' ? -1 : 0
    if (!step) return
    const current = event.target.closest?.('[data-row]')
    if (!current || !node.contains(current)) return
    const list = [...node.querySelectorAll('[data-row]')].filter(row => items(row).length)
    const index = list.indexOf(current)
    if (index === -1) return
    stop(event)
    const next = list[index + step]
    if (next) focusItem(rowTarget(next), next.dataset.row === 'top' ? 'end' : 'center')
  }
  node.addEventListener('keydown', onKey)
  return { destroy () { node.removeEventListener('keydown', onKey) } }
}

/**
 * Svelte action of the menu: ↑ / ↓ go through its entries, the profile at the bottom too (the spatial navigation would
 * pick a poster of the page, nearer than the profile), → goes back to the page.
 * @param {HTMLElement} node
 */
export function menu (node) {
  function onKey (event) {
    if (event.key === 'ArrowRight') {
      stop(event)
      focusPage()
      return
    }
    const step = event.key === 'ArrowDown' ? 1 : event.key === 'ArrowUp' ? -1 : 0
    if (!step) return
    const list = items(node)
    const index = list.indexOf(event.target.closest?.('[data-item]'))
    if (index === -1) return
    stop(event)
    const next = list[index + step]
    if (next) focusItem(next)
  }
  node.addEventListener('keydown', onKey)
  return { destroy () { node.removeEventListener('keydown', onKey) } }
}

/**
 * Svelte action of a grid of items ([data-item], in lines that wrap): the arrows go to the item next to it, above or
 * below, in the same column. ← on the first column calls `left` (the keyboard of the search). Up from the first line
 * and down from the last one stay where they are.
 * @param {HTMLElement} node
 * @param {{ left?: () => void }} [options]
 */
export function grid (node, options = {}) {
  let { left, up } = options
  function onKey (event) {
    const key = event.key
    if (!['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown'].includes(key)) return
    const list = items(node)
    const index = list.indexOf(event.target.closest?.('[data-item]'))
    if (index === -1) return
    stop(event)
    const top = list[0].offsetTop
    const columns = Math.max(list.findIndex(item => item.offsetTop !== top), 0) || list.length
    const column = index % columns
    if (key === 'ArrowLeft') {
      if (column === 0) left?.()
      else focusItem(list[index - 1], 'nearest')
    } else if (key === 'ArrowRight') {
      if (column < columns - 1 && list[index + 1]) focusItem(list[index + 1], 'nearest')
    } else if (key === 'ArrowUp') {
      if (index >= columns) focusItem(list[index - columns], 'center')
      else up?.()
    } else {
      // The last line can be shorter: its last item then.
      const below = list[index + columns] || (Math.floor(index / columns) < Math.floor((list.length - 1) / columns) ? list[list.length - 1] : null)
      if (below) focusItem(below, 'center')
    }
  }
  node.addEventListener('keydown', onKey)
  return {
    update (next = {}) { ({ left, up } = next) },
    destroy () { node.removeEventListener('keydown', onKey) }
  }
}
