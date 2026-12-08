<script context='module'>
  // Calendar: the episodes that air in the coming days, one row per day, in the order of their time. The anime of the
  // week come from the airing lists of the app (modules/anime/animeschedule.js), the series from TMDB, as in the PC
  // calendar (routes/SchedulePage.svelte). Loaded once for the session: it changes slowly.
  import { anilistClient } from '@/modules/anilist.js'
  import { nextAiring } from '@/modules/anime/anime.js'
  import { animeSchedule } from '@/modules/anime/animeschedule.js'
  import { tmdbClient } from '@/modules/tmdb.js'

  const DAYS = 7
  let loading = null

  async function fetchAnime () {
    const airingLists = await animeSchedule.subAiringLists.value
    const ids = [...new Set((airingLists || []).map(entry => entry?.id).filter(Boolean))]
    if (!ids.length) return []
    const res = await anilistClient.searchAllIDS({ id: ids, page: 1, perPage: 50 })
    if (!res?.data && res?.errors) throw res.errors[0]
    return res?.data?.Page?.media || []
  }

  async function fetchSeries () {
    const res = await tmdbClient.getSchedule(1)
    return res?.data?.Page?.media || []
  }

  /** The next airing of a title, or the one of today that already passed (a TMDB date is the day at midnight). */
  function airingOf (media, startOfToday) {
    const nodes = media?.airingSchedule?.nodes
    const next = nextAiring(nodes)
    if (next) return next
    return nodes?.filter(node => node.airingAt * 1000 >= startOfToday).sort((a, b) => a.airingAt - b.airingAt)[0]
  }

  // In English, as the rest of the interface (not the language of the TV).
  function dayName (date, index) {
    if (index === 0) return 'Today'
    if (index === 1) return 'Tomorrow'
    return date.toLocaleDateString('en-GB', { weekday: 'long', day: 'numeric', month: 'long' })
  }

  async function loadDays () {
    const [anime, series] = await Promise.all([fetchAnime().catch(() => []), fetchSeries().catch(() => [])])
    const today = new Date()
    today.setHours(0, 0, 0, 0)
    const days = Array.from({ length: DAYS }, (_, index) => {
      const date = new Date(today)
      date.setDate(today.getDate() + index)
      return { title: dayName(date, index), start: date.getTime(), entries: [] }
    })
    const seen = new Set()
    for (const media of [...anime, ...series]) {
      const key = (media?.isTmdb ? 'tmdb' : 'al') + media?.id
      if (!media || seen.has(key)) continue
      seen.add(key)
      const airing = airingOf(media, today.getTime())
      if (!airing) continue
      const at = airing.airingAt * 1000
      const day = Math.floor((at - today.getTime()) / 86_400_000)
      if (day < 0 || day >= DAYS) continue
      // TMDB gives the day only (midnight): no time then.
      const time = new Date(at)
      const hasTime = time.getHours() || time.getMinutes()
      const caption = `Episode ${airing.episode}${hasTime ? ' · ' + time.toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit' }) : ''}`
      days[day].entries.push({ media, caption, at })
    }
    for (const day of days) day.entries.sort((a, b) => a.at - b.at)
    return days.filter(day => day.entries.length)
  }

  function calendar () {
    if (!loading) {
      loading = loadDays().catch(error => {
        loading = null
        throw error
      })
    }
    return loading
  }
</script>

<script>
  import Row from './Row.svelte'
  import { rows } from './focus.js'

  const days = calendar()
</script>

<div class='tv-calendar' data-page use:rows>
  <h1>Calendar</h1>
  <div class='rows'>
    {#await days}
      <p class='hint'>Loading the episodes of the week…</p>
    {:then list}
      {#each list as day (day.start)}
        <Row title={day.title} entries={day.entries} />
      {:else}
        <p class='hint'>No episode found for the coming days.</p>
      {/each}
    {:catch}
      <p class='hint'>The calendar could not load. Open it again in a moment.</p>
    {/await}
    <div class='end'></div>
  </div>
</div>

<style>
  .tv-calendar {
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
  .rows {
    position: absolute;
    top: 15rem;
    left: 0;
    right: 0;
    bottom: 0;
    padding-left: 6rem;
    overflow: hidden;
  }
  .hint {
    margin: 2rem 0 0 8rem;
    font-size: 2.8rem;
    color: #c2c7cd;
  }
  .end {
    height: 50rem;
  }
</style>
