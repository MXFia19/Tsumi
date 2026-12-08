<script>
  import { onDestroy } from 'svelte'
  import { click } from '@/modules/click.js'
  import { IPC } from '@/modules/bridge.js'
  import { SUPPORTS } from '@/modules/support.js'
  import SettingCard from '@/routes/settings/components/SettingCard.svelte'
  import { keyLabel } from '@/routes/w2g/components/voice.js'
  export let settings

  // Settings > Social: Watch Together (sync and voice chat) and the Discord rich presence.

  // Watch Together push-to-talk key: the next key pressed while the field has the focus.
  let capturingKey = false
  function captureKey (event) {
    if (!capturingKey || event.key === 'Tab') return
    event.preventDefault()
    event.stopPropagation()
    if (event.key !== 'Escape') settings.w2gPushToTalkKey = event.code
    capturingKey = false
    event.currentTarget.blur()
  }

  // Discord account linked through the Discord Social SDK (Electron main process, see electron/src/main/discordSocial.js).
  /** @type {{ available: boolean, state: string, name: string, error: string }} */
  let discordAccount = { available: false, state: 'unavailable', name: '', error: '' }
  /** @type {Record<string, string>} */
  const discordAccountLabels = {
    unlinked: 'Not linked',
    linking: 'Linking…',
    connecting: 'Connecting…',
    linked: 'Linked, Rich Presence is disabled'
  }
  $: discordAccountText = discordAccount.state === 'connected' ? `Connected as ${discordAccount.name}` : (discordAccountLabels[discordAccount.state] || 'Not linked')
  if (SUPPORTS.discord) {
    IPC.invoke('discord-social:status').then((/** @type {any} */ status) => { if (status) discordAccount = status }).catch(() => {})
    IPC.on('discord-social:status', (/** @type {any} */ status) => { discordAccount = status })
    onDestroy(() => IPC.off('discord-social:status'))
  }
</script>

<h4 class='mb-10 font-weight-bold'>Watch Together Settings</h4>
<SettingCard title='Auto-Sync' description='In a Watch Together lobby, jumps to the host’s position when your video drifts more than 2 seconds away while you both play the same episode. At most once every 10 seconds, and nobody else is told.'>
  <div class='custom-switch'>
    <input type='checkbox' id='player-w2g-autosync' bind:checked={settings.w2gAutoSync} />
    <label for='player-w2g-autosync'>{settings.w2gAutoSync ? 'On' : 'Off'}</label>
  </div>
</SettingCard>
<SettingCard title='Lower the Video While Someone Speaks' description='In Watch Together voice chat, plays the video at 30% of its volume while another member is talking.'>
  <div class='custom-switch'>
    <input type='checkbox' id='player-w2g-ducking' bind:checked={settings.w2gVoiceDucking} />
    <label for='player-w2g-ducking'>{settings.w2gVoiceDucking ? 'On' : 'Off'}</label>
  </div>
</SettingCard>
<SettingCard title='Share My Episode With the Website' description={`Members who joined your Watch Together lobby from the website, without the app, get the link of the episode you play, and their browser plays it when it can. Links opened with something of yours (torrents, downloads, an addon or debrid key, a cookie) are never given.${SUPPORTS.relaySend ? ' Otherwise they watch through your video: your picture (subtitles included) and sound go straight to them, up to 4 people. Each one uses part of your upload, about 2 to 4 Mb/s.' : ''}`}>
  <div class='custom-switch'>
    <input type='checkbox' id='player-w2g-relay' bind:checked={settings.w2gRelay} />
    <label for='player-w2g-relay'>{settings.w2gRelay ? 'On' : 'Off'}</label>
  </div>
</SettingCard>
<SettingCard title='Push-to-Talk' description='In Watch Together voice chat, your microphone only sends sound while you hold the push-to-talk key.'>
  <div class='custom-switch'>
    <input type='checkbox' id='player-w2g-ptt' bind:checked={settings.w2gPushToTalk} />
    <label for='player-w2g-ptt'>{settings.w2gPushToTalk ? 'On' : 'Off'}</label>
  </div>
</SettingCard>
{#if settings.w2gPushToTalk}
  <SettingCard title='Push-to-Talk Key' description='Click the field, then press the key to hold while talking. Escape cancels.'>
    <input
      type='text'
      readonly
      class='form-control text-center w-150 pointer'
      aria-label='Push-to-talk key'
      value={capturingKey ? 'Press a key…' : keyLabel(settings.w2gPushToTalkKey)}
      on:focus={() => { capturingKey = true }}
      on:blur={() => { capturingKey = false }}
      on:keydown={captureKey} />
  </SettingCard>
{/if}
<!-- Watch Together v2.5 (common/routes/w2g/PROTOCOL.md "TURN server"): optional relay, empty by default. -->
<SettingCard title='TURN Server' description='Optional relay for Watch Together when members cannot connect directly (mobile networks, strict firewalls): a turn: or turns: URL, with its username and credential. Leave empty to connect directly. Used from the next lobby.'>
  <div class='d-flex flex-column w-250 mw-full'>
    <input type='text' class='form-control bg-dark mb-5' placeholder='turn:example.com:3478' autocomplete='off' spellcheck='false' aria-label='TURN server URL' bind:value={settings.w2gTurnUrl} />
    <input type='text' class='form-control bg-dark mb-5' placeholder='Username' autocomplete='off' spellcheck='false' aria-label='TURN username' bind:value={settings.w2gTurnUsername} />
    <input type='password' class='form-control bg-dark' placeholder='Credential' autocomplete='off' aria-label='TURN credential' bind:value={settings.w2gTurnCredential} />
  </div>
</SettingCard>

{#if SUPPORTS.discord}
  <h4 class='mb-10 font-weight-bold'>Rich Presence Settings</h4>
  <SettingCard title='Discord Rich Presence' description={'Enables the use of Discord rich presence to display app activity.\nFull enables complete rich presence support showing anime details, limited reduces what is seen not showing the currently played anime and episode, disabled completely disables rich presence.'}>
    <select class='form-control bg-dark w-100 mw-full text-truncate' bind:value={settings.enableRPC}>
      <option value='full' selected>Full</option>
      <option value='limited'>Limited</option>
      <option value='disabled'>Disabled</option>
    </select>
  </SettingCard>
  {#if discordAccount.available}
    <SettingCard title='Discord Account' description='Link your Discord account to show your activity even when the Discord app is closed. Without a linked account, rich presence only works while the Discord app is running.'>
      <div class='d-flex flex-column align-items-md-end w-200 mw-full'>
        <div class='font-weight-semi-bold text-truncate mw-full mb-5' title={discordAccountText}>{discordAccountText}</div>
        {#if discordAccount.state === 'unlinked'}
          <button type='button' use:click={() => IPC.emit('discord-social:link')} class='btn btn-primary d-flex align-items-center justify-content-center'><span class='text-truncate'>Link</span></button>
        {:else}
          <button type='button' use:click={() => IPC.emit('discord-social:unlink')} class='btn btn-danger d-flex align-items-center justify-content-center'><span class='text-truncate'>{discordAccount.state === 'linking' ? 'Cancel' : 'Unlink'}</span></button>
        {/if}
        {#if discordAccount.error}
          <div class='text-danger font-size-12 mt-5 pre-wrap text-md-right'>{discordAccount.error}</div>
        {/if}
      </div>
    </SettingCard>
  {/if}
  <SettingCard title='Second Discord Button' description={'The first button opens the title on AniList (or TMDB for shows and movies). During Watch Together, the second button is always "Join Watch Together".\nOutside Watch Together, choose what the second button opens.'}>
    <select class='form-control bg-dark w-100 mw-full text-truncate' bind:value={settings.rpcSecondButton}>
      <option value='mal' selected>MyAnimeList</option>
      <option value='download'>Download Tsumi</option>
    </select>
  </SettingCard>
  <SettingCard title='Adult Content on Discord' description={'What your Discord status shows while you watch adult content (hentai).\nHide the title shows "Watching something" without the title, cover or links, hide activity shows nothing, show normally shows it like anything else.'}>
    <select class='form-control bg-dark w-100 mw-full text-truncate' bind:value={settings.rpcHideAdult}>
      <option value='title' selected>Hide the title</option>
      <option value='hidden'>Hide activity</option>
      <option value='off'>Show normally</option>
    </select>
  </SettingCard>
{/if}

<style>
  .w-200 {
    width: 20rem;
  }
</style>
