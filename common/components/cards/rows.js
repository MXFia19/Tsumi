/**
 * Svelte action of a grid of cards, `use:markRows={cards}`: marks the cards at both ends of the rows, whose preview
 * stays inside the page (the .first-in-row and .last-in-row rules of the grid).
 * @param {HTMLElement} element
 */
export function markRows (element) {
  const mark = () => {
    const items = /** @type {HTMLElement[]} */ ([...element.children])
    items.forEach((item, index) => {
      item.classList.toggle('first-in-row', item.offsetTop !== items[index - 1]?.offsetTop)
      item.classList.toggle('last-in-row', item.offsetTop !== items[index + 1]?.offsetTop)
    })
  }
  const observer = new ResizeObserver(mark)
  observer.observe(element)
  return { update: () => requestAnimationFrame(mark), destroy: () => observer.disconnect() }
}
