<script>
  import { manager } from '@/modules/extension.js'
  import { click } from '@/modules/click.js'
  import { ChevronDown, ChevronRight } from 'lucide-svelte'

  /** Providers of a Nuvio repository (Extensions tab), each one turned on or off for playback. */
  export let extensionKey
  /** the repository entry of settings.extensions */
  export let config

  let open = false
  $: scrapers = Array.isArray(config?.manifest?.nuvioScrapers) ? config.manifest.nuvioScrapers : []
  $: disabled = new Set(Array.isArray(config?.disabledScrapers) ? config.disabledScrapers : [])
  $: enabledCount = scrapers.filter(scraper => !disabled.has(scraper.id)).length
  const types = (scraper) => scraper.supportedTypes.map(type => type === 'movie' ? 'Movies' : 'Shows').filter((type, index, list) => list.indexOf(type) === index).join(', ')
</script>

{#if scrapers.length}
  <div class='mt-10'>
    <button type='button' class='btn btn-sm bg-transparent shadow-none border-0 p-0 d-flex align-items-center font-scale-14' use:click={() => { open = !open }}>
      {#if open}<ChevronDown size='1.6rem' class='mr-5' />{:else}<ChevronRight size='1.6rem' class='mr-5' />{/if}
      Providers ({enabledCount} of {scrapers.length} on)
    </button>
    {#if open}
      <div class='text-muted font-scale-12 mt-5 mb-5'>Every provider turned on is asked at once when you play a title.</div>
      {#each scrapers as scraper (scraper.id)}
        <div class='custom-switch mt-5'>
          <input type='checkbox' id={`nuvio-${extensionKey}-${scraper.id}`} checked={!disabled.has(scraper.id)} on:change={(event) => manager.setScraperEnabled(extensionKey, scraper.id, event.currentTarget.checked)} />
          <label for={`nuvio-${extensionKey}-${scraper.id}`} class='font-scale-14'>{scraper.name}<span class='text-muted'> · {types(scraper)}{#if scraper.contentLanguage?.length} · {scraper.contentLanguage.join(', ')}{/if}</span></label>
        </div>
      {/each}
    {/if}
  </div>
{/if}
