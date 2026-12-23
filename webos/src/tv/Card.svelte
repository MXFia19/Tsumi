<script>
  // A poster (or an episode picture, for the rows of new episodes) in a row of the TV interface. OK opens the details
  // page; an episode of a release row plays (its onclick sends 'play-anime', TvApp.svelte).
  import { createEventDispatcher } from 'svelte'
  import { Check } from 'lucide-svelte'
  import { click } from '@/modules/click.js'
  import { modal } from '@/modules/navigation.js'
  import { title, poster, backdrop } from './media.js'

  /** @type {any} */
  export let media
  /** An episode of a release row: { media, episode, episodeData, onclick } */
  export let episode = null
  /** A line under the title ("Episode 4", "18:30"...). */
  export let caption = ''
  /** Marked as already seen (the filmography of a person). */
  export let seen = false

  const dispatch = createEventDispatcher()

  function open () {
    if (episode?.onclick) episode.onclick()
    else modal.open(modal.ANIME_DETAILS, media)
  }

  $: image = episode ? (episode.episodeData?.image || backdrop(media)) : poster(media)
  $: progress = !episode && media?.mediaListEntry?.progress && media?.episodes ? Math.min(100, Math.round(media.mediaListEntry.progress / media.episodes * 100)) : 0
</script>

<div class='tv-card' class:wide={episode} data-item use:click={open} on:focus={() => dispatch('show', media)} aria-label={title(media)}>
  <div class='picture' style:background-color={media?.coverImage?.color || '#2a2e33'}>
    {#if image}<img src={image} alt='' loading='lazy' decoding='async' />{/if}
    {#if seen}<div class='badge'><Check size='2.4rem' strokeWidth='3' /></div>{/if}
    {#if progress && !seen}<div class='progress'><div style:width='{progress}%'></div></div>{/if}
  </div>
  <div class='name'>{title(media)}</div>
  {#if caption || episode}<div class='caption'>{caption || `Episode ${episode.episode}`}</div>{/if}
</div>

<style>
  .tv-card {
    flex: none;
    width: 21rem;
    outline: none;
    cursor: pointer;
  }
  .tv-card.wide {
    width: 36rem;
  }
  .picture {
    position: relative;
    width: 100%;
    height: 31.5rem; /* 2:3 (no aspect-ratio before Chromium 88: webOS 6) */
    border-radius: 1rem;
    overflow: hidden;
    transition: transform .15s ease-out, box-shadow .15s ease-out;
  }
  .wide .picture {
    height: 20.25rem;
  }
  img {
    width: 100%;
    height: 100%;
    object-fit: cover;
    display: block;
  }
  .tv-card:focus .picture {
    transform: scale(1.08);
    box-shadow: 0 0 0 .45rem #fff, 0 1.2rem 3rem rgba(0, 0, 0, .6);
  }
  .progress {
    position: absolute;
    left: 1rem;
    right: 1rem;
    bottom: 1rem;
    height: .6rem;
    border-radius: .2rem;
    background: rgba(255, 255, 255, .3);
  }
  .progress div {
    height: 100%;
    border-radius: .2rem;
    background: #fff;
  }
  .badge {
    position: absolute;
    top: 1rem;
    right: 1rem;
    display: flex;
    padding: .6rem;
    border-radius: 50%;
    background: #fff;
    color: #0b0c0e;
  }
  .name {
    margin-top: 1.4rem;
    font-size: 2.3rem;
    line-height: 1.3;
    color: #c9cdd2;
    display: -webkit-box;
    -webkit-line-clamp: 2;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }
  .tv-card:focus .name {
    color: #fff;
  }
  .caption {
    margin-top: .4rem;
    font-size: 2rem;
    color: #8a9099;
    display: -webkit-box;
    -webkit-line-clamp: 2;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }
  /* Its own focus style: not the ring of css.css (*:focus-visible). */
  .tv-card:focus {
    box-shadow: none !important;
  }
</style>
