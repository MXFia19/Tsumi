<script>
  import SettingCard from '@/routes/settings/components/SettingCard.svelte'
  import ConfirmButton from '@/components/inputs/ConfirmButton.svelte'
  import { click } from '@/modules/click.js'
  import { since } from '@/modules/util.js'
  import { librarySync, syncLibrary, sendLibrary } from '@/modules/library/sync.js'

  /** Sync of the movies & series library with a connected tracker (modules/library/sync.js). */
  /** @type {'trakt' | 'simkl' | 'mdblist'} */
  export let tracker
  export let name
  export let settings

  $: key = `${tracker}Library`
  $: state = $librarySync[tracker]
  $: text = state.busy
    ? (state.text || 'Syncing…')
    : [state.at ? `Synced ${since(new Date(state.at)) || 'just now'}` : 'Not synced yet', state.pending && `${state.pending} ${state.pending === 1 ? 'title' : 'titles'} to send`].filter(Boolean).join(' · ')
</script>

<SettingCard title='Sync Movies & Series with {name}' description={`Keeps your movies and series (My Lists) and your ${name} account together: watched, watch later, dropped and your scores. Checked every 15 minutes and after each change.\nOnly what you change in Tsumi is sent. Taking a title off your list never erases its history on ${name}; marking an episode as not watched does.\n"Send my library" sends everything on My Lists, even what you added before connecting ${name}.`}>
  <div class='d-flex flex-column align-items-md-end mw-full'>
    <div class='custom-switch'>
      <input type='checkbox' id='{tracker}-library' bind:checked={settings[key]} />
      <label for='{tracker}-library'>{settings[key] ? 'On' : 'Off'}</label>
    </div>
    {#if settings[key]}
      <div class='text-muted mt-10 text-md-right'>{text}</div>
      <div class='d-flex mt-5'>
        <button type='button' class='btn btn-primary d-flex align-items-center justify-content-center mr-10' disabled={state.busy} use:click={() => syncLibrary(tracker)}><span class='text-truncate'>Sync now</span></button>
        <ConfirmButton click={() => sendLibrary(tracker)} class='btn d-flex align-items-center justify-content-center' disabled={state.busy} confirmText='Send to {name}' confirmClass='btn-primary long-button' cancelClass='btn-secondary long-button' actionClass='d-inline-flex'>
          <span class='text-truncate'>Send my library</span>
        </ConfirmButton>
      </div>
      {#if state.error}
        <div class='text-danger font-size-12 mt-5 pre-wrap text-md-right'>{state.error}</div>
      {/if}
    {/if}
  </div>
</SettingCard>
