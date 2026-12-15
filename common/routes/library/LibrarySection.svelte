<script>
  import HomeSection from '@/routes/home/components/HomeSection.svelte'
  import { library } from '@/modules/library/store.js'
  import { libraryView } from '@/modules/library/sections.js'
  import { page } from '@/modules/navigation.js'

  /** Row of Home for the movies & series library (modules/library/sections.js): hidden while it has nothing to show. */
  export let opts
  export let lastEpisode = false

  let shown = ''
  $: entries = opts.library.entries($library)
  // The cards follow their title on their own (media cache): the row loads again when its titles, their order or their
  // text ("S2 E5 · 3 left") change.
  $: update(entries)
  function update (entries) {
    const state = entries.slice(0, 50).map(entry => `${entry.key}:${entry.progress}:${entry.aired}:${entry.next?.date}`).join()
    if (state === shown && opts.preview.value) return
    shown = state
    opts.preview.value = opts.load(1, 50)
  }

  function seeAll () {
    $libraryView = { ...$libraryView, type: 'both', tab: opts.library.tab, list: null }
    page.navigateTo(page.LIBRARY)
  }
</script>

{#if entries.length}
  <HomeSection {opts} {lastEpisode} {seeAll} />
{/if}
