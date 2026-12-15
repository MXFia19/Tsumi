<script context='module'>
  // My list: the movies & series library of this TV (modules/library), then the lists of the AniList or MyAnimeList
  // account, one row each (the rows of modules/sections.js the PC home can show). They load again when the lists change,
  // like the rows of the home page.
  import SectionsManager, { sections } from '@/modules/sections.js'
  import { uniqueStore } from '@/modules/util.js'
  import Helper from '@/modules/helper.js'
  import { writable } from 'simple-store-svelte'

  const LISTS = [
    ['Continue Watching', 'Continue watching'],
    ['Watching List', 'Watching'],
    ['Rewatching List', 'Rewatching'],
    ['Planning List', 'Plan to watch'],
    ['Paused List', 'Paused'],
    ['Completed List', 'Completed'],
    ['Dropped List', 'Dropped']
  ]
  const SIZE = 30
  const manager = new SectionsManager()
  const shown = writable([])

  function mapLists (all) {
    manager.clear()
    for (const [title, label] of LISTS) {
      const section = all?.find(entry => entry.title === title)
      if (section) manager.add({ ...section, label })
    }
    shown.value = [...manager.sections]
  }
  sections.subscribe(mapLists)

  if (Helper.getUser()) {
    uniqueStore(Helper.getClient().userLists).subscribe(async (value) => {
      if (!(await value)) return
      for (const section of manager.sections) {
        if (section.preview.value) section.preview.value = section.load(1, SIZE, section.variables)
      }
    })
  }
</script>

<script>
  import { LogIn } from 'lucide-svelte'
  import { click } from '@/modules/click.js'
  import { modal } from '@/modules/navigation.js'
  import Row from './Row.svelte'
  import { row, rows } from './focus.js'
  import { library, libraryLists } from '@/modules/library/store.js'
  import { libraryCards, cardLabel } from '@/modules/library/sections.js'
  import { continueWatching, filterEntries, sortEntries } from '@/modules/library/logic.js'

  // Movies and series: with or without an account, the biggest lists cut at SIZE like the others.
  const LIBRARY = [
    ['Continue watching', entries => continueWatching(entries)],
    ['Watch later', entries => filterEntries(entries, { status: 'PLANNING' })],
    ['Favourites', entries => filterEntries(entries, { favourite: true })],
    ['Completed', entries => filterEntries(entries, { status: 'COMPLETED' })],
    ['Paused', entries => filterEntries(entries, { status: 'PAUSED' })],
    ['Dropped', entries => filterEntries(entries, { status: 'DROPPED' })]
  ]
  $: libraryRows = [...LIBRARY, ...$libraryLists.map(name => [name, entries => filterEntries(entries, { list: name })])]
    .map(([label, pick]) => ({ label, entries: sortEntries(pick(Object.values($library)), 'UPDATED_TIME_DESC').slice(0, SIZE) }))
    .filter(({ entries }) => entries.length)
    .map(({ label, entries }) => ({ label: `Movies & series · ${label}`, entries: libraryCards(entries, cardLabel).map(card => ({ media: card.data, caption: card.label })) }))

  const signedIn = Helper.isAuthorized()
  const account = Helper.isAniAuth() ? 'AniList' : 'MyAnimeList'
</script>

<div class='tv-list' data-page use:rows>
  <h1>My list</h1>
  {#if signedIn || libraryRows.length}
    <div class='account'>{[libraryRows.length && 'Your movies and series', signedIn && `your ${account} lists`].filter(Boolean).join(' and ').replace(/^y/, 'Y')}</div>
    <div class='rows'>
      {#each libraryRows as { label, entries } (label)}
        <Row title={label} {entries} />
      {/each}
      {#if signedIn}
        {#each $shown as section (section.preview)}
          <Row title={section.label} {section} size={SIZE} />
        {/each}
      {/if}
      <div class='end'></div>
    </div>
  {:else}
    <p class='hint'>Choose Watch later on a movie or a series, or start one: it shows up here. Log in with AniList or MyAnimeList to see your anime lists too.</p>
    <div class='buttons' data-row use:row={{ menu: true }}>
      <div class='button' data-item use:click={() => modal.open(modal.PROFILE)}><LogIn size='3rem' /><span>Log in</span></div>
    </div>
  {/if}
</div>

<style>
  .tv-list {
    position: absolute;
    top: 0;
    left: 0;
    right: 0;
    bottom: 0;
    overflow: hidden;
  }
  h1 {
    margin: 6rem 0 0 14rem;
    font-size: 4.8rem;
    font-weight: 700;
    color: #fff;
  }
  .account {
    margin: .6rem 0 0 14rem;
    font-size: 2.4rem;
    color: #9aa0a6;
  }
  .rows {
    position: absolute;
    top: 18rem;
    left: 0;
    right: 0;
    bottom: 0;
    padding-left: 6rem;
    overflow: hidden;
  }
  .end {
    height: 50rem;
  }
  .hint {
    width: 80rem;
    margin: 3rem 0 0 14rem;
    font-size: 2.8rem;
    line-height: 1.5;
    color: #c2c7cd;
  }
  .buttons {
    display: flex;
    margin: 4rem 0 0 14rem;
  }
  .button {
    display: flex;
    align-items: center;
    height: 6.4rem;
    padding: 0 3.2rem;
    border-radius: 1.2rem;
    background: rgba(255, 255, 255, .9);
    color: #0b0c0e;
    font-size: 2.6rem;
    font-weight: 600;
    outline: none;
    cursor: pointer;
  }
  .button span {
    margin-left: 1.4rem;
  }
  .button:focus {
    background: #fff;
    box-shadow: 0 0 0 .45rem #02a9ff !important;
  }
</style>
