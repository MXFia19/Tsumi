<script context='module'>
  const TYPES = [['both', 'All'], ['movie', 'Movies'], ['tv', 'Series']]
  const PAGE_SIZE = 40
  /** Filters and scroll of the page last shown, given back when Back returns to it (the same entry of the history). */
  let memory = null
</script>

<script>
  import { tick } from 'svelte'
  import { X, User, RefreshCw } from 'lucide-svelte'
  import SoftModal from '@/components/modals/SoftModal.svelte'
  import Card from '@/components/cards/Card.svelte'
  import { markRows } from '@/components/cards/rows.js'
  import { click } from '@/modules/click.js'
  import { modal } from '@/modules/navigation.js'
  import { settings } from '@/modules/settings.js'
  import { tmdbClient } from '@/modules/tmdb.js'
  import { library } from '@/modules/library/store.js'
  import { today } from '@/modules/library/library.js'
  import { animeStatuses, isSeen, creditMedias } from '@/modules/people/seen.js'
  import { filmography, groupsOf, sortCredits, isReleased, factsOf, SORTS } from '@/modules/people/logic.js'

  // Page of an actor, a director... (modules/people, data of TMDB): who they are and their filmography, with what the
  // user has already seen. Opened from the "Cast & Crew" list of the details, over them.
  $: opened = $modal[modal.PERSON]
  $: view = opened?.data

  let person = null
  let failed = false
  let photoFailed = false
  let readMore = false
  let group = null
  let type = 'both'
  let sort = 'POPULAR'
  let hideSeen = false
  let shown = PAGE_SIZE
  let content

  let loading = 0
  $: load(view?.id)
  async function load (id) {
    const token = ++loading
    if (!id) return
    person = null
    failed = false
    photoFailed = false
    readMore = false
    const restored = memory?.openedAt === opened.openedAt ? memory : null
    group = restored?.group ?? null
    type = restored?.type ?? 'both'
    sort = restored?.sort ?? 'POPULAR'
    hideSeen = restored?.hideSeen ?? false
    shown = restored?.shown ?? PAGE_SIZE
    await tmdbClient.animeMapLoaded() // which titles are anime, opened and tracked as such
    const found = await Promise.resolve(tmdbClient.getPerson(id)).catch(() => null)
    if (token !== loading) return
    if (!found) failed = true
    else {
      made = new Map()
      person = found
    }
    if (!restored?.scrollTop) return
    await tick()
    requestAnimationFrame(() => { if (token === loading && content?.parentElement) content.parentElement.scrollTop = restored.scrollTop })
  }
  // Not the entry itself: it would be restored with what Back goes through next.
  $: if (opened && person) memory = { openedAt: opened.openedAt, group, type, sort, hideSeen, shown, scrollTop: memory?.openedAt === opened.openedAt ? memory.scrollTop : 0 }

  $: credits = filmography(person?.credits).filter(({ item }) => item.poster_path && !(item.adult && $settings.adult === 'none'))
  $: groups = groupsOf(credits, person?.department)
  $: current = groups.find(other => other.group === group) || groups[0]
  $: inGroup = credits.filter(credit => credit.group === current?.group)
  $: hasBoth = new Set(inGroup.map(credit => credit.type)).size > 1
  $: typed = hasBoth && type !== 'both' ? inGroup.filter(credit => credit.type === type) : inGroup

  // Already seen: the library for movies and series, the AniList or MyAnimeList list for anime.
  let animes = new Map()
  $: readAnimes(opened)
  async function readAnimes (opened) {
    if (opened) animes = await animeStatuses()
  }
  $: released = typed.filter(credit => isReleased(credit, today()))
  $: seen = new Set(released.filter(credit => isSeen(credit, $library, animes)).map(({ key }) => key))
  $: sorted = sortCredits(hideSeen ? typed.filter(({ key }) => !seen.has(key)) : typed, sort)
  $: cards = toCards(sorted.slice(0, shown), current?.group)

  /** Cards already made, by group and title: a card keeps its data when the filters change. @type {Map<string, any>} */
  let made = new Map()
  function toCards (credits, group) {
    const missing = credits.filter(({ key }) => !made.has(`${group}:${key}`))
    if (missing.length) {
      const medias = creditMedias(missing)
      missing.forEach((credit, index) => made.set(`${group}:${credit.key}`, { key: credit.key, label: credit.roles.join(', ') || null, data: medias.then(list => list[index]) }))
    }
    return credits.map(({ key }) => made.get(`${group}:${key}`))
  }

  function change (update) {
    shown = PAGE_SIZE
    update()
  }
  function handleScroll ({ target }) {
    if (memory) memory.scrollTop = target.scrollTop
    if (shown < sorted.length && target.scrollTop + target.clientHeight > target.scrollHeight - 800) shown += PAGE_SIZE
  }
  /** The modal scrolls, not its content. */
  function followScroll (element) {
    const parent = element.parentElement
    parent.addEventListener('scroll', handleScroll, { passive: true })
    return { destroy: () => parent.removeEventListener('scroll', handleScroll) }
  }

  $: facts = person ? factsOf(person, today()) : []

  function close () {
    modal.close(modal.PERSON)
  }
</script>

<SoftModal class='m-0 w-full wm-1150 h-full rounded bg-very-dark pt-0 mx-20' showModal={!!view} {close} id={modal.PERSON} label={view?.name}>
  <div class='px-30 py-20' bind:this={content} use:followScroll>
    <div class='d-flex align-items-start'>
      <div class='photo flex-shrink-0 rounded overflow-hidden bg-dark-light d-flex align-items-center justify-content-center mr-20'>
        {#if view.image && !photoFailed}
          <img class='w-full h-full' src='https://image.tmdb.org/t/p/w342{view.image}' alt='' draggable='false' on:error={() => { photoFailed = true }} />
        {:else}
          <User size='6rem' class='text-muted' />
        {/if}
      </div>
      <div class='flex-grow-1 overflow-hidden'>
        <div class='d-flex align-items-start'>
          <h3 class='m-0 font-weight-bold text-white font-scale-40 name'>{view.name}</h3>
          <button type='button' class='btn btn-square bg-dark-very-light ml-auto d-flex align-items-center justify-content-center rounded-2 flex-shrink-0' use:click={close} aria-label='Close'><X size='1.7rem' strokeWidth='3' /></button>
        </div>
        {#if person?.department}<div class='text-muted font-size-16 mt-5'>{person.department}</div>{/if}
        {#each facts as fact (fact)}
          <div class='text-muted font-size-14 mt-5'>{fact}</div>
        {/each}
        {#if person?.biography}
          <p class='text-white font-size-14 mt-15 mb-0 biography pre-wrap' class:short={!readMore}>{person.biography}</p>
          {#if person.biography.length > 420}
            <button type='button' class='btn btn-link p-0 mt-5 font-size-14 shadow-none' use:click={() => { readMore = !readMore }}>{readMore ? 'Show less' : 'Read more'}</button>
          {/if}
        {/if}
      </div>
    </div>

    {#if failed}
      <div class='d-flex align-items-center text-muted font-size-16 mt-30'>
        TMDB did not answer.
        <button type='button' class='btn btn-sm bg-dark-light rounded-2 ml-10 d-flex align-items-center' use:click={() => load(view.id)}><RefreshCw size='1.4rem' class='mr-5' />Retry</button>
      </div>
    {:else if person && !groups.length}
      <div class='text-muted font-size-16 mt-30'>No titles on TMDB yet.</div>
    {:else}
      <div class='d-flex flex-wrap align-items-center mt-20' role='group' aria-label='Role'>
        {#each groups as other (other.group)}
          {@const active = other.group === current?.group}
          <button type='button' class='btn btn-sm rounded-2 mr-5 mb-5 shadow-none border-0 {active ? 'btn-primary' : 'bg-dark-light'}' aria-pressed={active} use:click={() => change(() => { group = other.group })}>{other.name}<span class='ml-5 count'>{other.count}</span></button>
        {/each}
      </div>
      {#if current}
        <div class='d-flex flex-wrap align-items-center mt-5'>
          {#if hasBoth}
            <div class='d-flex mr-10' role='group' aria-label='Type'>
              {#each TYPES as [value, label] (value)}
                <button type='button' class='btn btn-sm rounded-2 mr-5 mb-5 shadow-none border-0 {type === value ? 'btn-secondary text-dark font-weight-bold' : 'bg-dark-light'}' aria-pressed={type === value} use:click={() => change(() => { type = value })}>{label}</button>
              {/each}
            </div>
          {/if}
          <select class='form-control form-control-sm bg-dark-light rounded-2 border mb-5 sort' aria-label='Sort' title='Sort' value={sort} on:change={({ currentTarget }) => change(() => { sort = currentTarget.value })}>
            {#each SORTS as [value, label] (value)}<option {value}>{label}</option>{/each}
          </select>
          {#if released.length}
            <div class='d-flex align-items-center ml-md-auto mb-5 text-muted font-size-14'>
              <div class='bar rounded overflow-hidden mr-10' aria-hidden='true'><div style:width='{seen.size / released.length * 100}%'></div></div>
              <span class='text-nowrap'>{seen.size} of {released.length} seen</span>
              {#if seen.size}
                <button type='button' class='btn btn-sm rounded-2 ml-10 shadow-none border-0 {hideSeen ? 'btn-secondary text-dark font-weight-bold' : 'bg-dark-light'}' aria-pressed={hideSeen} use:click={() => change(() => { hideSeen = !hideSeen })}>Hide seen</button>
              {/if}
            </div>
          {/if}
        </div>
      {/if}
      <div class='grid w-full d-flex flex-wrap pt-10' use:markRows={cards}>
        {#if person}
          {#each cards as card (card)}
            <div><Card {card} variables={{ library: true }} /></div>
          {:else}
            <div class='text-muted font-size-16 py-20'>You have seen them all.</div>
          {/each}
        {:else}
          {#each Array(10) as _, index (index)}
            <div><Card card={{ data: new Promise(() => {}) }} /></div>
          {/each}
        {/if}
      </div>
    {/if}
  </div>
</SoftModal>

<style>
  .photo {
    width: 18rem;
    aspect-ratio: 2 / 3;
  }
  .photo img {
    object-fit: cover;
  }
  .name {
    line-height: 1.15;
  }
  .biography {
    line-height: 1.5;
  }
  .biography.short {
    display: -webkit-box;
    -webkit-line-clamp: 4;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }
  .count {
    opacity: .7;
  }
  .sort {
    width: 15rem;
  }
  .bar {
    width: 10rem;
    height: .6rem;
    background: var(--dark-color-light);
  }
  .bar div {
    height: 100%;
    background: var(--accent-color);
  }
  .grid {
    margin: 0 -1.5rem;
    width: calc(100% + 3rem) !important;
  }
  .grid :global(.small-card-ct) {
    padding: 1.5rem !important;
  }
  .grid :global(.item.small-card) {
    width: 19rem !important;
  }
  .grid :global(.first-in-row .small-card-ct .absolute-container) {
    left: -50% !important;
  }
  .grid :global(.last-in-row:not(.first-in-row) .small-card-ct .absolute-container) {
    right: -50% !important;
  }
  @media (max-width: 576px) {
    .photo {
      width: 11rem;
    }
  }
</style>
