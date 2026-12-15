<script>
  import { Clock, BookmarkCheck, Heart } from 'lucide-svelte'
  import { click } from '@/modules/click.js'
  import { library } from '@/modules/library/store.js'
  import { entryOf, isTrackable, toggleWatchLater, toggleFavourite } from '@/modules/library/library.js'

  /**
   * "Watch Later" and "Favourite" of a movie or a series of TMDB (modules/library): details, preview of a card, banner.
   * Anime have theirs on AniList (Scoring.svelte).
   */
  export let media
  /** Classes of each button: every place has its own size and spacing. */
  export let buttonClass = 'btn bg-dark-light btn-square ml-10'
  export let placement = 'top'

  $: entry = entryOf(media, $library)
  $: planned = entry?.status === 'PLANNING'
  $: favourite = !!entry?.favourite
  $: laterTip = planned ? 'Remove from Watch Later' : 'Watch Later'
  $: favouriteTip = favourite ? 'Unfavourite' : 'Favourite'
</script>

{#if isTrackable(media)}
  <!-- A title already started has its status in the list editor. -->
  {#if !entry?.status || planned}
    <button type='button' class='{buttonClass} d-flex align-items-center justify-content-center shadow-none border-0' data-toggle='tooltip' data-placement={placement} data-target-breakpoint='md' data-title={laterTip} aria-label={laterTip} aria-pressed={planned} use:click={() => toggleWatchLater(media)}>
      {#if planned}
        <BookmarkCheck size='1.7rem' color='var(--tertiary-color)' />
      {:else}
        <Clock size='1.7rem' />
      {/if}
    </button>
  {/if}
  <button type='button' class='{buttonClass} d-flex align-items-center justify-content-center shadow-none border-0' data-toggle='tooltip' data-placement={placement} data-target-breakpoint='md' data-title={favouriteTip} aria-label={favouriteTip} aria-pressed={favourite} use:click={() => toggleFavourite(media)}>
    <Heart color={favourite ? 'var(--tertiary-color)' : 'currentColor'} fill={favourite ? 'var(--tertiary-color)' : 'transparent'} size='1.7rem' />
  </button>
{/if}
