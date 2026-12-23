<script>
  // A row of the TV interface: a row of the home sections (modules/sections.js), loaded when it nears the screen, or a
  // list of entries given as they are. Hidden when it has nothing to show.
  import { createEventDispatcher } from 'svelte'
  import Card from './Card.svelte'
  import { row } from './focus.js'

  export let title = ''
  /** A row of modules/sections.js: { title, load, variables, preview } */
  export let section = null
  /** Or the entries themselves: [{ media, caption?, episode? }] */
  export let entries = null
  /** ← on the first item goes to the menu. */
  export let menu = true
  export let size = 20

  const dispatch = createEventDispatcher()
  const preview = section?.preview
  let loaded = []
  let done = false
  let generation = 0

  function nearScreen (element) {
    if (!section) return
    const observer = new IntersectionObserver(([entry]) => {
      if (!entry.isIntersecting) return
      observer.disconnect()
      if (!section.preview.value) section.preview.value = section.load(1, size, { ...section.variables })
    }, { rootMargin: '700px 0px' })
    observer.observe(element)
    return { destroy: () => observer.disconnect() }
  }

  /** A loaded item of a section: a media, or an episode of a release row ({ media, episode, onclick... }). */
  function toEntry (item, data) {
    if (!data) return null
    if (item?.type === 'episode' || (data.media && data.episode != null)) return data.media ? { media: data.media, episode: data } : null
    return { media: data, caption: item.label }
  }

  async function resolve (list) {
    const token = ++generation
    const items = (list || []).slice(0, size)
    const settled = await Promise.all(items.map(item => Promise.resolve(item?.data).catch(() => null)))
    if (token !== generation) return
    loaded = settled.map((data, i) => toEntry(items[i], data)).filter(Boolean)
    done = true
    if (loaded[0]) dispatch('loaded', loaded[0].media)
  }

  $: if (preview && $preview) resolve($preview)
  $: shown = entries || loaded
  $: waiting = !entries && !done
  $: empty = entries ? !entries.length : done && !loaded.length
</script>

{#if !empty}
  <section class='tv-row' data-row use:nearScreen>
    {#if title}<h2>{title}</h2>{/if}
    <div class='items' use:row={{ menu }}>
      {#if waiting}
        {#each Array(7) as _, i (i)}<div class='placeholder'></div>{/each}
      {:else}
        {#each shown as entry, i (i)}
          <div class='slot'><Card media={entry.media} episode={entry.episode} caption={entry.caption} on:show /></div>
        {/each}
      {/if}
    </div>
  </section>
{/if}

<style>
  .tv-row {
    margin-bottom: 1rem;
  }
  h2 {
    margin: 0 0 .5rem 8rem;
    font-size: 3rem;
    font-weight: 600;
    color: #fff;
  }
  .items {
    display: flex;
    overflow: hidden;
    /* Room for the focused card, which grows and gets a ring. */
    padding: 2.4rem 8rem 2.4rem 8rem;
    scroll-padding: 0 8rem;
  }
  .slot {
    flex: none;
    margin-right: 3rem;
  }
  .placeholder {
    flex: none;
    width: 21rem;
    height: 31.5rem;
    margin-right: 3rem;
    border-radius: 1rem;
    background: #22262b;
  }
</style>
