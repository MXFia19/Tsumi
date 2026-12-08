<script context='module'>
  // What was typed stays when the page is left and opened again (Back from a title found here).
  let lastQuery = ''
</script>

<script>
  // Search of the TV interface: a keyboard on the screen (the arrows and OK), the titles found on the right. The keys of a
  // keyboard plugged into the TV and the digits of the remote type too. The search is the one of the PC Search page
  // without filters (modules/sections.js: AniList and TMDB, ranked by relevance).
  import { onMount, onDestroy } from 'svelte'
  import { Delete, Space, X } from 'lucide-svelte'
  import SectionsManager from '@/modules/sections.js'
  import { click } from '@/modules/click.js'
  import Card from './Card.svelte'
  import { grid, focusItem, focusMenu } from './focus.js'

  const KEYS = 'abcdefghijklmnopqrstuvwxyz1234567890'.split('')
  const RESULTS = 40
  const load = SectionsManager.createFallbackLoad()

  let query = lastQuery
  let results = []
  let searching = false
  let searched = ''
  let failed = false
  let timer
  let generation = 0

  function type (text) {
    if (query.length >= 60) return
    query = (query + text).replace(/^ +/, '').replace(/ {2,}/g, ' ')
  }
  function erase () {
    query = query.slice(0, -1)
  }
  function clear () {
    query = ''
  }

  async function run (text) {
    const token = ++generation
    const trimmed = text.trim()
    if (trimmed.length < 2) {
      results = []
      searched = ''
      searching = false
      failed = false
      return
    }
    searching = true
    failed = false
    try {
      const items = load(1, RESULTS, { search: trimmed, isSearch: true })
      const found = await Promise.all(items.map(item => Promise.resolve(item.data).catch(() => null)))
      if (token !== generation) return
      const seen = new Set()
      results = found.filter(media => media && !seen.has(media.id) && seen.add(media.id))
    } catch (error) {
      if (token !== generation) return
      console.error('TV search failed', error)
      results = []
      failed = true
    }
    searched = trimmed
    searching = false
  }

  // Not on every key: once the typing pauses.
  $: {
    clearTimeout(timer)
    const text = query
    timer = setTimeout(() => run(text), 450)
  }

  // The keyboard and the results: → from the last key of a line goes to the results (to the title focused last there),
  // ← from the first one goes to the menu; ← from the first column of the results goes back to the key focused last.
  let keyboard
  let resultGrid
  let lastKey = null
  let lastResult = null

  function focusKeys () {
    focusItem(lastKey?.isConnected ? lastKey : keyboard?.querySelector('[data-item]'), 'nearest')
  }

  function onSideKey (event) {
    if (event.key !== 'ArrowLeft' && event.key !== 'ArrowRight') return
    const key = event.target.closest?.('[data-item]')
    if (!key) return
    const line = [...keyboard.querySelectorAll('[data-item]')].filter(other => other.offsetTop === key.offsetTop)
    const edge = event.key === 'ArrowRight' ? line[line.length - 1] : line[0]
    if (key !== edge) return
    event.preventDefault()
    event.stopPropagation()
    if (event.key === 'ArrowLeft') return focusMenu()
    const target = lastResult?.isConnected ? lastResult : resultGrid?.querySelector('[data-item]')
    if (target) focusItem(target, 'nearest')
  }

  function remember (event) {
    const item = event.target.closest?.('[data-item]')
    if (!item) return
    if (keyboard?.contains(item)) lastKey = item
    else if (resultGrid?.contains(item)) lastResult = item
  }

  /** Keys of a keyboard plugged into the TV, the digits of the remote. */
  function onKey (event) {
    if (event.defaultPrevented || event.ctrlKey || event.altKey || event.metaKey) return
    const target = /** @type {HTMLElement} */ (event.target)
    if (target?.matches?.('input, textarea, [contenteditable]')) return
    if (event.key === 'Backspace') {
      event.preventDefault()
      erase()
    } else if (event.key?.length === 1 && /[a-z0-9 ]/i.test(event.key)) {
      event.preventDefault()
      type(event.key.toLowerCase())
    }
  }
  onMount(() => window.addEventListener('keydown', onKey))
  onDestroy(() => {
    lastQuery = query
    window.removeEventListener('keydown', onKey)
    clearTimeout(timer)
    generation++
  })
</script>

<div class='tv-search' data-page>
  <!-- svelte-ignore a11y-no-static-element-interactions -->
  <div class='side' bind:this={keyboard} on:keydown={onSideKey} on:focusin={remember}>
    <h1>Search</h1>
    <div class='field' class:empty={!query}>
      <span class='text'>{query || 'Title of an anime, a series, a movie'}</span><span class='caret'></span>
    </div>
    <div class='keyboard'>
      {#each KEYS as key (key)}
        <div class='key' data-item use:click={() => type(key)}>{key}</div>
      {/each}
    </div>
    <div class='actions'>
      <div class='key action wide' data-item use:click={() => type(' ')}><Space size='3rem' /><span>Space</span></div>
      <div class='key action' data-item use:click={erase} aria-label='Delete'><Delete size='3rem' /></div>
      <div class='key action' data-item use:click={clear} aria-label='Clear'><X size='3rem' /></div>
    </div>
  </div>
  <div class='results'>
    <div class='status'>
      {#if searching}
        Searching…
      {:else if failed}
        The search did not answer. Try again in a moment.
      {:else if searched && !results.length}
        Nothing found for “{searched}”
      {:else if searched}
        Results for “{searched}”
      {:else}
        Type at least two letters.
      {/if}
    </div>
    <div class='grid' class:dim={searching} bind:this={resultGrid} use:grid={{ left: focusKeys }} on:focusin={remember}>
      {#each results as media (media.id)}
        <div class='slot'><Card {media} /></div>
      {/each}
    </div>
  </div>
</div>

<style>
  .tv-search {
    position: absolute;
    top: 0;
    left: 0;
    right: 0;
    bottom: 0;
  }
  .side {
    position: absolute;
    top: 6rem;
    left: 14rem;
    width: 56rem;
  }
  h1 {
    margin: 0 0 2.4rem;
    font-size: 4.8rem;
    font-weight: 700;
    color: #fff;
  }
  .field {
    display: flex;
    align-items: center;
    height: 8rem;
    margin-bottom: 2.8rem;
    padding: 0 2.4rem;
    border-radius: 1.2rem;
    background: rgba(255, 255, 255, .1);
    font-size: 3.2rem;
    color: #fff;
    white-space: nowrap;
    overflow: hidden;
  }
  .field.empty .text {
    color: #80868d;
    font-size: 2.6rem;
  }
  .caret {
    width: .3rem;
    height: 4rem;
    margin-left: .3rem;
    background: #02a9ff;
    animation: blink 1s steps(1) infinite;
  }
  .field.empty .caret {
    order: -1;
    margin: 0 1rem 0 0;
  }
  @keyframes blink {
    50% { opacity: 0; }
  }
  .keyboard, .actions {
    display: flex;
    flex-wrap: wrap;
    width: 58rem;
  }
  .key {
    display: flex;
    align-items: center;
    justify-content: center;
    width: 8.6rem;
    height: 7.6rem;
    margin: 0 1rem 1rem 0;
    border-radius: 1rem;
    background: rgba(255, 255, 255, .08);
    color: #e8eaed;
    font-size: 3.2rem;
    font-weight: 600;
    text-transform: uppercase;
    outline: none;
    cursor: pointer;
  }
  .key:focus {
    background: #fff;
    color: #0b0c0e;
    box-shadow: 0 0 0 .4rem #02a9ff !important;
  }
  .actions {
    margin-top: 1rem;
  }
  .action.wide {
    width: 27.8rem;
    text-transform: none;
    font-size: 2.6rem;
  }
  .action.wide span {
    margin-left: 1.4rem;
  }
  .results {
    position: absolute;
    top: 0;
    left: 74rem;
    right: 0;
    bottom: 0;
    padding: 6rem 4rem 0 4rem;
    overflow-y: auto;
  }
  .results::-webkit-scrollbar {
    display: none;
  }
  .status {
    height: 7rem;
    margin-bottom: 2rem;
    font-size: 3rem;
    font-weight: 600;
    color: #d0d4d9;
  }
  .grid {
    display: flex;
    flex-wrap: wrap;
    padding-bottom: 20rem;
    transition: opacity .2s ease-out;
  }
  .grid.dim {
    opacity: .5;
  }
  .slot {
    margin: 0 4rem 4rem 0;
  }
</style>
