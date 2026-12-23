<script context='module'>
  // Root of the TV interface, in place of common/App.svelte in the webOS build. It does what App.svelte does for the
  // rest of the app (titles opened from a notification or a link, the release alerts, Back through the app's history,
  // the windows of the extensions and of the sign-in, the player), and shows the TV pages around a menu on the left.
  // bridge.js and anilist.js first, as in App.svelte: tmdb.js before anilist.js leaves the app blank.
  import { IPC } from '@/modules/bridge.js'
  import { anilistClient } from '@/modules/anilist.js'
  import { page, modal, destroyHistory, enableHistory } from '@/modules/navigation.js'
  import { movieMedia, startMovieAlerts } from '@/modules/moviealerts.js'
  import { libraryMedia, startLibrary } from '@/modules/library/library.js'
  import { toast } from 'svelte-sonner'

  async function handleAnime (detail) {
    IPC.emit('window-show')
    if (typeof detail?.id === 'string' && detail.id.startsWith('tmdb-')) {
      const movie = libraryMedia(detail.id, detail.format) || await movieMedia(detail.id).catch(() => null)
      if (!movie) return toast.error('Could not open this title', { description: 'TMDB did not answer, try again later.' })
      modal.close(modal.ANIME_DETAILS)
      modal.open(modal.ANIME_DETAILS, movie)
      return
    }
    modal.close(modal.ANIME_DETAILS)
    const foundMedia = (await anilistClient.searchIDSingle(!detail.mal ? { id: detail.id } : { idMal: detail.id })).data.Media
    if (foundMedia) modal.open(modal.ANIME_DETAILS, foundMedia)
  }
  IPC.on('open-anime', handleAnime)
  window.addEventListener('open-anime', (event) => handleAnime(event.detail))
  IPC.on('schedule', () => page.navigateTo(page.SCHEDULE))
  startMovieAlerts()
  startLibrary()
  // Loaded last: it needs tmdb.js, which leaves the app blank when it loads before the rest of its import cycle.
  import('@/modules/library/sync.js').then(({ startLibrarySync }) => startLibrarySync())
</script>

<script>
  import { onMount, onDestroy, tick } from 'svelte'
  import { Toaster } from 'svelte-sonner'
  import { mediaCache } from '@/modules/cache.js'
  import { isValidNumber } from '@/modules/util.js'
  import { playMedia } from '@/modules/anime/anime.js'
  import ExtensionModal, { playAnime } from '@/modals/extension/ExtensionModal.svelte'
  import SoraResultModal from '@/modals/SoraResultModal.svelte'
  import DefaultLoadingModal from '@/modals/extension/DefaultLoadingModal.svelte'
  import ServerSelectorModal from '@/modals/extension/ServerSelectorModal.svelte'
  import NotificationsModal from '@/modals/NotificationsModal.svelte'
  import Profiles from '@/components/Profiles.svelte'
  import MediaHandler from '@/components/MediaHandler.svelte'
  import YearReview from '@/routes/yearreview/YearReview.svelte'
  import Menu from './Menu.svelte'
  import Home from './Home.svelte'
  import Search from './Search.svelte'
  import MyList from './MyList.svelte'
  import Calendar from './Calendar.svelte'
  import Settings from './Settings.svelte'
  import WatchTogether from './WatchTogether.svelte'
  import PlayerPanel from './w2g/PlayerPanel.svelte'
  import Details from './Details.svelte'
  import Person from './Person.svelte'
  import { yearReviewView } from '@/modules/yearreview/yearreview.js'
  // The theme of the windows of the PC app (profile, extensions, player): the PC Settings page loaded it, the TV has its own.
  import '@/modules/themes.js'
  import { topLayer } from '@/modules/modalstack.js'
  import { LIST_PAGE } from './pages.js'
  import { focusItem, focusPage } from './focus.js'

  IPC.emit('main-ready')

  // An episode asked from elsewhere (a notification, a release row, Discord): as the details window of the PC app
  // (DetailsModal.svelte), the episode given, or the one after the progress.
  function handlePlay (id, episode) {
    const cachedMedia = mediaCache.value[id]
    if (!cachedMedia) return
    const progress = cachedMedia.mediaListEntry?.progress
    const desired = isValidNumber(episode) || (typeof episode === 'object' && isValidNumber(episode?.number)) ? episode : progress ? progress + 1 : progress
    if (desired) return playAnime(cachedMedia, desired)
    if (cachedMedia.status === 'NOT_YET_RELEASED' && !cachedMedia.isTmdb) return
    playMedia(cachedMedia)
  }
  IPC.on('play-anime', (id, episode) => handlePlay(id, episode))
  window.addEventListener('play-anime', (event) => handlePlay(event.detail.id, event.detail.episode))

  onMount(() => enableHistory())
  onDestroy(() => destroyHistory())

  // Back to a page (from the search, from My list...): the control focused there went with the page left, the focus goes
  // into the page shown. (The home page focuses its first title itself once its rows load.)
  let focusTimer
  async function enterPage (shown) {
    await tick()
    clearTimeout(focusTimer)
    focusTimer = setTimeout(() => {
      const active = document.activeElement
      if (!active || active === document.body || !active.isConnected) focusPage()
    }, shown === page.HOME ? 4000 : 150) // Home: only if its first row is that slow, else a lower row would take the focus
  }
  $: enterPage($page)
  onDestroy(() => clearTimeout(focusTimer))

  // The profile window and the Year in Review give the focus back to what opened them, unless it is gone: the Year in
  // Review button was in the profile window, closed as the Year in Review opens. Then the focus goes back to the profile
  // entry of the menu, where both were opened from (with no focus, the arrows of the remote do nothing).
  let reviewOpen = false
  let rescueTimer
  function rescueFocus () {
    clearTimeout(rescueTimer)
    rescueTimer = setTimeout(() => {
      if (reviewOpen) return
      const active = document.activeElement
      if (active && active !== document.body && active.isConnected && active.getClientRects().length && getComputedStyle(active).visibility !== 'hidden') return
      if (!focusItem(document.querySelector('[data-menu] .profile'))) focusPage()
    }, 250)
  }
  onDestroy(yearReviewView.subscribe(value => {
    if (reviewOpen && !value.open) rescueFocus()
    reviewOpen = value.open
  }))
  let profileWasOpen = false
  $: {
    const profileOpen = !!$modal[modal.PROFILE]
    if (profileWasOpen && !profileOpen) rescueFocus()
    profileWasOpen = profileOpen
  }
  onDestroy(() => clearTimeout(rescueTimer))

  // The Year in Review has nothing to focus under its toolbar: ↑ / ↓ of the remote scroll it, as long as there is more
  // to see that way (else they would stay on its year list, the D-pad having nowhere to go). Before click.js and the
  // select (window, capture phase).
  function scrollReview (event) {
    if (event.key !== 'ArrowDown' && event.key !== 'ArrowUp') return
    if (!topLayer()?.matches('.year-review')) return
    const scroller = document.querySelector('.year-review .scroller')
    if (!scroller) return
    const down = event.key === 'ArrowDown'
    const room = down ? scroller.scrollHeight - scroller.clientHeight - scroller.scrollTop : scroller.scrollTop
    if (room < 2) return
    event.preventDefault()
    event.stopImmediatePropagation()
    scroller.scrollBy({ top: (down ? 1 : -1) * scroller.clientHeight * 0.6, behavior: 'smooth' })
  }
  onMount(() => {
    window.addEventListener('keydown', scrollReview, true)
    return () => window.removeEventListener('keydown', scrollReview, true)
  })

  $: details = $modal[modal.ANIME_DETAILS]?.data
  /** Page of an actor, a director..., over the details. */
  $: person = $modal[modal.PERSON]
  $: playing = $page === page.PLAYER && !details && !person
</script>

<div class='tv-app' class:playing>
  {#if !playing}<Menu />{/if}
  <main class='tv-page'>
    {#if $page === page.HOME}
      <Home />
    {:else if $page === page.SEARCH}
      <Search />
    {:else if $page === LIST_PAGE}
      <MyList />
    {:else if $page === page.SCHEDULE}
      <Calendar />
    {:else if $page === page.SETTINGS}
      <Settings />
    {:else if $page === page.WATCH_TOGETHER}
      <WatchTogether />
    {/if}
  </main>
  {#if details}
    {#key details}<Details media={details} />{/key}
  {/if}
  {#if person}
    {#key person.openedAt}<Person opened={person} />{/key}
  {/if}
</div>

<!-- Always there: it holds the episode being played. Shown on the player page only (no miniplayer on the TV). -->
<div class='tv-player' class:shown={playing}>
  <MediaHandler miniplayer={false} releaseHidden />
  <!-- Watch Together with the remote, over the player: the panel of the lobby, the questions waiting for an answer. -->
  <div class='tv-w2g-layer'><PlayerPanel shown={playing} /></div>
</div>

<div class='tv-windows'>
  <Toaster visibleToasts={2} position='top-right' theme='dark' richColors duration={8_000} />
  <ExtensionModal />
  <SoraResultModal />
  <DefaultLoadingModal />
  <ServerSelectorModal />
  <NotificationsModal />
  <Profiles />
  <!-- Opened by the Year in Review button of the profile window. -->
  <YearReview />
</div>

<style>
  :global(body) {
    background: #0b0c0e;
  }
  .tv-app {
    position: fixed;
    top: 0;
    left: 0;
    right: 0;
    bottom: 0;
    background: #0b0c0e;
    color: #fff;
    overflow: hidden;
  }
  .tv-app.playing {
    visibility: hidden;
  }
  .tv-page {
    position: absolute;
    top: 0;
    left: 0;
    right: 0;
    bottom: 0;
  }
  .tv-player {
    position: fixed;
    top: 0;
    left: 0;
    right: 0;
    bottom: 0;
    z-index: 50;
    background: #000;
    visibility: hidden;
    pointer-events: none;
  }
  .tv-player.shown {
    visibility: visible;
    pointer-events: auto;
  }
  .tv-w2g-layer {
    position: relative;
    z-index: 70;
  }
  /* The Watch Together panel and questions of the PC player, made for a mouse: the TV shows its own panel
     (w2g/PlayerPanel.svelte), which opens and closes the PC one with it. */
  .tv-player :global(.w2g-prompts),
  .tv-player :global(.w2g-panel) {
    display: none !important;
  }
  /* Its button, sized for a TV and drawn as the other buttons of the TV when the remote is on it. */
  .tv-player :global(.w2g-toggle) {
    width: 6.4rem;
    height: 6.4rem;
  }
  .tv-player :global(.w2g-toggle svg) {
    width: 3.2rem;
    height: 3.2rem;
  }
  .tv-player :global(.w2g-toggle:focus) {
    background: #fff;
    color: #0b0c0e;
    box-shadow: 0 0 0 .45rem #02a9ff !important;
  }
  /* The card of the sleep timer, read from the couch. */
  .tv-player :global(.sleep-card) {
    transform: scale(1.5);
    transform-origin: bottom left;
  }
  /* The PC player leaves room for its sidebar: there is none here. */
  .tv-player :global(.player) {
    padding-left: 0 !important;
  }
  /* Above the pages, the details page and the player. The whole screen, as the content of the PC app is for them (the
     soft windows, like the profile, fill their parent): the windows take the pointer of the Magic Remote, not the
     empty screen around them (a closed soft window is visibility: hidden). */
  .tv-windows {
    position: fixed;
    top: 0;
    left: 0;
    right: 0;
    bottom: 0;
    z-index: 60;
    pointer-events: none;
  }
  .tv-windows > :global(*) {
    pointer-events: auto;
  }
  /* The profile window (sign-in): sized for a desk, larger for a TV. */
  .tv-windows :global(#profiles_modal .modal-soft-dialog > div) {
    transform: scale(1.6);
  }
  /* No scrollbar (scrollbar-width: none comes with Chromium 121). */
  .tv-windows :global(#profiles_modal .scroll-container::-webkit-scrollbar) {
    display: none;
  }
  /* color-mix() comes with Chromium 111 (webOS 23 has 94): without it, the backgrounds of the Year in Review and of its
     button are dropped, and the page shows through. Plain colors there. */
  @supports not (color: color-mix(in srgb, red 50%, blue)) {
    .tv-windows :global(.year-review) {
      background: #0e0f13;
    }
    .tv-windows :global(.yr-button) {
      background: var(--dark-color-light);
    }
  }
  /* The toasts are sized for a desk: larger for a TV. */
  .tv-windows :global([data-sonner-toaster]) {
    zoom: 1.6;
  }
</style>
