<script>
  // Watch Together: create a lobby, or join one with its code (16 characters typed on the keyboard of the TV: the
  // tsumi://w2g/ links of an invite cannot reach a webOS app). Then the lobby: what to do on the left (Controls.svelte),
  // its code and its chat on the right. The engine is the one of the PC app (routes/w2g, the same lobbies as the PC and
  // iPhone apps): an episode started by a member plays here with the extensions of the TV, in sync, in the player.
  import { tick } from 'svelte'
  import { Plus, UserPlus, Pencil } from 'lucide-svelte'
  import { click } from '@/modules/click.js'
  import { settings } from '@/modules/settings.js'
  import Helper from '@/modules/helper.js'
  import { state } from '@/routes/w2g/components/session.js'
  import { parseLobbyCode } from '@/routes/w2g/components/sync.js'
  import { joinLobby } from '@/routes/w2g/WatchTogetherPage.svelte'
  import Keyboard from './settings/Keyboard.svelte'
  import Controls from './w2g/Controls.svelte'
  import Chat from './w2g/Chat.svelte'
  import { row, rows, focusItem, focusPage } from './focus.js'

  const loggedIn = !!Helper.getUser()
  $: client = $state

  /** @type {{ props: object, from: Element | null } | null} */
  let keyboard = null

  function create () {
    // The TV shows the code of its lobby: no invite link copied to a clipboard nobody can paste from.
    joinLobby(undefined, { copyInvite: false })
  }

  function join () {
    keyboard = {
      from: document.activeElement,
      props: {
        title: 'Join a lobby',
        description: 'Type the code of the lobby: 16 characters, digits and letters a to f. Whoever made the lobby sees it in Watch Together.',
        placeholder: 'Lobby code',
        layout: 'hex',
        maxLength: 16,
        submit: (text) => {
          const code = parseLobbyCode(text)
          if (!code) return 'A code has 16 characters: digits and letters a to f.'
          if (state.value?.code !== code) joinLobby(code)
        }
      }
    }
  }

  function rename () {
    keyboard = {
      from: document.activeElement,
      props: {
        title: 'Your name in the lobby',
        description: 'The others see it next to your messages. Signed in, they see the name of your account.',
        initial: $settings.w2gDisplayName || '',
        placeholder: 'Your name',
        maxLength: 32,
        submit: (text) => { $settings.w2gDisplayName = text.trim().slice(0, 32) }
      }
    }
  }

  async function closeKeyboard (closed) {
    if (keyboard !== closed) return
    keyboard = null
    await tick()
    if (closed.from?.isConnected) focusItem(/** @type {HTMLElement} */ (closed.from))
    else focusPage()
  }

  /** The code in groups of 4, easier to read out and to type. */
  function grouped (code) {
    return String(code).match(/.{1,4}/g)?.join(' ') ?? ''
  }

  // Created, joined or left: what had the focus went with the screen left, the focus goes into the one shown.
  async function enter (_client) {
    await tick()
    if (keyboard) return
    const active = document.activeElement
    if (!active || active === document.body || !active.isConnected) focusPage()
  }
  $: enter(client)
</script>

<div class='tv-w2g' data-page use:rows>
  <h1>Watch Together</h1>
  {#if !client}
    <p class='intro'>Watch with friends on a PC, an iPhone or another TV: the same episode at the same moment, with a chat.</p>
    <div class='choices' data-row use:row={{ menu: true }}>
      <div class='choice' data-item use:click={create}>
        <Plus size='6rem' strokeWidth='2' />
        <div class='title'>Create a lobby</div>
        <div class='description'>Your friends join it with its code</div>
      </div>
      <div class='choice' data-item use:click={join}>
        <UserPlus size='6rem' strokeWidth='2' />
        <div class='title'>Join a lobby</div>
        <div class='description'>Type the code of a friend's lobby</div>
      </div>
      {#if !loggedIn}
        <div class='choice' data-item use:click={rename}>
          <Pencil size='6rem' strokeWidth='2' />
          <div class='title'>Your name</div>
          <div class='description'>{$settings.w2gDisplayName || 'Not set: the others see "Guest" and a number'}</div>
        </div>
      {/if}
    </div>
    <p class='hint'>Everyone plays the episode with their own extensions: the TV needs one, in Settings › Extensions.</p>
  {:else}
    <div class='controls'>
      <Controls {client} menu />
    </div>
    <div class='side'>
      <div class='code-card'>
        <div class='label'>Lobby code</div>
        <div class='lobby-code'>{grouped(client.code)}</div>
        <div class='how'>On a PC or an iPhone: Watch Together, then Join Lobby with this code.</div>
      </div>
      <div class='chat-title'>Chat</div>
      <div class='chat'><Chat {client} /></div>
    </div>
  {/if}
</div>

{#if keyboard}
  {@const current = keyboard}
  <Keyboard {...current.props} onClose={() => closeKeyboard(current)} />
{/if}

<style>
  .tv-w2g {
    position: absolute;
    top: 0;
    left: 0;
    right: 0;
    bottom: 0;
    overflow: hidden;
  }
  h1 {
    margin: 6rem 0 0 14rem;
    font-size: 4.8rem;
    font-weight: 700;
    color: #fff;
  }
  .intro {
    margin: 2rem 0 0 14rem;
    max-width: 120rem;
    font-size: 2.8rem;
    color: #c2c7cd;
  }
  .choices {
    display: flex;
    margin: 6rem 0 0 14rem;
  }
  .choice {
    display: flex;
    flex-direction: column;
    justify-content: flex-end;
    width: 46rem;
    height: 32rem;
    margin-right: 4rem;
    padding: 3.6rem;
    border-radius: 2rem;
    background: rgba(255, 255, 255, .06);
    color: #e8eaed;
    outline: none;
    cursor: pointer;
  }
  .choice :global(svg) {
    margin-bottom: auto;
    color: #02a9ff;
  }
  .choice .title {
    font-size: 3.4rem;
    font-weight: 700;
  }
  .choice .description {
    margin-top: .8rem;
    font-size: 2.3rem;
    opacity: .7;
  }
  .choice:focus {
    background: #fff;
    color: #0b0c0e;
    box-shadow: 0 0 0 .45rem #02a9ff !important;
  }
  .hint {
    margin: 5rem 0 0 14rem;
    font-size: 2.4rem;
    color: #80868d;
  }
  .controls {
    position: absolute;
    top: 15rem;
    left: 13rem;
    width: 94rem;
    bottom: 0;
    overflow-y: auto;
  }
  .controls::-webkit-scrollbar {
    display: none;
  }
  .side {
    position: absolute;
    top: 6rem;
    left: 113rem;
    right: 7rem;
    bottom: 5rem;
    display: flex;
    flex-direction: column;
  }
  .code-card {
    flex-shrink: 0;
    padding: 2.8rem 3.2rem;
    border-radius: 2rem;
    background: rgba(2, 169, 255, .14);
  }
  .label, .chat-title {
    font-size: 2.2rem;
    font-weight: 700;
    letter-spacing: .1rem;
    text-transform: uppercase;
    color: #80868d;
  }
  .lobby-code {
    margin: 1rem 0 1.2rem;
    font-family: monospace;
    font-size: 5.6rem;
    font-weight: 700;
    letter-spacing: .3rem;
    color: #fff;
    white-space: nowrap;
  }
  .how {
    font-size: 2.3rem;
    color: #c2c7cd;
  }
  .chat-title {
    margin: 3.6rem 0 1rem;
  }
  .chat {
    flex: 1;
    min-height: 0;
  }
</style>
