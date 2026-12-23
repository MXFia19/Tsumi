<script context='module'>
  const TYPES = [['both', 'Movies and series'], ['movie', 'Movies'], ['tv', 'Series']]
  const PAGE_SIZE = 30
  /** Filters and title focused of the page last shown, given back when Back returns to it (the same entry of the history). */
  let memory = null
</script>

<script>
  // Page of an actor, a director... in the TV interface (modules/people, data of TMDB), over the details it was opened
  // from: who they are and their filmography, with what the user has already seen. As common/modals/person/PersonModal.svelte
  // on PC. A layer of the modal stack: the remote stays in it, Back closes it (navigation history).
  import { onMount, onDestroy, tick } from 'svelte'
  import { User } from 'lucide-svelte'
  import { click } from '@/modules/click.js'
  import { modal } from '@/modules/navigation.js'
  import { modalLayer } from '@/modules/modalstack.js'
  import { settings } from '@/modules/settings.js'
  import { tmdbClient } from '@/modules/tmdb.js'
  import { library } from '@/modules/library/store.js'
  import { today } from '@/modules/library/library.js'
  import { animeStatuses, isSeen, creditMedias } from '@/modules/people/seen.js'
  import { filmography, groupsOf, sortCredits, isReleased, factsOf, SORTS } from '@/modules/people/logic.js'
  import Card from './Card.svelte'
  import { row, rows, grid, focusItem, rowTarget } from './focus.js'

  /** The entry of the modal store: { data: { id, name, image }, openedAt } */
  export let opened

  const view = opened.data
  const restored = memory?.openedAt === opened.openedAt ? memory : null

  let person = null
  let failed = false
  let photoFailed = false
  let group = restored?.group ?? null
  let type = restored?.type ?? 'both'
  let sort = restored?.sort ?? 'POPULAR'
  let hideSeen = restored?.hideSeen ?? false
  let shown = restored?.shown ?? PAGE_SIZE
  let animes = new Map()
  let alive = true
  /** The remote was used: the focus stays where it is. */
  let moved = false
  onDestroy(() => { alive = false })

  async function load () {
    failed = false
    animeStatuses().then(statuses => { animes = statuses })
    await tmdbClient.animeMapLoaded() // which titles are anime, opened and tracked as such
    const found = await Promise.resolve(tmdbClient.getPerson(view.id)).catch(() => null)
    if (!alive) return
    person = found
    failed = !found
    await tick()
    // Back on the title opened from here, else on the role shown.
    const card = restored?.key && cards.find(card => card.key === restored.key)
    if (card) {
      await card.media
      await tick()
    }
    if (!alive || moved) return
    const slot = card && page.querySelector(`[data-key="${card.key}"] [data-item]`)
    if (slot) focusItem(slot, 'center')
    else focusItem(page.querySelector('[data-row]') && rowTarget(page.querySelector('[data-row]')))
  }
  load()

  $: memory = { openedAt: opened.openedAt, group, type, sort, hideSeen, shown, key: memory?.openedAt === opened.openedAt ? memory.key : null }

  $: credits = filmography(person?.credits).filter(({ item }) => item.poster_path && !(item.adult && $settings.adult === 'none'))
  $: groups = groupsOf(credits, person?.department)
  $: current = groups.find(other => other.group === group) || groups[0]
  $: inGroup = credits.filter(credit => credit.group === current?.group)
  $: hasBoth = new Set(inGroup.map(credit => credit.type)).size > 1
  $: typed = hasBoth && type !== 'both' ? inGroup.filter(credit => credit.type === type) : inGroup
  $: released = typed.filter(credit => isReleased(credit, today()))
  $: seen = new Set(released.filter(credit => isSeen(credit, $library, animes)).map(({ key }) => key))
  $: sorted = sortCredits(hideSeen ? typed.filter(({ key }) => !seen.has(key)) : typed, sort)
  $: cards = toCards(sorted.slice(0, shown), current?.group)

  /** Cards already made, by group and title. @type {Map<string, any>} */
  const made = new Map()
  function toCards (credits, group) {
    const missing = credits.filter(({ key }) => !made.has(`${group}:${key}`))
    if (missing.length) {
      const medias = creditMedias(missing)
      missing.forEach((credit, index) => made.set(`${group}:${credit.key}`, { key: credit.key, caption: credit.roles.join(', '), media: medias.then(list => list[index]).catch(() => null) }))
    }
    return credits.map(({ key }) => made.get(`${group}:${key}`))
  }

  function change (update) {
    shown = PAGE_SIZE
    update()
  }
  /** OK on a filter goes to its next value. */
  const next = (list, value) => list[(list.findIndex(([other]) => other === value) + 1) % list.length][0]

  // The next cards come before the remote reaches the last ones.
  function onCardFocus ({ target }) {
    const slot = target.closest('[data-key]')
    if (!slot) return
    memory.key = slot.dataset.key
    if (shown < sorted.length && [...slot.parentElement.children].indexOf(slot) > cards.length - 14) shown += PAGE_SIZE
  }
  /** Up from the first line of the titles: the filters. */
  function toFilters () {
    const list = page.querySelectorAll('[data-row]:not(.titles)')
    focusItem(rowTarget(list[list.length - 1]), 'center')
  }

  let page
  // The page itself has the focus until its titles are there (or when it has none): not the details behind.
  onMount(() => page.focus({ preventScroll: true }))
  function close () {
    modal.close(modal.PERSON)
  }
</script>

<div class='tv-person-page' role='dialog' aria-modal='true' aria-label={view.name} tabindex='-1' bind:this={page} on:keydown={() => { moved = true }}
  use:modalLayer={{ open: true, close, priority: modal.priority(modal.PERSON) }} use:rows>
  <div class='content'>
    <div class='head'>
      <div class='photo'>
        {#if view.image && !photoFailed}
          <img src='https://image.tmdb.org/t/p/w342{view.image}' alt='' on:error={() => { photoFailed = true }} />
        {:else}
          <User size='9rem' />
        {/if}
      </div>
      <div class='info'>
        <h1>{view.name}</h1>
        {#if person}
          <div class='facts'>{[person.department, ...factsOf(person, today())].filter(Boolean).join(' · ')}</div>
          {#if person.biography}<p class='biography'>{person.biography}</p>{/if}
        {/if}
      </div>
    </div>

    {#if failed}
      <div class='note'>TMDB did not answer.</div>
      <div class='line' data-row use:row><div class='chip' data-item use:click={load}>Try again</div></div>
    {:else if !person}
      <div class='note'>Loading the titles…</div>
    {:else if !current}
      <div class='note'>No titles on TMDB yet.</div>
    {:else}
      <div class='line' data-row use:row>
        {#each groups as other (other.group)}
          <div class='chip' class:selected={other.group === current.group} data-item data-last={other.group === current.group ? 'true' : undefined} use:click={() => change(() => { group = other.group })}>{other.name}<span class='count'>{other.count}</span></div>
        {/each}
      </div>
      <div class='line filters' data-row use:row>
        {#if hasBoth}
          <div class='chip' data-item use:click={() => change(() => { type = next(TYPES, type) })}>{TYPES.find(([value]) => value === type)[1]}</div>
        {/if}
        <div class='chip' data-item use:click={() => change(() => { sort = next(SORTS, sort) })}>Sort: {SORTS.find(([value]) => value === sort)[1]}</div>
        {#if seen.size}
          <div class='chip' class:selected={hideSeen} data-item use:click={() => change(() => { hideSeen = !hideSeen })}>{hideSeen ? 'Seen titles hidden' : 'Hide seen titles'}</div>
        {/if}
        {#if released.length}<div class='seen'>{seen.size} of {released.length} seen</div>{/if}
      </div>
      {#if cards.length}
        <div class='titles' data-row use:grid={{ up: toFilters }} on:focusin={onCardFocus}>
          {#each cards as card (card)}
            <div class='slot' data-key={card.key}>
              {#await card.media}
                <div class='placeholder'></div>
              {:then media}
                {#if media}<Card {media} caption={card.caption} seen={seen.has(card.key)} />{/if}
              {/await}
            </div>
          {/each}
        </div>
      {:else}
        <div class='note'>You have seen them all.</div>
      {/if}
    {/if}
  </div>
</div>

<style>
  .tv-person-page {
    position: fixed;
    top: 0;
    left: 0;
    right: 0;
    bottom: 0;
    z-index: 45; /* over the details (40), under the player (50) */
    background: #0b0c0e;
    overflow: hidden;
    outline: none;
    box-shadow: none !important;
  }
  .content {
    height: 100%;
    overflow: hidden;
    padding-top: 7rem;
  }
  .head {
    display: flex;
    padding: 0 10rem;
  }
  .photo {
    flex: none;
    display: flex;
    align-items: center;
    justify-content: center;
    width: 24rem;
    height: 36rem;
    margin-right: 5rem;
    border-radius: 1.2rem;
    overflow: hidden;
    background: #22262b;
    color: #6d747c;
  }
  .photo img {
    width: 100%;
    height: 100%;
    object-fit: cover;
  }
  .info {
    min-width: 0;
    max-width: 120rem;
  }
  h1 {
    margin: 0;
    font-size: 6rem;
    font-weight: 700;
    line-height: 1.1;
    color: #fff;
  }
  .facts {
    margin-top: 1.4rem;
    font-size: 2.4rem;
    color: #9aa0a6;
  }
  .biography {
    margin: 1.8rem 0 0;
    font-size: 2.3rem;
    line-height: 1.45;
    color: #c2c7cd;
    white-space: pre-line;
    display: -webkit-box;
    -webkit-line-clamp: 6;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }
  .line {
    display: flex;
    align-items: center;
    margin-top: 2.4rem;
    padding: 1rem 10rem;
    overflow: hidden;
    scroll-padding: 0 10rem;
  }
  .filters {
    margin-top: 0;
  }
  .chip {
    flex: none;
    margin-right: 1.6rem;
    padding: 1rem 2.4rem;
    border-radius: 99rem;
    background: rgba(255, 255, 255, .1);
    color: #c2c7cd;
    font-size: 2.2rem;
    outline: none;
    cursor: pointer;
  }
  .chip.selected {
    background: rgba(255, 255, 255, .28);
    color: #fff;
  }
  .chip:focus {
    background: #fff;
    color: #0b0c0e;
    box-shadow: none !important;
  }
  .count {
    margin-left: 1rem;
    opacity: .6;
  }
  .seen {
    margin-left: 1rem;
    font-size: 2.2rem;
    color: #9aa0a6;
  }
  .titles {
    display: flex;
    flex-wrap: wrap;
    padding: 2.4rem 7rem 8rem 10rem;
  }
  .slot {
    margin: 0 3rem 3.4rem 0;
    width: 21rem;
  }
  .placeholder {
    height: 31.5rem;
    border-radius: 1rem;
    background: #22262b;
  }
  .note {
    margin: 4rem 10rem 0;
    font-size: 2.4rem;
    color: #9aa0a6;
  }
</style>
