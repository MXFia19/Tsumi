<script>
  import { click } from '@/modules/click.js'
  import ConfirmButton from '@/components/inputs/ConfirmButton.svelte'
  import ModuleLinkSwitch from '@/routes/settings/components/ModuleLinkSwitch.svelte'
  import NuvioProviders from '@/routes/settings/components/NuvioProviders.svelte'
  import { manager } from '@/modules/extension.js'
  import { extensionKind, EXTENSION_KIND_LABELS } from '@/modules/extensionUtils.js'
  import { maskUrl } from '@/modules/sandbox/network.js'
  import { onDestroy } from 'svelte'
  import { TriangleAlert, FileQuestion, Trash2, CircleX, Plus, Star, SquarePlus, GripVertical, Crown, X, Globe, RefreshCw, Loader, CircleAlert, CircleArrowUp } from 'lucide-svelte'

  export let settings

  let pendingSource = false
  let failedSource = null
  $: allExtensions = Object.entries(settings.extensions || {}).map(([key, config]) => ({
    key,
    url: config.url,
    enabled: config.enabled,
    manifest: config.manifest
  }))

  $: defaultExt = settings.defaultExtension ? allExtensions.find(e => e.key === settings.defaultExtension) : null
  $: otherExtensions = allExtensions
    .filter(e => e.key !== settings.defaultExtension)
    .sort((a, b) => {
      if (a.key === settings.starredExtension && b.key !== settings.starredExtension) return -1
      if (b.key === settings.starredExtension && a.key !== settings.starredExtension) return 1
      return 0
    })

  // Load state of each extension (loading / ready / error), refreshed when the manager notifies.
  let statusTick = 0
  onDestroy(manager.subscribe(() => { statusTick++ }))
  function statusOf (key, tick) {
    return manager.getStatus(key)
  }

  let sourceUrl = ''
  let showAddDialog = false
  let dragOverDefault = false
  // Extension loaded by "Add" and shown before it is installed (name, version, hosts it says it uses).
  let preview = null

  // What the install dialog says about the sites of each kind of extension.
  const DOMAIN_TITLES = { sora: 'Sites this module mentions', stremio: 'Addon server', seanime: 'Sites this extension mentions', nuvio: 'Repository server' }
  const DOMAIN_NOTES = {
    sora: 'Taken from its manifest and script: a module can still build other addresses while it runs.',
    seanime: 'Taken from its code: an extension can still build other addresses while it runs.',
    nuvio: 'Its providers are downloaded when they are first used, and contact the sites they search.'
  }

  function openAddDialog () {
    showAddDialog = !showAddDialog
    failedSource = null
    preview = null
  }

  async function checkSource () {
    if (!sourceUrl?.length || pendingSource) return
    pendingSource = true
    failedSource = null
    preview = null
    try {
      preview = await manager.previewExtension(sourceUrl)
    } catch (error) {
      failedSource = error.message || 'Failed to load extension'
    }
    pendingSource = false
  }

  function installPreview () {
    if (!preview) return
    try {
      manager.installExtension(preview)
      sourceUrl = ''
      preview = null
      showAddDialog = false
    } catch (error) {
      failedSource = error.message || 'Failed to add extension'
    }
  }

  async function removeSource (key) {
    if (pendingSource) return
    pendingSource = true
    if (settings.defaultExtension === key) manager.unsetDefault()
    if (settings.starredExtension === key) manager.unsetStar()
    await manager.removeExtension(key)
    pendingSource = false
  }

  function toggleStar (key) {
    if (settings.starredExtension === key) {
      manager.unsetStar()
    } else {
      manager.setStar(key)
    }
  }

  function handleDragStart (e, key) {
    e.dataTransfer.setData('text/plain', key)
    e.dataTransfer.effectAllowed = 'move'
  }

  function handleDragOver (e) {
    e.preventDefault()
    e.dataTransfer.dropEffect = 'move'
    dragOverDefault = true
  }

  function handleDragLeave () {
    dragOverDefault = false
  }

  function handleDrop (e) {
    e.preventDefault()
    dragOverDefault = false
    const key = e.dataTransfer.getData('text/plain')
    if (key && allExtensions.some(ext => ext.key === key)) {
      manager.setDefault(key)
    }
  }
</script>

<div class='wm-1200 d-flex align-items-center mb-20'>
  <h4 class='mb-0 font-weight-bold'>Extensions</h4>
  <button type='button' class='btn btn-primary d-flex align-items-center justify-content-center rounded-2 ml-auto px-15 h-36 font-scale-16' use:click={openAddDialog}>
    <Plus size='1.6rem' class='mr-5' />
    <span>Add Extension</span>
  </button>
</div>

{#if showAddDialog}
  <div class='add-overlay position-fixed top-0 left-0 w-full h-full z-50 d-flex align-items-center justify-content-center' on:pointerdown|self={() => { showAddDialog = false }}>
    <div class='add-popup bg-very-dark rounded-3 p-20 w-500'>
      <div class='d-flex align-items-center mb-15'>
        <h5 class='mb-0 font-weight-bold'>Add Extension</h5>
        <button type='button' class='btn btn-square bg-transparent shadow-none border-0 ml-auto p-0' use:click={() => { showAddDialog = false }}>
          <CircleX size='1.8rem' />
        </button>
      </div>
      <div class='alert bg-warning border-warning-dim text-warning-very-dim p-10 pl-15 mb-10 d-flex'>
        <TriangleAlert size='1.8rem' class='flex-shrink-0' />
        <span class='ml-10'>Modules run isolated from the app and cannot reach your local network, but they still see what you search and play: avoid adding <u>unknown</u> or <u>untrusted</u> sources.</span>
      </div>
      {#if failedSource}
        <div class='alert bg-error border-error-light p-10 pl-15 mb-10 d-flex'>
          <CircleX size='1.8rem' class='flex-shrink-0' />
          <span class='ml-10 text-break'>{failedSource}</span>
        </div>
      {/if}
      <div class='input-group'>
        <input placeholder='Sora, Stremio, Seanime or Nuvio manifest URL' type='url' class='form-control bg-dark-light mw-full rounded-2 h-36 border text-truncate long-input' disabled={pendingSource} class:cursor-wait={pendingSource} bind:value={sourceUrl} on:input={() => { preview = null }} on:keydown={(e) => { if (e.key === 'Enter') checkSource() }} />
        <button class='ml-10 btn btn-primary d-flex align-items-center justify-content-center rounded-2 w-100 h-36 font-scale-16' disabled={pendingSource || !sourceUrl?.length} class:cursor-wait={pendingSource} type='button' use:click={() => checkSource()}>
          {#if pendingSource}<Loader size='1.6rem' class='mr-5 spinning' />{:else}<SquarePlus class='mr-5' size='1.6rem' />{/if}<span>Add</span>
        </button>
      </div>

      {#if preview}
        {@const loaded = preview.loaded}
        <div class='card m-0 mt-15 p-15 bg-dark-light border'>
          <div class='d-flex align-items-center'>
            {#if loaded.manifest?.iconUrl}
              <img class='w-43 h-43 rounded flex-shrink-0' src={loaded.manifest.iconUrl} alt='' />
            {:else}
              <FileQuestion size='4.3rem' class='flex-shrink-0' />
            {/if}
            <div class='ml-10 overflow-hidden'>
              <div class='font-size-18 font-weight-bold text-truncate'>{loaded.manifest?.sourceName || 'Extension'}</div>
              <div class='text-muted font-scale-14'>
                {EXTENSION_KIND_LABELS[loaded.type || 'sora']}{#if loaded.manifest?.version} · {loaded.manifest.version}{/if}{#if loaded.manifest?.language} · {loaded.manifest.language}{/if}{#if loaded.type === 'nuvio'} · {loaded.manifest.nuvioScrapers.length} provider{loaded.manifest.nuvioScrapers.length === 1 ? '' : 's'}{/if}
              </div>
            </div>
          </div>
          {#if preview.existingKey}
            <div class='text-muted font-scale-14 mt-10 d-flex align-items-center'>
              <CircleArrowUp size='1.6rem' class='mr-5 flex-shrink-0' />
              <span>Already installed{preview.installedVersion ? ` (${preview.installedVersion})` : ''}: it will be updated in place.</span>
            </div>
          {/if}
          <div class='font-scale-14 mt-10'>
            <div class='d-flex align-items-center font-weight-bold mb-5'><Globe size='1.6rem' class='mr-5' />{DOMAIN_TITLES[loaded.type || 'sora']}</div>
            {#if preview.domains.length}
              <div class='domains text-muted'>{preview.domains.join(', ')}</div>
              {#if DOMAIN_NOTES[loaded.type || 'sora']}<div class='text-muted font-scale-12 mt-5'>{DOMAIN_NOTES[loaded.type || 'sora']}</div>{/if}
            {:else}
              <div class='text-muted'>Not known in advance.</div>
            {/if}
          </div>
          {#if preview.insecureScript}
            <div class='text-warning font-scale-14 mt-10 d-flex'>
              <TriangleAlert size='1.6rem' class='mr-5 flex-shrink-0' />
              <span>The script is downloaded without encryption (http), so it could be altered on the way.</span>
            </div>
          {/if}
          <div class='d-flex justify-content-end mt-15'>
            <button type='button' class='btn bg-dark rounded-2 mr-10 h-36 px-15' use:click={() => { preview = null }}>Cancel</button>
            <button type='button' class='btn btn-primary rounded-2 h-36 px-15' use:click={installPreview}>{preview.existingKey ? 'Update' : 'Install'}</button>
          </div>
        </div>
      {/if}
    </div>
  </div>
{/if}

<div class='wm-1200 w-full'>
  {#if !allExtensions.length && !showAddDialog}
    <div class='card m-0 p-15 mb-10 solid-border bg-error'>
      <div class='d-flex'>
        <TriangleAlert size='4.3rem' />
        <div class='ml-10 mb-5 mb-md-0'>
          <div class='font-size-18 font-weight-bold'>No Extensions Found</div>
          <div class='text-muted pre-wrap'>Click the <u>Add Extension</u> button above to get started.</div>
        </div>
      </div>
    </div>
  {:else}
    <!-- Default Extension Section -->
    <div class='mb-20'>
      <div class='d-flex align-items-center mb-5'>
        <Crown size='1.6rem' class='mr-5' style='color: var(--primary-color)' />
        <span class='font-weight-bold font-scale-16'>Default Extension</span>
      </div>
      <div class='text-muted font-scale-14 mb-10'>Use the crown button of an extension, or drag it here, to set it as default. The default extension is used automatically — Tsumi will pick the best match and start playing without manual selection.</div>

      {#if defaultExt}
        {@const status = statusOf(defaultExt.key, statusTick)}
        <div class='card m-0 p-15 mb-10 bg-dark-light border position-relative default-card' class:extension-disabled={!defaultExt.enabled} role='region' on:dragover={handleDragOver} on:dragleave={handleDragLeave} on:drop={handleDrop}>
          <div class='d-flex'>
            {#if defaultExt.manifest?.iconUrl}
              <img class='w-43 h-43 rounded' src={defaultExt.manifest.iconUrl} alt={defaultExt.manifest.sourceName} title={defaultExt.manifest.sourceName} />
            {:else}
              <FileQuestion size='4.3rem' />
            {/if}
            <div class='ml-10 mb-5 mb-md-0 overflow-hidden'>
              <div class='font-size-18 font-weight-bold text-truncate'>{defaultExt.manifest?.sourceName || defaultExt.key}</div>
              {#if defaultExt.manifest?.language}<div class='text-muted pre-wrap'>{defaultExt.manifest.language}</div>{/if}
              <!-- Host only: manifest URLs can carry a private token. -->
              <div class='text-muted font-scale-12 text-truncate'>{maskUrl(defaultExt.url)}</div>
            </div>
            <div class='d-flex align-items-center ml-auto gap-10'>
              <button type='button' class='btn btn-square d-flex align-items-center justify-content-center bg-transparent shadow-none border-0 p-0' use:click={() => manager.unsetDefault()} title='Remove as Default'>
                <X size='1.8rem' color='var(--gray-color-very-dim)' />
              </button>
              {#if settings.extensions?.[defaultExt.key]}
                <!-- A disabled default extension is skipped by playback: it can be enabled again here. -->
                <div class='custom-switch' title={defaultExt.enabled ? 'Disable' : 'Enable'}>
                  <input type='checkbox' id={`extension-${defaultExt.key}`} bind:checked={settings.extensions[defaultExt.key].enabled} />
                  <label for={`extension-${defaultExt.key}`}><br /></label>
                </div>
              {/if}
            </div>
          </div>
          <div class='d-flex flex-wrap align-items-end'>
            {#if defaultExt.manifest?.version}<span class='badge border-0 bg-light pl-10 pr-10 mt-10 font-scale-16'>{defaultExt.manifest.version}</span>{/if}
            {#if defaultExt.manifest?.streamType}<span class='badge border-0 bg-light pl-10 pr-10 ml-10 mt-10 font-scale-16'>{defaultExt.manifest.streamType}</span>{/if}
          </div>
          {#if settings.extensions?.[defaultExt.key] && extensionKind(defaultExt.manifest) === 'sora'}
            <ModuleLinkSwitch extensionKey={defaultExt.key} config={settings.extensions[defaultExt.key]} />
          {:else if settings.extensions?.[defaultExt.key] && extensionKind(defaultExt.manifest) === 'nuvio'}
            <NuvioProviders extensionKey={defaultExt.key} config={settings.extensions[defaultExt.key]} />
          {/if}
          {#if !defaultExt.enabled}
            <div class='text-warning font-scale-14 mt-10'>Disabled: playback opens the extension list instead.</div>
          {/if}
          {#if status?.state === 'loading'}
            <div class='text-muted font-scale-14 mt-10 d-flex align-items-center'><Loader size='1.4rem' class='mr-5 spinning' />Loading...</div>
          {:else if status?.state === 'error'}
            <div class='text-danger font-scale-14 mt-10 d-flex align-items-center'>
              <CircleAlert size='1.6rem' class='mr-5 flex-shrink-0' />
              <span class='text-break'>{status.error}</span>
              <button type='button' class='btn btn-sm bg-dark rounded-2 ml-10 d-flex align-items-center flex-shrink-0' use:click={() => manager.retry(defaultExt.key)}><RefreshCw size='1.4rem' class='mr-5' />Retry</button>
            </div>
          {:else if status?.updatedFrom}
            <div class='text-muted font-scale-14 mt-10 d-flex align-items-center'><CircleArrowUp size='1.6rem' class='mr-5' />Updated from {status.updatedFrom}</div>
          {/if}
        </div>
      {:else}
        <div class='drop-zone rounded-2 p-20 d-flex align-items-center justify-content-center mb-10'
          class:drop-zone-active={dragOverDefault}
          role='region'
          on:dragover={handleDragOver}
          on:dragleave={handleDragLeave}
          on:drop={handleDrop}>
          <span class='text-muted font-scale-14'>Click the crown of an extension, or drag it here, to set it as default</span>
        </div>
      {/if}
    </div>

    <!-- Extensions List -->
    <div class='d-flex align-items-center mb-10'>
      <span class='font-weight-bold font-scale-16'>Extensions</span>
    </div>
    {#each otherExtensions as ext (ext.key)}
      {@const isStarred = settings.starredExtension === ext.key}
      {@const status = statusOf(ext.key, statusTick)}
      <div class='card m-0 p-15 mb-10 bg-dark-light border position-relative' class:extension-disabled={!ext.enabled} style='border-color: {isStarred ? 'var(--warning-color)' : 'var(--dark-color-light)'} !important' draggable='true' role='listitem' on:dragstart={(e) => handleDragStart(e, ext.key)}>
        <div class='d-flex'>
          <div class='d-flex align-items-center mr-10 drag-handle' title='Drag to set as default'>
            <GripVertical size='1.6rem' color='var(--gray-color-very-dim)' />
          </div>
          {#if ext.manifest?.iconUrl}
            <img class='w-43 h-43 rounded' src={ext.manifest.iconUrl} alt={ext.manifest.sourceName} title={ext.manifest.sourceName} />
          {:else}
            <FileQuestion size='4.3rem' />
          {/if}
          <div class='ml-10 mb-5 mb-md-0 overflow-hidden'>
            <div class='font-size-18 font-weight-bold text-truncate'>{ext.manifest?.sourceName || ext.key}</div>
            {#if ext.manifest?.language}<div class='text-muted pre-wrap'>{ext.manifest.language}</div>{/if}
            <!-- Host only: manifest URLs can carry a private token. -->
            <div class='text-muted font-scale-12 text-truncate'>{maskUrl(ext.url)}</div>
          </div>
          <div class='d-flex align-items-center ml-auto gap-10'>
            <button type='button' class='btn btn-square d-flex align-items-center justify-content-center bg-transparent shadow-none border-0 p-0' use:click={() => manager.setDefault(ext.key)} title='Set as default extension'>
              <Crown size='1.8rem' color='var(--gray-color-very-dim)' />
            </button>
            <button type='button' class='btn btn-square d-flex align-items-center justify-content-center bg-transparent shadow-none border-0 p-0' use:click={() => toggleStar(ext.key)} title={isStarred ? 'Unstar' : 'Star — always show at the top of search results'}>
              <Star size='1.8rem' fill={isStarred ? 'var(--warning-color)' : 'none'} color={isStarred ? 'var(--warning-color)' : 'var(--gray-color-very-dim)'} />
            </button>
            <ConfirmButton click={() => removeSource(ext.key)} title='Delete Extension' class='btn btn-square d-flex align-items-center justify-content-center bg-transparent shadow-none border-0 {pendingSource ? 'cursor-wait' : ''} text-danger' disabled={pendingSource} primaryClass='' confirmText='' cancelText='' confirmClass='btn-square text-success w-auto' cancelClass='ml-10 text-muted w-auto' actionClass='d-inline-flex flex-row-reverse'>
              <Trash2 size='1.8rem' />
            </ConfirmButton>
            {#if settings.extensions?.[ext.key]}
              <div class='custom-switch'>
                <input type='checkbox' id={`extension-${ext.key}`} bind:checked={settings.extensions[ext.key].enabled} />
                <label for={`extension-${ext.key}`}><br /></label>
              </div>
            {/if}
          </div>
        </div>
        <div class='d-flex flex-wrap align-items-end'>
          {#if ext.manifest?.version}<span class='badge border-0 bg-light pl-10 pr-10 mt-10 font-scale-16'>{ext.manifest.version}</span>{/if}
          {#if ext.manifest?.streamType}<span class='badge border-0 bg-light pl-10 pr-10 ml-10 mt-10 font-scale-16'>{ext.manifest.streamType}</span>{/if}
          {#if ext.manifest?.quality}<span class='badge border-0 bg-light pl-10 pr-10 ml-10 mt-10 font-scale-16'>{ext.manifest.quality}</span>{/if}
          {#if ext.manifest?.type && ext.manifest.type !== 'stremio'}<span class='badge border-0 bg-light pl-10 pr-10 ml-10 mt-10 font-scale-16'>{ext.manifest.type}</span>{/if}
        </div>
        {#if settings.extensions?.[ext.key] && extensionKind(ext.manifest) === 'sora'}
          <ModuleLinkSwitch extensionKey={ext.key} config={settings.extensions[ext.key]} />
        {:else if settings.extensions?.[ext.key] && extensionKind(ext.manifest) === 'nuvio'}
          <NuvioProviders extensionKey={ext.key} config={settings.extensions[ext.key]} />
        {/if}
        {#if status?.state === 'loading'}
          <div class='text-muted font-scale-14 mt-10 d-flex align-items-center'><Loader size='1.4rem' class='mr-5 spinning' />Loading...</div>
        {:else if status?.state === 'error'}
          <div class='text-danger font-scale-14 mt-10 d-flex align-items-center'>
            <CircleAlert size='1.6rem' class='mr-5 flex-shrink-0' />
            <span class='text-break'>{status.error}</span>
            <button type='button' class='btn btn-sm bg-dark rounded-2 ml-10 d-flex align-items-center flex-shrink-0' use:click={() => manager.retry(ext.key)}><RefreshCw size='1.4rem' class='mr-5' />Retry</button>
          </div>
        {:else if status?.updatedFrom}
          <div class='text-muted font-scale-14 mt-10 d-flex align-items-center'><CircleArrowUp size='1.6rem' class='mr-5' />Updated from {status.updatedFrom}</div>
        {/if}
      </div>
    {/each}
  {/if}
</div>

<style>
  .w-43 {
    width: 4.3rem;
  }
  .h-43 {
    height: 4.3rem;
  }
  .h-36 {
    height: 3.6rem;
  }
  .px-15 {
    padding-left: 1.5rem;
    padding-right: 1.5rem;
  }
  .solid-border {
    border: .1rem solid;
  }
  .gap-10 {
    gap: 1rem;
  }
  .alert {
    border: 0;
    border-left: .8rem solid;
    border-radius: .3rem;
  }
  .extension-disabled {
    opacity: .4;
  }
  .w-100 {
    width: 10rem;
  }
  .w-500 {
    width: 50rem;
    max-width: 90vw;
  }
  .text-break {
    word-break: break-word;
  }
  .domains {
    word-break: break-word;
    max-height: 9rem;
    overflow-y: auto;
  }
  .add-overlay {
    background: rgba(0, 0, 0, 0.7);
    animation: overlayFadeIn 0.2s ease-in-out;
  }
  .add-popup {
    box-shadow: 0 8px 32px rgba(0, 0, 0, 0.5);
    animation: popupFadeIn 0.2s ease-in-out;
  }
  .drop-zone {
    border: 2px dashed var(--gray-color-very-dim);
    min-height: 6rem;
    transition: border-color 0.2s, background-color 0.2s;
  }
  .drop-zone-active {
    border-color: var(--primary-color);
    background-color: hsla(var(--primary-color-dim-hsl), 0.1);
  }
  .default-card {
    border-color: var(--primary-color) !important;
  }
  .drag-handle {
    cursor: grab;
  }
  .drag-handle:active {
    cursor: grabbing;
  }
  @keyframes overlayFadeIn {
    from { opacity: 0; }
    to { opacity: 1; }
  }
  @keyframes popupFadeIn {
    from { opacity: 0; transform: scale(0.95); }
    to { opacity: 1; transform: scale(1); }
  }
</style>
