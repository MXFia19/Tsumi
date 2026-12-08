<script>
  // Watch Together in the player of the TV. The Watch Together button of the PC player (PlayerW2G.svelte, top right)
  // opens this panel over the one made for a mouse (hidden): the chat, then the questions, the lobby, its members and Up
  // next with the remote (Controls.svelte). Back closes it. While it is closed, the questions waiting for an answer
  // show in a card under the button (the PC cards, with their buttons out of reach of the remote, are hidden: TvApp).
  // The rest of PlayerW2G (the bubbles of the chat, the notices, the reactions, the countdown) shows as on PC.
  import { onMount, onDestroy, tick } from 'svelte'
  import { fly, fade } from 'svelte/transition'
  import { Users } from 'lucide-svelte'
  import { anilistClient } from '@/modules/anilist.js'
  import { state } from '@/routes/w2g/components/session.js'
  import { formatClock, queueItemLabel } from '@/routes/w2g/components/sync.js'
  import { takeBack } from '../../main/remote.js'
  import { focusItem } from '../focus.js'
  import Controls from './Controls.svelte'
  import Chat from './Chat.svelte'

  /** The player is on the screen. */
  export let shown = false

  $: client = $state
  let open = false
  /** @type {HTMLElement | null} the button that opened the panel, to give it the focus back */
  let opener = null
  /** @type {(() => void) | null} */
  let release = null
  let controls

  async function openPanel (toggle) {
    if (open) return
    opener = toggle
    open = true
    release = takeBack(closePanel)
    await tick()
    controls?.focusFirst()
  }

  function closePanel () {
    if (!open) return
    open = false
    release?.()
    release = null
    closePcPanel()
    if (!shown) return
    if (opener?.isConnected) focusItem(opener)
    // Left the lobby: the button went with it, the focus goes to Play / Pause (with no focus, the arrows do nothing).
    else focusItem([...document.querySelectorAll('.tv-player [data-name="playPause"]')].find(control => control.getClientRects().length))
  }
  $: if (open && (!client || !shown)) closePanel()

  // The PC panel opens and closes with this one, hidden (TvApp): its button counts the messages unread while it is
  // closed, and keeps showing over the video while there are some; the bubbles of the chat stop while it is open.
  let passing = false
  function closePcPanel () {
    const toggle = document.querySelector('.tv-player .w2g-toggle')
    if (!document.querySelector('.tv-player .w2g-panel') || !(toggle instanceof HTMLElement)) return
    passing = true
    try { toggle.click() } finally { passing = false }
  }

  // Before the button's own handlers (click.js): window, capture phase. OK of the remote is a keydown only.
  function intercept (event) {
    if (passing || !shown || !state.value) return
    const toggle = event.target?.closest?.('.w2g-toggle')
    if (!toggle) return
    if (event.type === 'keydown' && event.key !== 'Enter') return
    // The button opens the PC panel too (it lets the event go on), unless that one is open already.
    if ((event.type === 'keydown' && event.repeat) || open || document.querySelector('.tv-player .w2g-panel')) {
      event.preventDefault()
      event.stopImmediatePropagation()
    }
    if (!(event.type === 'keydown' && event.repeat)) openPanel(toggle)
  }
  onMount(() => {
    window.addEventListener('click', intercept, true)
    window.addEventListener('keydown', intercept, true)
    return () => {
      window.removeEventListener('click', intercept, true)
      window.removeEventListener('keydown', intercept, true)
    }
  })
  onDestroy(() => release?.())

  // ---- the questions waiting while the panel is closed
  $: requests = client?.requests
  $: invites = client?.invites
  $: advance = client?.advance
  $: rejoinOffer = client?.rejoinOffer
  $: signals = client?.signals
  $: localStatus = client?.localStatus
  $: lobby = client?.lobby
  $: following = client?.following
  $: peers = client?.peers

  function mediaLabel ({ media, episode }) {
    return [anilistClient.title(media) || 'a title', client.episodeLabel(episode)].filter(Boolean).join(' · ')
  }
  function requestText ({ name, kind, time }) {
    if (kind === 'pause') return `${name} wants to pause`
    if (kind === 'play') return `${name} wants to resume`
    return `${name} wants to jump to ${formatClock(time)}`
  }
  // The stores are passed so the offer is read again whenever one of them changes.
  function readJoinOffer (client, ..._stores) {
    return client?.isFollowing ? client.joinOffer() : null
  }
  $: joinOffer = readJoinOffer(client, $signals, $localStatus, $lobby, $following, $peers)
  function waitingTexts (advance, requests, invites, joinOffer, rejoin) {
    return [
      ...(advance ? [`Up next: ${queueItemLabel(advance.item)}`] : []),
      ...(requests || []).map(requestText),
      ...(invites || []).map(invite => `${invite.name} invites you to watch ${mediaLabel(invite)}`),
      ...(joinOffer ? [`${joinOffer.name} is watching ${mediaLabel(joinOffer)}`] : []),
      ...(rejoin ? [`The lobby is watching ${mediaLabel(rejoin)}`] : [])
    ]
  }
  $: waiting = !client || open ? [] : waitingTexts($advance, $requests, $invites, joinOffer, $rejoinOffer)

  function grouped (code) {
    return String(code).match(/.{1,4}/g)?.join(' ') ?? ''
  }
</script>

{#if shown && waiting.length}
  <div class='waiting' transition:fade={{ duration: 150 }}>
    {#each waiting.slice(0, 3) as text, index (index)}<div class='text'>{text}</div>{/each}
    <div class='how'><Users size='2.4rem' /><span>To answer: the Watch Together button, top right</span></div>
  </div>
{/if}

{#if open && client}
  <div class='panel' transition:fly={{ x: 60, duration: 150 }} role='dialog' aria-label='Watch Together'>
    <div class='header'>
      <Users size='3.2rem' strokeWidth='2.2' />
      <span class='name'>Watch Together</span>
      <span class='lobby-code'>{grouped(client.code)}</span>
    </div>
    <div class='chat'><Chat {client} limit={30} /></div>
    <div class='controls'>
      <Controls {client} player bind:this={controls} />
    </div>
  </div>
{/if}

<style>
  .waiting {
    position: fixed;
    top: 9rem;
    right: 2.4rem;
    width: 56rem;
    padding: 2rem 2.4rem;
    border-radius: 1.6rem;
    background: rgba(12, 13, 15, .88);
    box-shadow: inset 0 0 0 .25rem #02a9ff;
    color: #fff;
    pointer-events: none;
  }
  .waiting .text {
    margin-bottom: 1rem;
    font-size: 2.5rem;
    font-weight: 600;
    overflow-wrap: anywhere;
  }
  .how {
    display: flex;
    align-items: center;
    font-size: 2.1rem;
    color: #9aa0a6;
  }
  .how span {
    margin-left: 1rem;
  }
  .panel {
    position: fixed;
    top: 0;
    right: 0;
    bottom: 0;
    width: 80rem;
    display: flex;
    flex-direction: column;
    background: #17191c;
    box-shadow: -2rem 0 6rem rgba(0, 0, 0, .6);
    color: #e8eaed;
  }
  .header {
    flex-shrink: 0;
    display: flex;
    align-items: center;
    padding: 4rem 4rem 1.6rem;
  }
  .header .name {
    margin-left: 1.6rem;
    font-size: 3.4rem;
    font-weight: 700;
    color: #fff;
  }
  .header .lobby-code {
    margin-left: auto;
    font-family: monospace;
    font-size: 2.4rem;
    color: #9aa0a6;
    white-space: nowrap;
  }
  .chat {
    flex-shrink: 0;
    height: 26rem;
    margin: 0 4rem;
    border-bottom: .1rem solid rgba(255, 255, 255, .1);
  }
  .controls {
    flex: 1;
    min-height: 0;
    padding: 2rem 3rem 0;
    overflow-y: auto;
  }
  .controls::-webkit-scrollbar {
    display: none;
  }
</style>
