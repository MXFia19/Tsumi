<script>
  import HomeSection from '@/routes/home/components/HomeSection.svelte'

  /** Suggestions of Home (modules/foryou/sections.js): hidden while there is nothing to suggest. */
  export let opts
  export let lastEpisode = false

  const { preview, forYou } = opts
  const { changes } = forYou
  let failed = false
  let latest = 0

  // HomeSection loads the row when it nears the screen. Once loaded, it follows the lists: a title just added to one
  // leaves the row, a new rating brings others.
  $: follow($changes)
  function follow (state) {
    if (!state || state === forYou.shown) return
    const loaded = preview.value && forYou.shown
    forYou.shown = state
    if (loaded) settle(opts.load())
  }

  $: if ($preview?.some(card => typeof card.data?.then === 'function')) settle($preview)
  /** The cards once found, without the empty ones. The ones shown stay until then: the row does not blink. */
  async function settle (cards) {
    const token = ++latest
    try {
      const medias = await Promise.all(cards.map(card => card.data))
      if (token === latest) preview.value = cards.map((card, index) => ({ ...card, data: medias[index] })).filter(card => card.data)
    } catch (error) {
      if (token !== latest) return
      // No answer: what is already there stays, else the row tries again at the next visit of Home.
      failed = !preview.value?.some(card => card.data && typeof card.data.then !== 'function')
      if (failed) preview.value = undefined
      forYou.shown = null
    }
  }
</script>

{#if $changes && !failed && (!$preview || $preview.length)}
  <HomeSection {opts} {lastEpisode} />
{/if}
