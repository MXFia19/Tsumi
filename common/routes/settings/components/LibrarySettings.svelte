<script>
  import SettingCard from '@/routes/settings/components/SettingCard.svelte'
  import { click } from '@/modules/click.js'
  import { toast } from 'svelte-sonner'
  import { library } from '@/modules/library/store.js'
  import { exportLibrary, importLibrary, today } from '@/modules/library/library.js'

  /** Settings of My Lists, the movies & series library (modules/library): notifications and backup. */
  export let settings

  $: count = Object.keys($library).length

  function exportFile () {
    const url = URL.createObjectURL(new Blob([exportLibrary()], { type: 'application/json' }))
    const link = Object.assign(document.createElement('a'), { href: url, download: `tsumi-my-lists-${today()}.json` })
    link.click()
    setTimeout(() => URL.revokeObjectURL(url), 60_000)
  }

  let input
  async function importFile () {
    const file = input.files?.[0]
    if (!file) return
    const added = importLibrary(await file.text())
    input.value = ''
    if (added < 0) toast.error('Could not import My Lists', { description: 'This file is not a backup of My Lists.' })
    else toast.success('My Lists imported', { description: added ? `${added} ${added === 1 ? 'title' : 'titles'} added or updated.` : 'Every title of this backup was already here.' })
  }
</script>

<h4 class='mb-10 font-weight-bold'>My Lists (Movies & Series)</h4>
<SettingCard title='New Episode Notifications' description='Notifies you when a new episode of a series you are watching, or have completed, comes out. The dates come from TMDB.'>
  <div class='custom-switch'>
    <input type='checkbox' id='library-notify' bind:checked={settings.libraryNotify} />
    <label for='library-notify'>{settings.libraryNotify ? 'On' : 'Off'}</label>
  </div>
</SettingCard>
<SettingCard title='Backup' description='Your movies and series are kept on this device, with or without an account. Export them to a file to keep a copy or move them to another device. Importing adds to what is here: a title in both keeps its latest change.'>
  <div class='d-flex'>
    <button type='button' class='btn btn-primary d-flex align-items-center justify-content-center mr-10' disabled={!count} use:click={exportFile}><span class='text-truncate'>Export</span></button>
    <button type='button' class='btn d-flex align-items-center justify-content-center' use:click={() => input.click()}><span class='text-truncate'>Import</span></button>
    <input type='file' accept='.json,application/json' class='d-none' bind:this={input} on:change={importFile} />
  </div>
</SettingCard>
