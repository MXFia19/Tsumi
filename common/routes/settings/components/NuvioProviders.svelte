<script>
  import { manager } from '@/modules/extension.js'
  import { click } from '@/modules/click.js'
  import { shownNuvioScrapers } from '@/modules/providers/providerutils.js'
  import { ChevronDown, ChevronRight, Search, X } from 'lucide-svelte'

  /**
   * Providers of a Nuvio repository (Extensions tab), each one turned on or off for playback. From TOOLS_FROM
   * providers: a search (name, language, "movies" / "shows"), a sort and "turn all on / off" for the ones shown.
   */
  export let extensionKey
  /** the repository entry of settings.extensions */
  export let config

  const TOOLS_FROM = 7

  let open = false
  let query = ''
  let sort = 'repository'
  $: scrapers = Array.isArray(config?.manifest?.nuvioScrapers) ? config.manifest.nuvioScrapers : []
  $: disabled = new Set(Array.isArray(config?.disabledScrapers) ? config.disabledScrapers : [])
  $: enabledCount = scrapers.filter(scraper => !disabled.has(scraper.id)).length
  $: tools = scrapers.length >= TOOLS_FROM
  $: shown = tools ? shownNuvioScrapers(scrapers, query, sort, [...disabled]) : scrapers
  $: filtered = shown.length !== scrapers.length
  const types = (scraper) => scraper.supportedTypes.map(type => type === 'movie' ? 'Movies' : 'Shows').filter((type, index, list) => list.indexOf(type) === index).join(', ')
  const setShown = (enabled) => manager.setScrapersEnabled(extensionKey, shown.map(scraper => scraper.id), enabled)
</script>

{#if scrapers.length}
  <div class='mt-10'>
    <button type='button' class='btn btn-sm bg-transparent shadow-none border-0 p-0 d-flex align-items-center font-scale-14' use:click={() => { open = !open }}>
      {#if open}<ChevronDown size='1.6rem' class='mr-5' />{:else}<ChevronRight size='1.6rem' class='mr-5' />{/if}
      Providers ({enabledCount} of {scrapers.length} on)
    </button>
    {#if open}
      <div class='text-muted font-scale-12 mt-5 mb-5'>Every provider turned on is asked at once when you play a title.</div>
      {#if tools}
        <div class='d-flex flex-wrap align-items-center mt-5 mb-5 tools'>
          <div class='search-box d-flex align-items-center position-relative'>
            <Search size='1.6rem' class='position-absolute search-icon' color='var(--gray-color-very-dim)' />
            <input type='text' class='form-control bg-dark-light rounded-2 h-36 border pl-35 pr-35' placeholder='Search by name or language' aria-label='Search providers' bind:value={query} on:keydown={(event) => { if (event.key === 'Escape' && query) { event.stopPropagation(); query = '' } }} />
            {#if query}
              <button type='button' class='btn btn-square bg-transparent shadow-none border-0 p-0 position-absolute clear-btn' title='Clear search' use:click={() => { query = '' }}>
                <X size='1.6rem' />
              </button>
            {/if}
          </div>
          <select class='form-control bg-dark-light rounded-2 h-36 border w-auto' aria-label='Sort providers' bind:value={sort}>
            <option value='repository'>Repository order</option>
            <option value='name'>Name (A to Z)</option>
            <option value='on'>Turned on first</option>
          </select>
          <button type='button' class='btn bg-dark-light rounded-2 h-36 px-15 border' disabled={!shown.length} use:click={() => setShown(true)}>{filtered ? 'Turn shown on' : 'Turn all on'}</button>
          <button type='button' class='btn bg-dark-light rounded-2 h-36 px-15 border' disabled={!shown.length} use:click={() => setShown(false)}>{filtered ? 'Turn shown off' : 'Turn all off'}</button>
        </div>
      {/if}
      {#each shown as scraper (scraper.id)}
        <div class='custom-switch mt-5'>
          <input type='checkbox' id={`nuvio-${extensionKey}-${scraper.id}`} checked={!disabled.has(scraper.id)} on:change={(event) => manager.setScraperEnabled(extensionKey, scraper.id, event.currentTarget.checked)} />
          <label for={`nuvio-${extensionKey}-${scraper.id}`} class='font-scale-14'>{scraper.name}<span class='text-muted'>&nbsp;· {types(scraper)}{#if scraper.contentLanguage?.length}&nbsp;· {scraper.contentLanguage.join(', ')}{/if}</span></label>
        </div>
      {:else}
        <div class='text-muted font-scale-14 mt-5'>No provider matches this search.</div>
      {/each}
    {/if}
  </div>
{/if}

<style>
  /* As wide as its text, and growing to the right on hover (a full-width row grew past the card's left edge). */
  .custom-switch {
    width: fit-content;
    max-width: 100%;
    transform-origin: left center;
  }
  .tools {
    gap: 1rem;
  }
  .search-box {
    width: 26rem;
    max-width: 100%;
  }
  .search-box input {
    width: 100%;
  }
  .search-box :global(.search-icon) {
    left: 1rem;
    pointer-events: none;
  }
  .clear-btn {
    right: 1rem;
  }
  .pl-35 {
    padding-left: 3.5rem !important;
  }
  .pr-35 {
    padding-right: 3.5rem !important;
  }
</style>
