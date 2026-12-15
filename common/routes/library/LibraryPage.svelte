<script context='module'>
  import { STATUSES, STATUS_NAMES } from '@/modules/library/logic.js'

  const TYPES = [['both', 'Movies & Series'], ['movie', 'Movies'], ['tv', 'Series'], ['anime', 'Anime']]
  const TABS = [['ALL', 'All'], ...STATUSES.map(status => [status, STATUS_NAMES[status]]), ['FAVOURITES', 'Favourites'], ['UPCOMING', 'Upcoming']]
  const SORTS = [['UPDATED_TIME_DESC', 'Last Updated'], ['ADDED_TIME_DESC', 'Date Added'], ['TITLE_ROMAJI', 'Title'], ['USER_SCORE_DESC', 'Your Score'], ['SCORE_DESC', 'Score'], ['START_DATE_DESC', 'Release Date'], ['STARTED_ON_DESC', 'Start Date'], ['FINISHED_ON_DESC', 'Completed Date']]
  /** Anime lists: the sections of Home, they come from AniList or MyAnimeList. */
  const ANIME_LISTS = ['Watching List', 'Rewatching List', 'Planning List', 'Completed List', 'Paused List', 'Dropped List']
  const PAGE_SIZE = 60

  /** "12 d 4 h" of watching. */
  function formatTime (minutes) {
    const hours = Math.round(minutes / 60)
    const days = Math.floor(hours / 24)
    if (days) return `${days} d ${hours % 24} h`
    return hours ? `${hours} h` : `${minutes} min`
  }
</script>

<script>
  import { LibraryBig, Search, X, Plus, Pencil, RefreshCw } from 'lucide-svelte'
  import { writable } from 'simple-store-svelte'
  import Card from '@/components/cards/Card.svelte'
  import HomeSection from '@/routes/home/components/HomeSection.svelte'
  import ConfirmButton from '@/components/inputs/ConfirmButton.svelte'
  import Helper from '@/modules/helper.js'
  import { click } from '@/modules/click.js'
  import { page, modal, keepScroll } from '@/modules/navigation.js'
  import { sections } from '@/modules/sections.js'
  import { library, libraryLists } from '@/modules/library/store.js'
  import { createList, renameList, deleteList, today } from '@/modules/library/library.js'
  import { libraryView, libraryCards, cardLabel } from '@/modules/library/sections.js'
  import { filterEntries, sortEntries, upcomingEpisodes, libraryStats } from '@/modules/library/logic.js'
  import { librarySync, syncLibrary, libraryTrackers } from '@/modules/library/sync.js'

  // My Lists: the movies & series library (modules/library) by status, custom list, favourites and upcoming episodes,
  // and the anime lists of the AniList / MyAnimeList account.
  let search = ''
  let shown = PAGE_SIZE

  // A deleted list leaves the page on the status tab behind it.
  $: view = $libraryView.list && !$libraryLists.includes($libraryView.list) ? { ...$libraryView, list: null } : $libraryView
  function show (change) {
    shown = PAGE_SIZE
    editing = null
    $libraryView = { ...view, ...change }
  }

  $: typed = filterEntries(Object.values($library), { type: view.type === 'movie' || view.type === 'tv' ? view.type : null })
  $: stats = libraryStats(typed)
  $: upcoming = upcomingEpisodes(typed, today())
  $: counts = { ...stats.counts, ALL: typed.filter(entry => entry.status).length, FAVOURITES: typed.filter(entry => entry.favourite).length, UPCOMING: upcoming.length }
  // Rewatching is a rare status: its tab shows once used.
  $: tabs = TABS.filter(([tab]) => counts[tab] || tab === view.tab || !['REPEATING', 'PAUSED', 'DROPPED', 'UPCOMING'].includes(tab))
  $: entries = filtered(typed, upcoming, view, search)
  function filtered (typed, upcoming, { tab, list, sort }, search) {
    if (list) return sortEntries(filterEntries(typed, { list, search }), sort)
    if (tab === 'UPCOMING') return filterEntries(upcoming, { search })
    if (tab === 'FAVOURITES') return sortEntries(filterEntries(typed, { favourite: true, search }), sort)
    return sortEntries(filterEntries(typed, { status: tab === 'ALL' ? STATUSES : tab, search }), sort)
  }
  $: visible = entries.slice(0, shown)
  $: cards = libraryCards(visible, cardLabel)

  function handleScroll ({ target }) {
    if (shown < entries.length && target.scrollTop + target.clientHeight > target.scrollHeight - 800) shown += PAGE_SIZE
  }

  /** Marks the cards at both ends of the rows: their preview stays inside the page (as on the Search page). */
  function markRows (element) {
    const mark = () => {
      const items = [...element.children]
      items.forEach((item, index) => {
        item.classList.toggle('first-in-row', item.offsetTop !== items[index - 1]?.offsetTop)
        item.classList.toggle('last-in-row', item.offsetTop !== items[index + 1]?.offsetTop)
      })
    }
    const observer = new ResizeObserver(mark)
    observer.observe(element)
    return { update: () => requestAnimationFrame(mark), destroy: () => observer.disconnect() }
  }

  // Custom lists
  /** 'new', 'rename' or nothing. @type {string | null} */
  let editing = null
  let name = ''
  function edit (mode) {
    name = mode === 'rename' ? view.list : ''
    editing = mode
  }
  function saveName () {
    const saved = editing === 'rename' ? renameList(view.list, name) : createList(name)
    if (saved) show({ list: saved })
  }
  const focus = (element) => element.focus()

  // Anime
  $: animeSections = view.type === 'anime'
    ? ANIME_LISTS.map(title => $sections.find(section => section.title === title)).filter(section => section && !section.hide).map(section => ({ ...section, preview: writable() }))
    : []

  // Trackers
  $: connected = $libraryTrackers
  $: busy = connected.some(id => $librarySync[id].busy)
</script>

<div class='h-full w-full overflow-y-scroll root overflow-x-hidden' use:keepScroll={'library'} on:scroll={handleScroll}>
  <div class='d-flex flex-column w-full mt-15 pl-sm-30 pl-md-80 pb-20'>
    <div class='d-flex align-items-center flex-wrap px-20 pt-20 pb-10'>
      <LibraryBig size='2.6rem' class='mr-10 flex-shrink-0' />
      <h3 class='m-0 font-weight-bold mr-20'>My Lists</h3>
      <div class='d-flex flex-wrap' role='group' aria-label='Type'>
        {#each TYPES as [type, label] (type)}
          <button type='button' class='btn rounded-2 mr-5 my-5 shadow-none border-0 {view.type === type ? 'btn-secondary text-dark font-weight-bold' : 'bg-dark-light'}' aria-pressed={view.type === type} use:click={() => show({ type })}>{label}</button>
        {/each}
      </div>
      {#if view.type !== 'anime'}
        <div class='d-flex align-items-center ml-md-auto my-5 tools'>
          {#if connected.length}
            <button type='button' class='btn btn-square bg-dark-light shadow-none border-0 mr-10 flex-shrink-0 d-flex align-items-center justify-content-center' title={busy ? 'Syncing with your trackers…' : 'Sync with your trackers'} aria-label='Sync with your trackers' disabled={busy} use:click={() => syncLibrary()}>
              <RefreshCw size='1.7rem' class={busy ? 'spin' : ''} />
            </button>
          {/if}
          <select class='form-control bg-dark-light rounded-2 h-36 border mr-10 sort' aria-label='Sort' title='Sort' disabled={view.tab === 'UPCOMING' && !view.list} value={view.sort} on:change={({ currentTarget }) => show({ sort: currentTarget.value })}>
            {#each SORTS as [sort, label] (sort)}
              <option value={sort}>{label}</option>
            {/each}
          </select>
          <div class='search-box d-flex align-items-center position-relative'>
            <Search size='1.8rem' class='position-absolute search-icon' color='var(--gray-color-very-dim)' />
            <input type='text' class='form-control bg-dark-light rounded-2 h-36 border' placeholder='Search in your lists' aria-label='Search in your lists' bind:value={search} on:input={() => { shown = PAGE_SIZE }} />
            {#if search}
              <button type='button' class='btn btn-square bg-transparent shadow-none border-0 p-0 position-absolute clear-btn' title='Clear search' aria-label='Clear search' use:click={() => { search = '' }}><X size='1.6rem' /></button>
            {/if}
          </div>
        </div>
      {/if}
    </div>

    {#if view.type === 'anime'}
      {#if !Helper.isAuthorized()}
        <div class='px-20 py-10'>
          <div class='text-muted mb-10'>Your anime lists come from your AniList or MyAnimeList account.</div>
          <button type='button' class='btn btn-primary rounded-2 px-15 h-36' use:click={() => modal.open(modal.PROFILE)}>Log in</button>
        </div>
      {/if}
      {#each animeSections as opts (opts.title)}
        <HomeSection {opts} />
      {/each}
    {:else}
      <div class='d-flex flex-wrap px-20' role='group' aria-label='Status'>
        {#each tabs as [tab, label] (tab)}
          {@const active = !view.list && view.tab === tab}
          <button type='button' class='btn btn-sm rounded-2 mr-5 mb-5 shadow-none border-0 {active ? 'btn-primary' : 'bg-dark-light'}' aria-pressed={active} use:click={() => show({ tab, list: null })}>{label}{#if counts[tab]}<span class='ml-5 count'>{counts[tab]}</span>{/if}</button>
        {/each}
      </div>
      <div class='d-flex flex-wrap align-items-center px-20 pt-5' role='group' aria-label='Custom lists'>
        {#each $libraryLists as list (list)}
          {@const active = view.list === list}
          <button type='button' class='btn btn-sm rounded-2 mr-5 mb-5 shadow-none border-0 text-truncate list {active ? 'btn-primary' : 'bg-dark-light'}' aria-pressed={active} title={list} use:click={() => show({ list: active ? null : list })}>{list}<span class='ml-5 count'>{filterEntries(typed, { list }).length}</span></button>
        {/each}
        {#if editing}
          <form class='d-flex mb-5' on:submit|preventDefault={saveName}>
            <input class='form-control form-control-sm bg-dark-light list-name' type='text' maxlength='60' placeholder='Name of the list' aria-label='Name of the list' autocomplete='off' bind:value={name} use:focus on:keydown={({ key }) => { if (key === 'Escape') editing = null }} />
            <button type='submit' class='btn btn-sm btn-primary ml-5' disabled={!name.trim()}>{editing === 'rename' ? 'Rename' : 'Create'}</button>
            <button type='button' class='btn btn-sm ml-5' use:click={() => { editing = null }}>Cancel</button>
          </form>
        {:else}
          <button type='button' class='btn btn-sm rounded-2 mr-5 mb-5 shadow-none border-0 bg-transparent d-flex align-items-center' use:click={() => edit('new')}><Plus size='1.4rem' class='mr-5' />New list</button>
          {#if view.list}
            <button type='button' class='btn btn-sm rounded-2 mr-5 mb-5 shadow-none border-0 bg-transparent d-flex align-items-center' use:click={() => edit('rename')}><Pencil size='1.3rem' class='mr-5' />Rename</button>
            <ConfirmButton click={() => deleteList(view.list)} class='btn btn-sm btn-danger mb-5' confirmText='Delete the list' confirmClass='btn-sm btn-danger-dim long-button' cancelClass='btn-sm btn-secondary long-button' actionClass='d-inline-flex mb-5'>Delete</ConfirmButton>
          {/if}
        {/if}
      </div>
      {#if stats.movies || stats.episodes}
        <div class='text-muted px-20 pt-5'>
          {[
            view.type !== 'tv' && `${stats.movies} ${stats.movies === 1 ? 'movie' : 'movies'}`,
            view.type !== 'movie' && `${stats.episodes} ${stats.episodes === 1 ? 'episode' : 'episodes'}`,
            stats.minutes && `${formatTime(stats.minutes)} watched`,
            stats.meanScore && `${stats.meanScore} / 10 on average`
          ].filter(Boolean).join(' · ')}
        </div>
      {/if}

      {#if cards.length}
        <div class='grid w-full d-grid d-md-flex flex-wrap flex-row align-content-start px-10 pt-10' use:markRows={cards}>
          {#each cards as card (card.key)}
            <div class='grid-card'><Card {card} variables={{ library: true }} /></div>
          {/each}
        </div>
      {:else if search}
        <div class='text-muted px-20 py-20'>No title of this list matches "{search}".</div>
      {:else if counts.ALL || counts.FAVOURITES}
        <div class='text-muted px-20 py-20'>{view.list ? 'This list is empty: add titles to it with the list editor of a movie or a series.' : 'Nothing here yet.'}</div>
      {:else}
        <div class='px-20 py-20 empty'>
          <div class='font-size-18 font-weight-bold mb-5'>No movies or series yet</div>
          <div class='text-muted mb-15'>Open a movie or a series and choose Watch Later, or start watching it: it shows up here with your progress.{connected.length ? '' : ' Connect Trakt, Simkl or MDBList to bring the lists you already have.'}</div>
          <button type='button' class='btn btn-primary rounded-2 px-15 h-36 mr-10' use:click={() => page.navigateTo(page.SEARCH)}>Find something to watch</button>
          {#if !connected.length}
            <button type='button' class='btn rounded-2 px-15 h-36' use:click={() => page.navigateTo(page.SETTINGS)}>Open Settings</button>
          {/if}
        </div>
      {/if}
    {/if}
  </div>
</div>

<style>
  .grid {
    grid-template-columns: repeat(auto-fill, minmax(36rem, 1fr));
  }
  .grid:has(:global(.item.small-card)) {
    grid-template-columns: repeat(auto-fill, minmax(16rem, 1fr));
  }
  .grid:has(:global(.card.full-card)) {
    grid-template-columns: repeat(auto-fill, minmax(52rem, 1fr));
  }
  .grid :global(.item.small-card) {
    max-width: 19rem !important;
  }
  .grid :global(.first-in-row .small-card-ct .absolute-container) {
    left: -50% !important;
  }
  .grid :global(.last-in-row:not(.first-in-row) .small-card-ct .absolute-container) {
    right: -50% !important;
  }
  @media (min-width: 769px) {
    .grid :global(.item.small-card) {
      width: 19rem !important;
    }
  }
  .search-box {
    width: 26rem;
    max-width: 100%;
  }
  .search-box input {
    width: 100%;
    padding-left: 4rem;
    padding-right: 4rem;
  }
  .search-box :global(.search-icon) {
    left: 1rem;
    pointer-events: none;
  }
  .clear-btn {
    right: 1rem;
  }
  .sort {
    width: 16rem;
  }
  .list {
    max-width: 24rem;
  }
  .list-name {
    width: 20rem;
  }
  .count {
    opacity: .7;
  }
  .empty {
    max-width: 60rem;
  }
  .tools {
    max-width: 100%;
  }
  .tools :global(.spin) {
    animation: spin 1s linear infinite;
  }
  @keyframes spin {
    to { transform: rotate(360deg); }
  }
  @media (max-width: 576px) {
    .tools {
      flex-wrap: wrap;
    }
    .search-box {
      margin-top: 1rem;
    }
  }
</style>
