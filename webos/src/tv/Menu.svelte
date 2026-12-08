<script>
  // The menu of the TV interface, on the left: icons, with their names when the menu has the focus. OK opens the page,
  // → goes back into it (focus.js). The profile at the bottom opens the profile window (sign-in, Components/Profiles).
  // While an episode is loaded and its player is closed (Back from the player), Now playing goes back to it.
  import { tick } from 'svelte'
  import { House, Search, Bookmark, CalendarDays, Users, Settings, User, Play } from 'lucide-svelte'
  import { click } from '@/modules/click.js'
  import { page, modal } from '@/modules/navigation.js'
  import { alToken, malToken } from '@/modules/settings.js'
  import { nowPlaying } from '@/components/MediaHandler.svelte'
  import { menu, focusPage } from './focus.js'
  import { LIST_PAGE } from './pages.js'

  const entries = [
    { label: 'Home', icon: House, value: page.HOME },
    { label: 'Search', icon: Search, value: page.SEARCH },
    { label: 'My list', icon: Bookmark, value: LIST_PAGE },
    { label: 'Calendar', icon: CalendarDays, value: page.SCHEDULE },
    { label: 'Watch Together', icon: Users, value: page.WATCH_TOGETHER },
    { label: 'Settings', icon: Settings, value: page.SETTINGS }
  ]

  /** Open a page and go into it, when it has something to focus already. */
  async function open (value) {
    page.navigateTo(value)
    await tick()
    requestAnimationFrame(() => focusPage())
  }

  $: playing = $nowPlaying && Object.keys($nowPlaying).length > 0

  const viewer = (alToken || malToken)?.viewer?.data?.Viewer
  const avatar = viewer?.avatar?.medium || viewer?.avatar?.large || viewer?.picture
</script>

<nav class='tv-menu' data-menu use:menu>
  <!-- The launcher icon (130 px), not icon_filled.png (2000 px: 16 MB once decoded, for a 44 px logo). -->
  <div class='logo'><img src='./largeIcon.png' alt='' /><span>Tsumi</span></div>
  <div class='entries'>
    {#each entries as entry (entry.value)}
      <div class='entry' data-item aria-current={$page === entry.value ? 'page' : undefined} use:click={() => open(entry.value)}>
        <svelte:component this={entry.icon} size='3.2rem' strokeWidth='2' /><span>{entry.label}</span>
      </div>
    {/each}
    {#if playing}
      <div class='entry now' data-item use:click={() => page.navigateTo(page.PLAYER)}>
        <Play size='3.2rem' strokeWidth='2' fill='currentColor' /><span>Now playing</span>
      </div>
    {/if}
  </div>
  <div class='entry profile' data-item use:click={() => modal.open(modal.PROFILE)}>
    {#if avatar}<img class='avatar' src={avatar} alt='' />{:else}<User size='3.2rem' strokeWidth='2' />{/if}
    <span>{viewer?.name || 'Log in'}</span>
  </div>
</nav>

<style>
  .tv-menu {
    position: fixed;
    top: 0;
    bottom: 0;
    left: 0;
    z-index: 20;
    width: 10rem;
    display: flex;
    flex-direction: column;
    padding: 3.5rem 0 3.5rem 1.6rem;
    background: linear-gradient(90deg, rgba(10, 11, 13, .95) 0%, rgba(10, 11, 13, .75) 70%, transparent 100%);
    transition: width .2s ease-out, background .2s ease-out;
    overflow: hidden;
    white-space: nowrap;
  }
  .tv-menu:focus-within {
    width: 34rem;
    background: rgba(10, 11, 13, .97);
    box-shadow: 1rem 0 4rem rgba(0, 0, 0, .6);
  }
  .logo {
    display: flex;
    align-items: center;
    height: 6.4rem;
    padding-left: 1.2rem;
    font-size: 3rem;
    font-weight: 700;
    color: #fff;
  }
  .logo img {
    flex: none;
    width: 4.4rem;
    height: 4.4rem;
    margin-right: 2rem;
  }
  .entries {
    flex: 1;
    display: flex;
    flex-direction: column;
    justify-content: center;
  }
  .entry {
    display: flex;
    align-items: center;
    height: 7rem;
    margin: .4rem 1.6rem .4rem 0;
    padding-left: 1.8rem;
    border-radius: 1.2rem;
    color: #9aa0a6;
    font-size: 2.8rem;
    outline: none;
    cursor: pointer;
  }
  /* The labels take no room from the icons while the menu is narrow. */
  .entry :global(svg), .avatar {
    flex: none;
  }
  .entry span, .logo span {
    margin-left: 2.4rem;
    opacity: 0;
    transition: opacity .15s ease-out;
  }
  .logo span {
    margin-left: 0;
  }
  .tv-menu:focus-within .entry span, .tv-menu:focus-within .logo span {
    opacity: 1;
  }
  .entry.now {
    color: #02a9ff;
  }
  .entry[aria-current='page'] {
    color: #fff;
  }
  .entry:focus {
    background: #fff;
    color: #0b0c0e;
  }
  .avatar {
    width: 3.6rem;
    height: 3.6rem;
    margin-left: -.2rem;
    border-radius: 50%;
    object-fit: cover;
  }
  /* Its own focus style: not the ring of css.css (*:focus-visible). */
  .entry:focus {
    box-shadow: none !important;
  }
</style>
