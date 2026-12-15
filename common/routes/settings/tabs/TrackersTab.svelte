<script>
  import SettingCard from '@/routes/settings/components/SettingCard.svelte'
  import ConfirmButton from '@/components/inputs/ConfirmButton.svelte'
  import ClampedNumber from '@/components/inputs/ClampedNumber.svelte'
  import LibrarySettings from '@/routes/settings/components/LibrarySettings.svelte'
  import LibrarySyncCard from '@/routes/settings/components/LibrarySyncCard.svelte'
  import { click } from '@/modules/click.js'
  import { toast } from 'svelte-sonner'
  import { traktStatus, traktLink, traktCancel, traktUnlink, traktOpenSignIn } from '@/modules/sync/trakt.js'
  import { simklStatus, simklLink, simklCancel, simklUnlink, simklOpenSignIn } from '@/modules/sync/simkl.js'
  import { mdblistStatus, mdblistConnect, mdblistLink, mdblistCancel, mdblistOpenSignIn, mdblistUnlink } from '@/modules/sync/mdblist.js'
  import { IPC, VERSION } from '@/modules/bridge.js'
  import { pendingListUpdates, retryListUpdates, discardListUpdates } from '@/modules/sync/listqueue.js'

  export let settings

  // Settings > Trackers: AniList / MyAnimeList progress (auto-complete, list updates waiting to be sent, cross-device
  // resume through the note of the entry) and the Trakt, Simkl and MDBList accounts (common/modules/sync, accounts in
  // electron/src/main/trakt.js, simkl.js and mdblist.js).
  $: trakt = $traktStatus
  $: traktText = statusText(trakt)

  /** @param {import('@/modules/sync/trakt.js').TraktStatus} status */
  function statusText (status) {
    if (!status.available) return 'Trakt is not available in this build.'
    if (status.state === 'connected') return `Connected${status.user ? ` as ${status.user}` : ''}`
    if (status.state === 'linking') return 'Waiting for Trakt…'
    return 'Not connected'
  }

  // Simkl (account in electron/src/main/simkl.js): sign-in with a code typed on simkl.com/pin.
  $: simkl = $simklStatus
  $: simklText = simklStatusText(simkl)

  /** @param {import('@/modules/sync/simkl.js').SimklStatus} status */
  function simklStatusText (status) {
    if (!status.available) return 'Simkl is not available in this build.'
    if (status.state === 'connected') return `Connected${status.user ? ` as ${status.user}` : ''}`
    if (status.state === 'linking') return status.code ? 'Waiting for Simkl…' : 'Asking Simkl for a code…'
    return 'Not connected'
  }

  // MDBList (account in electron/src/main/mdblist.js): sign-in with MDBList in the browser when the build has a MDBList
  // client id, or the API key of the user. Neither the tokens nor the key are sent back to the page.
  $: mdblist = $mdblistStatus
  $: mdblistText = mdblistStatusText(mdblist)
  let mdblistKey = ''
  /** The API key form instead of the sign-in with MDBList. */
  let mdblistUseKey = false

  /** @param {import('@/modules/sync/mdblist.js').MDBListStatus} status */
  function mdblistStatusText (status) {
    if (status.state === 'connected') return `Connected${status.user ? ` as ${status.user}` : ''}`
    if (status.state === 'linking') return 'Waiting for MDBList…'
    if (status.state === 'checking') return 'Checking the key…'
    return 'Not connected'
  }

  async function connectMdblist () {
    if (!mdblistKey.trim() || mdblist.state === 'checking') return
    await mdblistConnect(mdblistKey)
    if ($mdblistStatus.state === 'connected') {
      mdblistKey = ''
      mdblistUseKey = false
    }
  }

  // Episode progress not saved to the list yet (sync/listqueue.js: offline, or a list error), sent again on its own.
  $: pendingCount = $pendingListUpdates.length
  $: pendingError = [...$pendingListUpdates].reverse().find(entry => entry.error && entry.error !== 'offline')?.error
  let retrying = false
  async function retryPending () {
    if (retrying) return
    retrying = true
    try {
      const left = await retryListUpdates()
      if (left) toast.warning('List updates still pending', { description: `${left} ${left === 1 ? 'update' : 'updates'} could not be saved yet, ${left === 1 ? 'it is' : 'they are'} sent again later.` })
      else toast.success('List updates saved')
    } finally {
      retrying = false
    }
  }

  const positionDescription = 'Keeps the position of the episode you are watching in the note of its AniList entry (the comments on MyAnimeList), so you can stop on one device and resume at the same second on another one.\nTsumi only adds, updates and removes its own "[Tsumi]" line: the rest of your note is never changed. The line is removed once the episode is completed. Only for titles on your list.'
  // The notice is required by the Trakt API Use Policy.
  const traktDescription = 'Connect your Trakt account to scrobble the shows and movies you watch, sync your lists, and resume where you left off on another device.\nTsumi uses Trakt but is not endorsed or certified by Trakt.'
  const simklDescription = 'Connect your Simkl account to scrobble the anime, shows and movies you watch, and sync your movies and series lists: Simkl shows what you are watching and marks it watched past 80%.'
  $: mdblistDescription = mdblist.signIn
    ? 'Connect your MDBList account to scrobble the shows and movies you watch: MDBList marks them watched past 80% and saves your progress when you pause or leave the player.\nSign in with MDBList, or use your API key (MDBList > Preferences > API Access). Your account stays on this computer, encrypted.'
    : 'Connect your MDBList account with your API key (MDBList > Preferences > API Access) to scrobble the shows and movies you watch: MDBList marks them watched past 80% and saves your progress when you pause or leave the player.\n' +
      // On the TV, the key is kept by the app (webos/src/main/shims/secretFile.js): webOS has no encryption for it.
      (VERSION.platform === 'webos' ? 'The key stays on this TV.' : 'The key stays on this computer, encrypted.')
</script>

<h4 class='mb-10 font-weight-bold'>AniList & MyAnimeList</h4>
<SettingCard title='Auto-Complete Episodes' description='Automatically marks episodes as complete when you finish watching them: on AniList or MyAnimeList for anime (you must be logged in), in My Lists for movies and series.'>
  <div class='custom-switch'>
    <input type='checkbox' id='player-autocomplete' bind:checked={settings.playerAutocomplete} />
    <label for='player-autocomplete'>{settings.playerAutocomplete ? 'On' : 'Off'}</label>
  </div>
</SettingCard>
{#if settings.playerAutocomplete}
  <SettingCard title='Auto-Complete Threshold' description='The percentage of an episode that must be watched before it is automatically marked as complete. A higher value means more of the episode must be watched.'>
    <div class='input-group w-100 mw-full'>
      <ClampedNumber bind:bindTo={settings.playerAutocompleteThreshold} min={1} max={100} class='form-control text-right bg-dark' />
      <div class='input-group-append'>
        <span class='input-group-text bg-dark'>%</span>
      </div>
    </div>
  </SettingCard>
{/if}
{#if pendingCount}
  <SettingCard title='Pending List Updates' description={`Episode progress that could not be saved to your list yet (offline, or an AniList / MyAnimeList error). It is sent again when the connection comes back and every 10 minutes.${pendingError ? `\nLast error: ${pendingError}` : ''}`}>
    <div class='d-flex flex-column align-items-md-end mw-full'>
      <div class='font-weight-semi-bold text-truncate mw-full mb-5'>{pendingCount} list {pendingCount === 1 ? 'update' : 'updates'} pending</div>
      <div class='d-flex'>
        <button type='button' use:click={retryPending} disabled={retrying} class='btn btn-primary d-flex align-items-center justify-content-center mr-10'><span class='text-truncate'>{retrying ? 'Retrying…' : 'Retry'}</span></button>
        <ConfirmButton click={() => discardListUpdates()} class='btn btn-danger d-flex align-items-center justify-content-center' confirmText='Confirm Discard' confirmClass='btn-danger-dim long-button' cancelClass='btn-secondary long-button' actionClass='d-inline-flex' dataToggle='tooltip' dataPlacement='top' dataTitle='Forgets These Updates: Your List Keeps Its Current Progress'>
          <span class='text-truncate'>Discard</span>
        </ConfirmButton>
      </div>
    </div>
  </SettingCard>
{/if}
<SettingCard title='Sync playback position across devices' description={positionDescription}>
  <div class='custom-switch'>
    <input type='checkbox' id='sync-playback-position' bind:checked={settings.syncPlaybackPosition} />
    <label for='sync-playback-position'>{settings.syncPlaybackPosition ? 'On' : 'Off'}</label>
  </div>
</SettingCard>

<LibrarySettings bind:settings />

<h4 class='mb-10 font-weight-bold'>Trakt</h4>
<SettingCard title='Trakt Account' description={traktDescription}>
  <div class='d-flex flex-column align-items-md-end mw-full'>
    <div class='font-weight-semi-bold text-truncate mw-full mb-5' title={traktText}>{traktText}</div>
    {#if trakt.available}
      {#if trakt.state === 'linking'}
        <div class='text-muted mb-5 text-md-right'>Sign in to Trakt and allow Tsumi in your browser, then come back here.</div>
        <div class='d-flex'>
          <button type='button' use:click={traktOpenSignIn} class='btn btn-primary d-flex align-items-center justify-content-center mr-10'><span class='text-truncate'>Open Trakt again</span></button>
          <button type='button' use:click={traktCancel} class='btn btn-danger d-flex align-items-center justify-content-center'><span class='text-truncate'>Cancel</span></button>
        </div>
      {:else if trakt.state === 'connected'}
        <button type='button' use:click={traktUnlink} class='btn btn-danger d-flex align-items-center justify-content-center'><span class='text-truncate'>Disconnect</span></button>
      {:else}
        <button type='button' use:click={traktLink} class='btn btn-primary d-flex align-items-center justify-content-center'><span class='text-truncate'>Connect</span></button>
      {/if}
      {#if trakt.error}
        <div class='text-danger font-size-12 mt-5 pre-wrap text-md-right'>{trakt.error}</div>
      {/if}
    {/if}
  </div>
</SettingCard>
{#if trakt.available && trakt.state === 'connected'}
  <LibrarySyncCard tracker='trakt' name='Trakt' bind:settings />
  <SettingCard title='Scrobble to Trakt' description='Tells Trakt what you are watching (shows and movies): it shows "watching now" on your profile, marks them watched past 80%, and saves your progress when you pause or leave the player.'>
    <div class='custom-switch'>
      <input type='checkbox' id='trakt-scrobble' bind:checked={settings.traktScrobble} />
      <label for='trakt-scrobble'>{settings.traktScrobble ? 'On' : 'Off'}</label>
    </div>
  </SettingCard>
  <SettingCard title='Scrobble Anime to Trakt' description='Also scrobbles anime, matched to their Trakt show and episode through the TVDB / TMDB mappings of ani.zip. Some anime have no mapping or a different episode numbering and are skipped.'>
    <div class='custom-switch'>
      <input type='checkbox' id='trakt-scrobble-anime' bind:checked={settings.traktScrobbleAnime} disabled={!settings.traktScrobble} />
      <label for='trakt-scrobble-anime'>{settings.traktScrobbleAnime ? 'On' : 'Off'}</label>
    </div>
  </SettingCard>
{/if}

<h4 class='mb-10 font-weight-bold'>Simkl</h4>
<SettingCard title='Simkl Account' description={simklDescription}>
  <div class='d-flex flex-column align-items-md-end mw-full'>
    <div class='font-weight-semi-bold text-truncate mw-full mb-5' title={simklText}>{simklText}</div>
    {#if simkl.available}
      {#if simkl.state === 'linking'}
        {#if simkl.code}
          <div class='text-muted mb-5 text-md-right'>Sign in to Simkl in your browser and enter this code, then come back here.</div>
          <div class='font-size-24 font-weight-bold mb-5' style='user-select: all; letter-spacing: 0.08em;' title='Code to enter on Simkl'>{simkl.code}</div>
        {/if}
        <div class='d-flex'>
          {#if simkl.code}
            <button type='button' use:click={simklOpenSignIn} class='btn btn-primary d-flex align-items-center justify-content-center mr-10'><span class='text-truncate'>Open Simkl again</span></button>
          {/if}
          <button type='button' use:click={simklCancel} class='btn btn-danger d-flex align-items-center justify-content-center'><span class='text-truncate'>Cancel</span></button>
        </div>
      {:else if simkl.state === 'connected'}
        <button type='button' use:click={simklUnlink} class='btn btn-danger d-flex align-items-center justify-content-center'><span class='text-truncate'>Disconnect</span></button>
      {:else}
        <button type='button' use:click={simklLink} class='btn btn-primary d-flex align-items-center justify-content-center'><span class='text-truncate'>Connect</span></button>
      {/if}
      {#if simkl.error}
        <div class='text-danger font-size-12 mt-5 pre-wrap text-md-right'>{simkl.error}</div>
      {/if}
    {/if}
  </div>
</SettingCard>
{#if simkl.available && simkl.state === 'connected'}
  <LibrarySyncCard tracker='simkl' name='Simkl' bind:settings />
  <SettingCard title='Scrobble to Simkl' description='Tells Simkl what you are watching (shows and movies of TMDB): it shows it on your profile and marks it watched past 80%.'>
    <div class='custom-switch'>
      <input type='checkbox' id='simkl-scrobble' bind:checked={settings.simklScrobble} />
      <label for='simkl-scrobble'>{settings.simklScrobble ? 'On' : 'Off'}</label>
    </div>
  </SettingCard>
  <SettingCard title='Scrobble Anime to Simkl' description='Also scrobbles anime, found on Simkl by their AniList and MyAnimeList ids, with the episode numbers of AniList.'>
    <div class='custom-switch'>
      <input type='checkbox' id='simkl-scrobble-anime' bind:checked={settings.simklScrobbleAnime} disabled={!settings.simklScrobble} />
      <label for='simkl-scrobble-anime'>{settings.simklScrobbleAnime ? 'On' : 'Off'}</label>
    </div>
  </SettingCard>
{/if}

<h4 class='mb-10 font-weight-bold'>MDBList</h4>
<SettingCard title='MDBList Account' description={mdblistDescription}>
  <div class='d-flex flex-column align-items-md-end mw-full'>
    <div class='font-weight-semi-bold text-truncate mw-full mb-5' title={mdblistText}>{mdblistText}</div>
    {#if mdblist.available}
      {#if mdblist.state === 'linking'}
        <div class='text-muted mb-5 text-md-right'>Sign in to MDBList and allow Tsumi in your browser, then come back here.</div>
        <div class='d-flex'>
          <button type='button' use:click={mdblistOpenSignIn} class='btn btn-primary d-flex align-items-center justify-content-center mr-10'><span class='text-truncate'>Open MDBList again</span></button>
          <button type='button' use:click={mdblistCancel} class='btn btn-danger d-flex align-items-center justify-content-center'><span class='text-truncate'>Cancel</span></button>
        </div>
      {:else if mdblist.state === 'connected'}
        <button type='button' use:click={mdblistUnlink} class='btn btn-danger d-flex align-items-center justify-content-center'><span class='text-truncate'>Disconnect</span></button>
      {:else if mdblist.signIn && !mdblistUseKey}
        <button type='button' use:click={mdblistLink} class='btn btn-primary d-flex align-items-center justify-content-center'><span class='text-truncate'>Connect</span></button>
        <button type='button' use:click={() => { mdblistUseKey = true }} class='btn btn-link px-0 mt-5'><span class='text-truncate'>Use an API key instead</span></button>
      {:else}
        <form class='d-flex mw-full' on:submit|preventDefault={connectMdblist}>
          <input type='password' class='form-control bg-dark mw-full mr-10' autocomplete='off' spellcheck='false' placeholder='API key' aria-label='MDBList API key' bind:value={mdblistKey} disabled={mdblist.state === 'checking'} />
          <button type='submit' class='btn btn-primary d-flex align-items-center justify-content-center' disabled={!mdblistKey.trim() || mdblist.state === 'checking'}><span class='text-truncate'>Connect</span></button>
        </form>
        <div class='d-flex mt-5'>
          <button type='button' use:click={() => IPC.emit('open', 'https://mdblist.com/preferences/#api')} class='btn btn-link px-0'><span class='text-truncate'>Get your API key</span></button>
          {#if mdblist.signIn}
            <button type='button' use:click={() => { mdblistUseKey = false }} class='btn btn-link px-0 ml-10' disabled={mdblist.state === 'checking'}><span class='text-truncate'>Sign in with MDBList instead</span></button>
          {/if}
        </div>
      {/if}
      {#if mdblist.error}
        <div class='text-danger font-size-12 mt-5 pre-wrap text-md-right'>{mdblist.error}</div>
      {/if}
    {/if}
  </div>
</SettingCard>
{#if mdblist.state === 'connected'}
  <LibrarySyncCard tracker='mdblist' name='MDBList' bind:settings />
  <SettingCard title='Scrobble to MDBList' description='Tells MDBList what you are watching (shows and movies): it marks them watched past 80% and saves your progress when you pause or leave the player.'>
    <div class='custom-switch'>
      <input type='checkbox' id='mdblist-scrobble' bind:checked={settings.mdblistScrobble} />
      <label for='mdblist-scrobble'>{settings.mdblistScrobble ? 'On' : 'Off'}</label>
    </div>
  </SettingCard>
  <SettingCard title='Scrobble Anime to MDBList' description='Also scrobbles anime, matched to their show and episode through the TVDB / TMDB mappings of ani.zip. Some anime have no mapping or a different episode numbering and are skipped.'>
    <div class='custom-switch'>
      <input type='checkbox' id='mdblist-scrobble-anime' bind:checked={settings.mdblistScrobbleAnime} disabled={!settings.mdblistScrobble} />
      <label for='mdblist-scrobble-anime'>{settings.mdblistScrobbleAnime ? 'On' : 'Off'}</label>
    </div>
  </SettingCard>
{/if}
