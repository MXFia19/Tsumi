<script>
  // The website's two screens: joining a lobby (its code, or the link of an invite: the code is in it), then the lobby.
  import { onDestroy } from 'svelte'
  import { W2GClient } from '@/routes/w2g/components/w2g.js'
  import { parseLobbyCode } from '@/routes/w2g/components/sync.js'
  import { settings } from '@/modules/settings.js'
  import Lobby from './Lobby.svelte'

  /** @type {W2GClient | null} */
  let client = null
  let codeText = parseLobbyCode(location.hash) || parseLobbyCode(location.search) || ''
  let name = settings.value.w2gDisplayName || ''
  let error = ''
  let notice = ''

  $: code = parseLobbyCode(codeText)

  function open (lobbyCode) {
    const displayName = name.trim().slice(0, 32)
    if (!displayName) {
      error = 'Type your name: the others see it next to your messages.'
      return
    }
    settings.value = { ...settings.value, w2gDisplayName: displayName }
    error = ''
    notice = ''
    const next = new W2GClient(lobbyCode || undefined, { displayName, relayWatch: true })
    next.on('kicked', () => leave('The host removed you from the lobby.'))
    client = next
    history.replaceState(null, '', `#${next.code}`)
  }

  function join () {
    if (!code) {
      error = 'A lobby code has 16 characters, digits and letters a to f. Paste the code or the invite link.'
      return
    }
    open(code)
  }

  function leave (message = '') {
    const previous = client
    client = null
    previous?.destroy()
    notice = message
    history.replaceState(null, '', location.pathname + location.search.replace(/[?&]c=[^&]*/, ''))
  }

  onDestroy(() => client?.destroy())
  // Closing the tab: the others see us leave at once.
  window.addEventListener('pagehide', () => client?.destroy())
</script>

{#if client}
  {#key client}
    <Lobby {client} on:leave={() => leave()} />
  {/key}
{:else}
  <main class='join'>
    <div class='card'>
      <div class='brand'>
        <svg viewBox='0 0 64 64' width='44' height='44' aria-hidden='true'><rect width='64' height='64' rx='14' fill='#02a9ff' /><path d='M25 19l22 13-22 13z' fill='white' /></svg>
        <div>
          <h1>Watch Together</h1>
          <div class='sub'>With friends on the Tsumi app, from your browser</div>
        </div>
      </div>

      {#if notice}<div class='notice'>{notice}</div>{/if}

      <form on:submit|preventDefault={join}>
        <label for='code'>Lobby code or invite link</label>
        <input id='code' class='field mono' bind:value={codeText} placeholder='16 characters, e.g. 3f9a 0c12 …' autocomplete='off' spellcheck='false' />
        <label for='name'>Your name</label>
        <input id='name' class='field' bind:value={name} maxlength='32' placeholder='How the others see you' autocomplete='nickname' />
        {#if error}<div class='error'>{error}</div>{/if}
        <div class='actions'>
          <button class='btn primary' type='submit'>Join the lobby</button>
          <button class='btn' type='button' on:click={() => open(null)}>Create a lobby</button>
        </div>
      </form>

      <div class='how'>
        <p><b>Nothing to install.</b> You watch the episode a lobby member plays on the Tsumi app: your browser plays its link when it can, else their video comes straight from their computer, with the subtitles. Play, pause and jumps are shared with everyone.</p>
        <p>Someone has to be watching the episode on the app. With nobody on the app, the lobby has the chat and voice, but no video.</p>
      </div>
    </div>
  </main>
{/if}

<style>
  .join {
    min-height: 100%;
    display: flex;
    align-items: center;
    justify-content: center;
    padding: 2rem 1rem;
    background: radial-gradient(1200px 600px at 50% -10%, rgba(2, 169, 255, .14), transparent 60%);
  }
  .card {
    width: 100%;
    max-width: 30rem;
    padding: 2rem;
    border-radius: 1.2rem;
    background: var(--panel);
    box-shadow: 0 1.5rem 4rem rgba(0, 0, 0, .45);
  }
  .brand {
    display: flex;
    align-items: center;
    gap: 1rem;
    margin-bottom: 1.6rem;
  }
  h1 {
    margin: 0;
    font-size: 1.6rem;
  }
  .sub {
    color: var(--muted);
  }
  form {
    display: flex;
    flex-direction: column;
  }
  label {
    margin: .9rem 0 .35rem;
    font-size: .85rem;
    font-weight: 600;
    color: var(--muted);
  }
  .mono {
    font-family: ui-monospace, Consolas, monospace;
  }
  .actions {
    display: flex;
    flex-wrap: wrap;
    gap: .6rem;
    margin-top: 1.3rem;
  }
  .error {
    margin-top: .7rem;
    color: var(--danger);
  }
  .notice {
    padding: .7rem .9rem;
    border-radius: .6rem;
    background: rgba(255, 92, 92, .12);
  }
  .how {
    margin-top: 1.6rem;
    padding-top: 1rem;
    border-top: 1px solid var(--line);
    font-size: .9rem;
    color: var(--muted);
  }
  .how p {
    margin: .5rem 0;
  }
  .how b {
    color: var(--text);
  }
</style>
