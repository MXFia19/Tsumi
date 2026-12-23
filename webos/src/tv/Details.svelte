<script>
  // The details of a title in the TV interface: a whole page, over the others, for the details "modal" of the app
  // ($modal[modal.ANIME_DETAILS], opened from anywhere: rows, search, notifications, the player). A layer of the modal
  // stack (modules/modalstack.js): the remote stays in it, Back closes it (navigation history), and the windows of the
  // playback (sources, servers) open above it. OK on Watch plays the next episode (modules/anime/anime.js playMedia).
  // The episodes: numbers, titles and pictures from the episode metadata (AniList mappings, else Kitsu); for TMDB shows,
  // the seasons of TMDB. Long series come in ranges of 50. Spoiler protection (Settings > Interface) hides the synopsis,
  // and the pictures and titles of the episodes after the progress, as the details of the PC app do. In a Watch Together
  // lobby, Add to Up next queues the episode Watch would play (as the details of the PC app). Below the episodes, the cast
  // and crew: OK on a name opens the page of the person (Person.svelte).
  import { Play, Plus, ListVideo, Check, ListPlus } from 'lucide-svelte'
  import { toast } from 'svelte-sonner'
  import { click } from '@/modules/click.js'
  import { modal } from '@/modules/navigation.js'
  import { modalLayer } from '@/modules/modalstack.js'
  import { mediaCache, cachedCopy } from '@/modules/cache.js'
  import { playMedia, setStatus, getMediaMaxEp, getEpisodeMetadataForMedia } from '@/modules/anime/anime.js'
  import { liveAnimeProgress } from '@/modules/anime/animeprogress.js'
  import { playAnime } from '@/modals/extension/ExtensionModal.svelte'
  import { tmdbClient } from '@/modules/tmdb.js'
  import Helper from '@/modules/helper.js'
  import { settings } from '@/modules/settings.js'
  import { hidesEpisode, hidesMedia, SPOILER_TEXT } from '@/modules/spoilers.js'
  import { state as w2gState, queueEpisode, queueResultText } from '@/routes/w2g/components/session.js'
  import { isTrackable, toggleWatchLater, episodeToPlay } from '@/modules/library/library.js'
  import PersonCard from './PersonCard.svelte'
  import { row, rows } from './focus.js'
  import { title, plain, facts, backdrop, poster, watchLabel, nextEpisode } from './media.js'

  /** @type {any} */
  export let media

  const RANGE = 50

  $: current = cachedCopy(media, $mediaCache) || media
  $: isTmdb = !!(current?.isTmdb || typeof current?.id === 'string')
  $: progress = liveAnimeProgress(current?.id)
  $: watched = current?.mediaListEntry?.progress || 0
  // Movies and series of TMDB are kept in the library of this TV (modules/library).
  $: tracked = isTrackable(current)
  $: planned = tracked && current?.mediaListEntry?.status === 'PLANNING'
  $: canAdd = !current?.mediaListEntry && (tracked || (!isTmdb && Helper.isAuthorized()))

  let episodes = []
  let loading = true
  let range = 0
  let generation = 0
  /** @type {import('@/modules/people/logic.js').Person[]} */
  let people = []

  async function animeEpisodes (media) {
    if (media.status === 'NOT_YET_RELEASED') return []
    const count = Math.max(getMediaMaxEp(media, true) || 0, 1)
    const meta = await getEpisodeMetadataForMedia(media).catch(() => null) || {}
    return Array.from({ length: count }, (_, i) => {
      const number = i + 1
      const data = meta[number] || meta[String(number)]
      return { number, play: number, title: data?.title?.en || data?.title?.['x-jat'] || null, image: data?.image || null }
    })
  }

  async function tmdbEpisodes (media) {
    if (media.format === 'MOVIE') return []
    const details = await tmdbClient.getDetails(media.idTmdb, 'tv').catch(() => null)
    const list = []
    for (const season of details?.seasons || []) {
      if (!season.season_number) continue // the specials
      const eps = await tmdbClient.getSeasonEpisodes(media.idTmdb, season.season_number).catch(() => [])
      for (const ep of eps || []) {
        list.push({
          number: list.length + 1,
          play: { number: list.length + 1, season: season.season_number, localEpisode: ep.episode },
          title: (details.numberOfSeasons > 1 ? `S${season.season_number} E${ep.episode} · ` : '') + (ep.title || `Episode ${ep.episode}`),
          image: ep.image || null
        })
      }
    }
    return list
  }

  async function load (media) {
    const token = ++generation
    loading = true
    episodes = []
    people = []
    const list = await (typeof media.id === 'string' || media.isTmdb ? tmdbEpisodes(media) : animeEpisodes(media)).catch(() => [])
    if (token !== generation) return
    episodes = list
    // Asked after the episodes: what the page is opened for comes first.
    tmdbClient.getPeople(media).catch(() => []).then(list => { if (token === generation) people = list })
    range = Math.min(Math.floor((nextEpisode(media) - 1) / RANGE), Math.max(Math.ceil(list.length / RANGE) - 1, 0))
    loading = false
  }

  let loadedKey
  $: if (current && `${current.id}:${current.format}` !== loadedKey) {
    loadedKey = `${current.id}:${current.format}`
    load(current)
  }

  $: ranges = Array.from({ length: Math.ceil(episodes.length / RANGE) }, (_, i) => ({ index: i, from: i * RANGE + 1, to: Math.min((i + 1) * RANGE, episodes.length) }))
  $: shownEpisodes = episodes.slice(range * RANGE, (range + 1) * RANGE)

  function pickRange (index) {
    range = index
  }

  function close () {
    modal.close(modal.ANIME_DETAILS)
  }

  async function addToList () {
    if (tracked) toggleWatchLater(current)
    else await setStatus('PLANNING', {}, current)
  }

  /** Watch Together: the episode Watch would play, in Up next (modals/details/DetailsModal.svelte addToW2GQueue). */
  async function addToQueue () {
    const { status, progress } = current?.mediaListEntry || {}
    if (tracked) {
      const episode = status && status !== 'COMPLETED' ? await episodeToPlay(current) : 1
      return toast('Watch Together', { description: queueResultText(queueEpisode(current, episode, title(current))) })
    }
    const next = progress && status !== 'COMPLETED' ? progress + 1 : 1
    const max = getMediaMaxEp(current, true)
    toast('Watch Together', { description: queueResultText(queueEpisode(current, { number: max ? Math.min(max, next) : next }, title(current))) })
  }

</script>

<div class='tv-details' role='dialog' aria-modal='true' aria-label={title(current)}
  use:modalLayer={{ open: true, close, priority: modal.priority(modal.ANIME_DETAILS) }} use:rows>
  <div class='backdrop' style:background-image={backdrop(current) ? `url("${backdrop(current)}")` : 'none'}></div>
  <div class='content'>
    <div class='head'>
      {#if poster(current)}<img class='poster' src={poster(current)} alt='' />{/if}
      <div class='info'>
        <h1>{title(current)}</h1>
        <div class='facts'>{facts(current)}</div>
        {#if current?.genres?.length}<div class='genres'>{current.genres.join(' · ')}</div>{/if}
        {#if current?.nextAiringEpisode?.airingAt}
          <div class='airing'>Episode {current.nextAiringEpisode.episode} airs {new Date(current.nextAiringEpisode.airingAt * 1000).toLocaleString('en-GB', { weekday: 'long', hour: '2-digit', minute: '2-digit' })}</div>
        {/if}
        <p class='description'>{current?.description && hidesMedia('synopsis', current, $settings) ? SPOILER_TEXT : plain(current?.description)}</p>
        <div class='buttons' data-row use:row>
          <div class='button primary' data-item data-autofocus use:click={() => playMedia(current)}><Play size='3rem' fill='currentColor' /><span>{watchLabel(current)}</span></div>
          {#if canAdd}
            <div class='button' data-item use:click={addToList}><Plus size='3rem' /><span>{tracked ? 'Watch later' : 'Add to my list'}</span></div>
          {:else if planned}
            <div class='button' data-item use:click={addToList}><Check size='3rem' /><span>In Watch later</span></div>
          {:else if current?.mediaListEntry}
            <div class='button quiet'><Check size='3rem' /><span>On your list{watched ? ` · ${watched}${current.episodes ? ` / ${current.episodes}` : ''}` : ''}</span></div>
          {/if}
          <div class='button' data-item use:click={() => playAnime(current, nextEpisode(current), true)}><ListVideo size='3rem' /><span>Choose the source</span></div>
          {#if $w2gState && current?.status !== 'NOT_YET_RELEASED'}
            <div class='button' data-item use:click={addToQueue}><ListPlus size='3rem' /><span>Add to Up next</span></div>
          {/if}
        </div>
      </div>
    </div>

    {#if ranges.length > 1}
      <div class='ranges' data-row use:row>
        {#each ranges as r (r.index)}
          <div class='range' class:selected={r.index === range} data-item data-last={r.index === range ? 'true' : undefined} use:click={() => pickRange(r.index)}>{r.from}–{r.to}</div>
        {/each}
      </div>
    {/if}

    {#if loading}
      <div class='note'>Loading the episodes…</div>
    {:else if shownEpisodes.length}
      <h2>Episodes</h2>
      {#key range}
        <div class='episodes' data-row use:row>
          {#each shownEpisodes as episode (episode.number)}
            {@const hideImage = hidesEpisode('episodeImage', current, episode.number, $settings)}
            {@const shownTitle = hidesEpisode('episodeTitle', current, episode.number, $settings) ? null : episode.title}
            <div class='episode' class:seen={episode.number <= watched} data-item data-last={episode.number === nextEpisode(current) ? 'true' : undefined}
              use:click={() => playAnime(current, episode.play)}>
              <div class='thumb' style:background-image={(!hideImage && episode.image) || backdrop(current) ? `url("${(!hideImage && episode.image) || backdrop(current)}")` : 'none'}>
                {#if episode.number <= watched}<div class='badge'><Check size='2.4rem' strokeWidth='3' /></div>{/if}
                {#if $progress?.[episode.number] && !(episode.number <= watched)}<div class='bar'><div style:width='{Math.min($progress[episode.number], 100)}%'></div></div>{/if}
              </div>
              <div class='number'>Episode {episode.number}</div>
              {#if shownTitle}<div class='name'>{shownTitle}</div>{/if}
            </div>
          {/each}
        </div>
      {/key}
    {/if}

    {#if people?.length}
      <h2>Cast & Crew</h2>
      <div class='episodes' data-row use:row>
        {#each people as person (person.id)}<PersonCard {person} />{/each}
      </div>
    {/if}
  </div>
</div>

<style>
  .tv-details {
    position: fixed;
    top: 0;
    left: 0;
    right: 0;
    bottom: 0;
    z-index: 40;
    background: #0b0c0e;
    overflow: hidden;
  }
  .backdrop {
    position: absolute;
    top: 0;
    right: 0;
    width: 70%;
    height: 70rem;
    background-size: cover;
    background-position: center 20%;
    opacity: .45;
    -webkit-mask-image: linear-gradient(90deg, transparent 0%, #000 40%), linear-gradient(0deg, transparent 0%, #000 45%);
    -webkit-mask-composite: source-in;
  }
  .content {
    position: relative;
    height: 100%;
    overflow: hidden;
    padding: 7rem 0 0;
  }
  .head {
    display: flex;
    padding: 0 10rem;
  }
  .poster {
    flex: none;
    width: 26rem;
    height: 39rem;
    margin-right: 5rem;
    border-radius: 1.2rem;
    object-fit: cover;
    box-shadow: 0 1.5rem 4rem rgba(0, 0, 0, .6);
  }
  .info {
    min-width: 0;
    max-width: 110rem;
  }
  h1 {
    margin: 0;
    font-size: 6rem;
    font-weight: 700;
    line-height: 1.1;
    color: #fff;
    display: -webkit-box;
    -webkit-line-clamp: 2;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }
  .facts {
    margin-top: 1.4rem;
    font-size: 2.6rem;
    color: #d0d4d9;
  }
  .genres, .airing {
    margin-top: .6rem;
    font-size: 2.4rem;
    color: #9aa0a6;
  }
  .airing {
    color: #7cc7ff;
  }
  .description {
    margin: 1.6rem 0 0;
    font-size: 2.3rem;
    line-height: 1.45;
    color: #c2c7cd;
    white-space: pre-line;
    display: -webkit-box;
    -webkit-line-clamp: 4;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }
  .buttons {
    display: flex;
    margin-top: 2.6rem;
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
    white-space: nowrap;
  }
  .button span {
    margin-left: 1.4rem;
  }
  .button.primary {
    background: rgba(255, 255, 255, .9);
    color: #0b0c0e;
  }
  .button.quiet {
    background: transparent;
    color: #9aa0a6;
  }
  .button:focus {
    background: #fff;
    color: #0b0c0e;
    box-shadow: 0 0 0 .45rem #02a9ff !important;
  }
  .ranges {
    display: flex;
    margin: 3.4rem 0 0;
    padding: 1rem 10rem;
    overflow: hidden;
  }
  .range {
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
  .range.selected {
    background: rgba(255, 255, 255, .28);
    color: #fff;
  }
  .range:focus {
    background: #fff;
    color: #0b0c0e;
  }
  h2 {
    margin: 2.6rem 0 0 10rem;
    font-size: 3rem;
    font-weight: 600;
    color: #fff;
  }
  .note {
    margin: 4rem 10rem 0;
    font-size: 2.4rem;
    color: #9aa0a6;
  }
  .episodes {
    display: flex;
    overflow: hidden;
    padding: 2.4rem 10rem 4rem;
    scroll-padding: 0 10rem;
  }
  .episode {
    flex: none;
    width: 36rem;
    margin-right: 3rem;
    outline: none;
    cursor: pointer;
  }
  .thumb {
    position: relative;
    height: 20.25rem;
    border-radius: 1rem;
    background-color: #22262b;
    background-size: cover;
    background-position: center;
    transition: transform .15s ease-out, box-shadow .15s ease-out;
  }
  .episode:focus .thumb {
    transform: scale(1.06);
    box-shadow: 0 0 0 .45rem #fff, 0 1.2rem 3rem rgba(0, 0, 0, .6);
  }
  .seen .thumb {
    opacity: .55;
  }
  .episode.seen:focus .thumb {
    opacity: 1;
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
  .bar {
    position: absolute;
    left: 1rem;
    right: 1rem;
    bottom: 1rem;
    height: .6rem;
    border-radius: .3rem;
    background: rgba(255, 255, 255, .3);
  }
  .bar div {
    height: 100%;
    border-radius: .3rem;
    background: #fff;
  }
  .number {
    margin-top: 1.4rem;
    font-size: 2.2rem;
    color: #9aa0a6;
  }
  .name {
    margin-top: .3rem;
    font-size: 2.3rem;
    color: #e8eaed;
    display: -webkit-box;
    -webkit-line-clamp: 2;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }
  .episode:focus .name, .episode:focus .number {
    color: #fff;
  }
  /* Its own focus style: not the ring of css.css (*:focus-visible). */
  .episode:focus, .range:focus {
    box-shadow: none !important;
  }
</style>
