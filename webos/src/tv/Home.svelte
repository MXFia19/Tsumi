<script context='module'>
  // The home page of the TV interface: the rows of the PC home (modules/sections.js, in the order of Settings > Home
  // sections), under a large view of the title focused in them. The rows of the user's lists load again when the lists
  // change (an episode watched, a title added), as on PC (routes/home/HomePage.svelte).
  import SectionsManager, { sections } from '@/modules/sections.js'
  import { settings } from '@/modules/settings.js'
  import { uniqueStore } from '@/modules/util.js'
  import { library } from '@/modules/library/store.js'
  import Helper from '@/modules/helper.js'
  import WPC from '@/modules/wpc.js'
  import { writable } from 'simple-store-svelte'

  export const ROW_SIZE = 20
  const manager = new SectionsManager()
  const shownSections = writable([])

  function mapSections () {
    manager.clear()
    const byTitle = {}
    for (const section of sections.value) byTitle[section.title] = section
    const added = new Set()
    for (const [title] of settings.value.homeSections) {
      if (byTitle[title] && !added.has(title)) {
        added.add(title)
        manager.add(byTitle[title])
      }
    }
    shownSections.value = [...manager.sections]
  }
  mapSections()
  WPC.listen('remap-sections', mapSections)

  // The rows of the movies & series library follow it, those already loaded.
  library.subscribe(() => {
    for (const section of manager.sections) {
      if (section.library && section.preview.value) section.preview.value = section.load(1, ROW_SIZE)
    }
  })

  // The suggestions follow the lists too (modules/foryou/sections.js): once loaded, or when nothing was found before.
  for (const section of sections.value) {
    const { forYou, preview } = section
    forYou?.changes.subscribe(async (state) => {
      if (!state || state === forYou.shown) return
      const reload = !!forYou.shown
      forYou.shown = state
      const cards = preview.value
      if (!cards) return
      if (!reload && await Promise.resolve(cards[0]?.data).catch(() => null)) return
      if (preview.value === cards) preview.value = section.load()
    })
  }

  const userRows = ['Continue Watching', 'Sequels You Missed', 'Stories You Missed', 'Planning List', 'Completed List', 'Paused List', 'Dropped List', 'Watching List', 'Rewatching List']
  if (Helper.getUser()) {
    uniqueStore(Helper.getClient().userLists).subscribe(async (value) => {
      if (!(await value)) return
      for (const section of manager.sections) {
        // Only the rows already loaded: the others load when they near the screen.
        if (userRows.includes(section.title) && !section.hide && section.preview.value) section.preview.value = section.load(1, ROW_SIZE, section.variables)
      }
    })
  }
</script>

<script>
  import { onDestroy } from 'svelte'
  import { Play, Info } from 'lucide-svelte'
  import { click } from '@/modules/click.js'
  import { modal } from '@/modules/navigation.js'
  import { playMedia } from '@/modules/anime/anime.js'
  import Row from './Row.svelte'
  import { row, rows, focusItem } from './focus.js'
  import { title, plain, facts, backdrop, watchLabel } from './media.js'

  /** The title shown large: the one focused last in the rows. */
  let featured = null
  let pending = null
  let timer
  function show ({ detail }) {
    if (!detail || detail === featured) return
    pending = detail
    // Not on every card the remote passes over: the picture loads once the focus stays.
    clearTimeout(timer)
    timer = setTimeout(() => { featured = pending }, 180)
  }
  onDestroy(() => clearTimeout(timer))

  // Before any focus (the rows still loading): the first title of the first row.
  function loaded ({ detail }, index) {
    if (index === 0 && !pending && detail) featured = detail
  }

  let page
  // The first card gets the focus when the page opens with nothing focused (the app starts here).
  const started = setInterval(() => {
    const active = document.activeElement
    if (active && active !== document.body) return clearInterval(started)
    // The first row, once loaded (a lower row that loads first would scroll the page down).
    const first = page?.querySelector('.rows [data-row]')?.querySelector('[data-item]')
    if (first) {
      clearInterval(started)
      focusItem(first)
    }
  }, 200)
  setTimeout(() => clearInterval(started), 20000)
  onDestroy(() => clearInterval(started))
</script>

<div class='tv-home' data-page bind:this={page} use:rows>
  <div class='hero'>
    {#if featured}
      {#key featured}
        <div class='backdrop' style:background-image={backdrop(featured) ? `url("${backdrop(featured)}")` : 'none'}></div>
      {/key}
      <div class='info'>
        <h1>{title(featured)}</h1>
        <div class='facts'>{facts(featured)}</div>
        {#if featured.genres?.length}<div class='genres'>{featured.genres.slice(0, 4).join(' · ')}</div>{/if}
        <p class='description'>{plain(featured.description)}</p>
        <div class='buttons' data-row='top' use:row={{ menu: true }}>
          <div class='button primary' data-item use:click={() => playMedia(featured)}><Play size='3rem' fill='currentColor' /><span>{watchLabel(featured)}</span></div>
          <div class='button' data-item use:click={() => modal.open(modal.ANIME_DETAILS, featured)}><Info size='3rem' /><span>Details</span></div>
        </div>
      </div>
    {/if}
  </div>
  <div class='rows'>
    {#each $shownSections.filter(section => !section.hide) as section, index (section.preview)}
      <Row title={section.title} {section} size={ROW_SIZE} on:show={show} on:loaded={event => loaded(event, index)} />
    {/each}
    <div class='end'></div>
  </div>
</div>

<style>
  .tv-home {
    position: absolute;
    top: 0;
    left: 0;
    right: 0;
    bottom: 0;
    overflow: hidden;
  }
  .hero {
    position: absolute;
    top: 0;
    left: 0;
    right: 0;
    height: 56rem;
  }
  .backdrop {
    position: absolute;
    top: 0;
    right: 0;
    width: 75%;
    height: 100%;
    background-size: cover;
    background-position: center 20%;
    animation: fade .4s ease-out;
    -webkit-mask-image: linear-gradient(90deg, transparent 0%, #000 35%), linear-gradient(0deg, transparent 0%, #000 40%);
    -webkit-mask-composite: source-in;
    opacity: .75;
  }
  @keyframes fade {
    from { opacity: 0; }
    to { opacity: .75; }
  }
  .info {
    position: absolute;
    left: 14rem;
    top: 6rem;
    width: 90rem;
  }
  h1 {
    margin: 0;
    font-size: 6.4rem;
    font-weight: 700;
    line-height: 1.1;
    color: #fff;
    display: -webkit-box;
    -webkit-line-clamp: 2;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }
  .facts {
    margin-top: 1.6rem;
    font-size: 2.6rem;
    color: #d0d4d9;
  }
  .genres {
    margin-top: .6rem;
    font-size: 2.4rem;
    color: #9aa0a6;
  }
  .description {
    margin: 1.8rem 0 0;
    font-size: 2.4rem;
    line-height: 1.45;
    color: #c2c7cd;
    white-space: pre-line;
    display: -webkit-box;
    -webkit-line-clamp: 3;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }
  .buttons {
    display: flex;
    margin-top: 2.8rem;
  }
  .button {
    display: flex;
    align-items: center;
    height: 6.4rem;
    margin-right: 2rem;
    padding: 0 3.2rem;
    border-radius: 1.2rem;
    background: rgba(255, 255, 255, .14);
    color: #fff;
    font-size: 2.6rem;
    font-weight: 600;
    outline: none;
    cursor: pointer;
  }
  .button :global(svg) {
    flex: none;
  }
  .button span {
    margin-left: 1.4rem;
  }
  .button.primary {
    background: rgba(255, 255, 255, .9);
    color: #0b0c0e;
  }
  .button:focus {
    background: #fff;
    color: #0b0c0e;
    box-shadow: 0 0 0 .45rem #02a9ff !important;
  }
  .rows {
    position: absolute;
    top: 54rem;
    left: 0;
    right: 0;
    bottom: 0;
    padding-left: 6rem;
    overflow: hidden;
  }
  .end {
    height: 40rem;
  }
</style>
