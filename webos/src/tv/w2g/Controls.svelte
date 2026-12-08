<script>
  // A Watch Together lobby with the remote, on the Watch Together page and in the panel of the player: one line per
  // thing to do (↑ / ↓), the buttons of a line side by side (← / →: a member, an item of Up next, a question to answer).
  // The questions come first (the host asking to pause, an invite, Up next counting down), then the lobby, its members
  // and Up next, as in the PC lobby (routes/w2g/components/Lobby.svelte, PlayerW2G.svelte, Queue.svelte).
  // The text (a message, a name) is typed on the keyboard of the TV settings; what cannot be undone asks first.
  import { afterUpdate, tick } from 'svelte'
  import { readable } from 'svelte/store'
  import { toast } from 'svelte-sonner'
  import {
    MonitorPlay, Play, X, Check, Hand, Timer, Crown, RefreshCw, MessageSquare, Headphones, HeadphoneOff, Mic, MicOff,
    UserX, ThumbsUp, ChevronUp, ChevronDown, ListPlus, DoorOpen, Pencil, Volume2, VolumeX, Users
  } from 'lucide-svelte'
  import { click } from '@/modules/click.js'
  import { settings } from '@/modules/settings.js'
  import Helper from '@/modules/helper.js'
  import { anilistClient } from '@/modules/anilist.js'
  import { state, queueResultText } from '@/routes/w2g/components/session.js'
  import { REACTIONS, formatClock, queueItemLabel, episodeLabelFor, nowPlayingLabel } from '@/routes/w2g/components/sync.js'
  import Keyboard from '../settings/Keyboard.svelte'
  import Confirm from '../settings/Confirm.svelte'
  import { row, rows, rowTarget, focusItem } from '../focus.js'

  /** @type {import('@/routes/w2g/components/w2g.js').W2GClient} */
  export let client
  /** The panel of the player: the reactions, the tools of an episode being watched. */
  export let player = false
  /** ← on the first button of a line goes to the menu (the Watch Together page). */
  export let menu = false

  // Sync badges age with time (No signal, the drift of a member).
  const clock = readable(Date.now(), set => {
    const interval = setInterval(() => set(Date.now()), 1000)
    return () => clearInterval(interval)
  })

  const loggedIn = !!Helper.getUser()

  $: lobby = client.lobby
  $: peers = client.peers
  $: signals = client.signals
  $: localStatus = client.localStatus
  $: following = client.following
  $: rejoinOffer = client.rejoinOffer
  $: requests = client.requests
  $: invites = client.invites
  $: advance = client.advance
  $: queue = client.queue
  $: voice = client.voice
  $: voiceStates = client.voiceStates
  $: voiceLinks = client.voiceLinks

  // The stores are passed so the values are computed again whenever one of them changes.
  function listMembers (client, now, ..._stores) {
    return client.describeMembers(now)
  }
  function readJoinOffer (client, ..._stores) {
    return client.joinOffer()
  }
  function readHostPaused (client, ..._stores) {
    return client.hostPaused()
  }
  function queueShown (client, ..._stores) {
    return client.queueAvailable
  }
  function nextOffer (client, ..._stores) {
    return client.nextEpisodeOffer()
  }
  $: members = listMembers(client, $clock, $peers, $lobby, $signals, $localStatus, $voice, $voiceStates, $voiceLinks)
  // The client compares member keys: another device of our account is not us.
  $: isHost = !!$lobby && client.isHost
  $: hostMode = $lobby.hostId != null && $lobby.mode === 'host'
  $: watching = $localStatus.state !== 'idle'
  $: locked = hostMode && !isHost && $following
  $: canCountdown = $following && (isHost || !hostMode)
  $: hostPaused = player && locked ? readHostPaused(client, $clock, $signals) : false
  $: joinOffer = readJoinOffer(client, $clock, $signals, $localStatus, $lobby, $following, $peers)
  $: canInviteAll = isHost && members.some(member => member.canInvite)
  $: hasQueue = queueShown(client, $lobby, $peers)
  $: next = hasQueue ? nextOffer(client, $queue, $lobby, $peers) : null
  $: nextLabel = next ? episodeLabelFor({ episode: next.episode, format: next.media?.format, episodes: next.media?.episodes }) : ''

  function mediaLabel ({ media, episode }) {
    return [anilistClient.title(media) || 'a title', client.episodeLabel(episode)].filter(Boolean).join(' · ')
  }

  function requestText ({ name, kind, time }) {
    if (kind === 'pause') return `${name} wants to pause`
    if (kind === 'play') return `${name} wants to resume`
    return `${name} wants to jump to ${formatClock(time)}`
  }

  /** Progress bar of a question with a time limit, set once so the updates of the list do not restart it. */
  function timerBar (node, endsAt) {
    node.style.animationDuration = `${Math.max(0, endsAt - Date.now())}ms`
  }

  function watchingText (member) {
    return [nowPlayingLabel(member.nowPlaying), member.source].filter(Boolean).join(' · ')
  }

  function avatarOf (member) {
    return member.user?.avatar?.medium || member.user?.picture || ''
  }

  function addedBy (item) {
    return String(item.addedBy) === client.selfId ? 'you' : (item.addedByName || 'someone')
  }

  function mine (item) {
    return String(item.addedBy) === client.selfId
  }

  // ---- the keyboard and the questions, over the lobby
  /** @type {{ kind: 'keyboard' | 'confirm', props: object, from: Element | null, line: Element | null, index: number } | null} */
  let overlay = null
  function openOverlay (kind, props) {
    const from = document.activeElement
    const line = from?.closest?.('[data-row]') ?? null
    overlay = { kind, props, from, line, index: allLines().indexOf(line) }
  }
  async function closeOverlay (closed) {
    if (overlay !== closed) return
    overlay = null
    await tick()
    // After the action too (Make host, Remove...), which may take the button away.
    await tick()
    if (closed.from?.isConnected) focusItem(/** @type {HTMLElement} */ (closed.from))
    else focusNear(closed.line, closed.index)
  }

  function writeMessage () {
    openOverlay('keyboard', {
      title: 'Send a message',
      description: 'To everyone in the lobby.',
      placeholder: 'Your message',
      maxLength: 500,
      submit: (text) => {
        const value = text.trim()
        if (value) client.message(value)
      }
    })
  }

  function rename () {
    openOverlay('keyboard', {
      title: 'Your name in the lobby',
      description: 'The others see it next to your messages. Signed in, they see the name of your account.',
      initial: $settings.w2gDisplayName || '',
      placeholder: 'Your name',
      maxLength: 32,
      submit: (text) => {
        const value = text.trim().slice(0, 32)
        $settings.w2gDisplayName = value
        client.setDisplayName(value)
      }
    })
  }

  function makeHost (member) {
    openOverlay('confirm', {
      title: `Make ${member.name} the host?`,
      text: ['The host chooses who controls the playback and can remove members. You stay in the lobby.'],
      button: 'Make host',
      onConfirm: () => client.transferHost(member.userId)
    })
  }

  function remove (member) {
    openOverlay('confirm', {
      title: `Remove ${member.name}?`,
      text: ['They leave the lobby and cannot come back to it.'],
      button: 'Remove',
      danger: true,
      onConfirm: () => client.kick(member.userId)
    })
  }

  function leave () {
    openOverlay('confirm', {
      title: 'Leave the lobby?',
      text: [isHost ? 'Another member becomes the host.' : 'You can join it again with its code.'],
      button: 'Leave',
      danger: true,
      onConfirm: () => {
        client.destroy()
        if (state.value === client) state.value = null
      }
    })
  }

  function addNext () {
    toast('Watch Together', { description: queueResultText(client.addNextEpisode(anilistClient.title(next.media))) })
  }

  function inviteAll () {
    const count = client.inviteAllNotWatching()
    toast('Watch Together', { description: count ? `Invited ${count} member${count > 1 ? 's' : ''}` : 'Nobody to invite' })
  }

  // ---- the focus, when its line goes away (a question answered, a member who left, an item played): the next line
  // that has a button, else the one before (not Leave the lobby, after the last member or item).
  let list
  /** @type {Element | null} */
  let lastLine = null
  let lastIndex = 0
  let hadFocus = false
  function remember (event) {
    const line = event.target.closest?.('[data-row]')
    if (!line || !list?.contains(line)) return
    lastLine = line
    lastIndex = allLines().indexOf(line)
    hadFocus = true
  }
  function onFocusOut (event) {
    // Elsewhere on purpose (the menu). A line taken away with the focus fires nothing: the focus is then brought back.
    if (event.relatedTarget && !list?.contains(event.relatedTarget)) hadFocus = false
  }
  const usable = (line) => !!line.querySelector('[data-item]')
  function allLines () {
    return list ? [...list.querySelectorAll('[data-row]')] : []
  }
  function focusable () {
    return allLines().filter(usable)
  }
  /**
   * @param {Element | null} line the line that had the focus
   * @param {number} index its place then: when it is gone, the line now at that place is the one that followed it
   */
  function focusNear (line, index) {
    const lines = allLines()
    const at = line?.isConnected && lines.includes(line) ? lines.indexOf(line) : Math.min(Math.max(index, 0), lines.length - 1)
    const target = lines.slice(at).find(other => usable(other) && !other.classList.contains('leave')) || lines.slice(0, at).reverse().find(usable) || lines.find(usable)
    if (target) focusItem(/** @type {HTMLElement} */ (rowTarget(target)), 'center')
  }
  afterUpdate(() => {
    if (overlay || !hadFocus) return
    const active = document.activeElement
    if (active && active !== document.body && active.isConnected) return
    focusNear(lastLine, lastIndex)
  })

  /** The first line, to give the focus to the list. */
  export function focusFirst () {
    const line = focusable()[0]
    return !!line && focusItem(/** @type {HTMLElement} */ (rowTarget(line)), 'center')
  }
</script>

<!-- svelte-ignore a11y-no-static-element-interactions -->
<div class='w2g-controls' class:player bind:this={list} use:rows
  on:focusin={remember} on:keydown|capture={remember} on:focusout={onFocusOut}>
  <!-- Questions to answer -->
  {#if $advance}
    <div class='question' data-row use:row={{ menu }}>
      <div class='text'>Up next: {queueItemLabel($advance.item)}</div>
      <div class='buttons'>
        <div class='button primary' data-item use:click={() => client.advanceNow()}><Play size='2.6rem' /><span>Play now</span></div>
        <div class='button' data-item use:click={() => client.cancelAdvance()}><X size='2.6rem' /><span>Cancel</span></div>
      </div>
      {#key $advance.endsAt}<div class='timer' use:timerBar={$advance.endsAt}></div>{/key}
    </div>
  {/if}
  {#each $requests as request (request.id)}
    <div class='question' data-row use:row={{ menu }}>
      <div class='text'>{requestText(request)}</div>
      <div class='buttons'>
        <div class='button primary' data-item use:click={() => client.answerRequest(request.id, true)}><Check size='2.6rem' /><span>Accept</span></div>
        <div class='button' data-item use:click={() => client.answerRequest(request.id, false)}><X size='2.6rem' /><span>Decline</span></div>
      </div>
      <div class='timer' use:timerBar={request.expiresAt}></div>
    </div>
  {/each}
  {#each $invites as invite (invite.from)}
    <div class='question' data-row use:row={{ menu }}>
      <div class='text'>{invite.name} invites you to watch {mediaLabel(invite)}</div>
      <div class='buttons'>
        <div class='button primary' data-item use:click={() => client.joinInvite(invite.from)}><MonitorPlay size='2.6rem' /><span>Join</span></div>
        <div class='button' data-item use:click={() => client.dismissInvite(invite.from)}><X size='2.6rem' /><span>Dismiss</span></div>
      </div>
    </div>
  {/each}
  {#if joinOffer}
    <div class='question' data-row use:row={{ menu }}>
      <div class='text'>{joinOffer.name} is watching {mediaLabel(joinOffer)}</div>
      <div class='buttons'>
        <div class='button primary' data-item use:click={() => client.joinPlayback()}><MonitorPlay size='2.6rem' /><span>Join</span></div>
      </div>
    </div>
  {/if}
  {#if $rejoinOffer}
    <div class='question' data-row use:row={{ menu }}>
      <div class='text'>The lobby is watching {mediaLabel($rejoinOffer)}</div>
      <div class='buttons'>
        <div class='button primary' data-item use:click={() => client.rejoin()}><MonitorPlay size='2.6rem' /><span>Rejoin</span></div>
      </div>
    </div>
  {/if}

  <!-- The lobby -->
  {#if player}
    <div class='reactions' data-row use:row={{ menu }}>
      {#each REACTIONS as emoji (emoji)}
        <div class='reaction' data-item aria-label='React {emoji}' use:click={() => client.react(emoji)}>{emoji}</div>
      {/each}
    </div>
  {/if}
  <div class='line' data-row use:row={{ menu }}>
    <div class='item' data-item use:click={writeMessage}><MessageSquare size='3rem' /><div class='text'><div class='title'>Send a message</div></div></div>
  </div>
  {#if player && watching && $following}
    {#if locked}
      <div class='line' data-row use:row={{ menu }}>
        <div class='item' data-item use:click={() => client.request(hostPaused ? 'play' : 'pause')}>
          <Hand size='3rem' /><div class='text'><div class='title'>{hostPaused ? 'Ask the host to resume' : 'Ask the host to pause'}</div></div>
        </div>
      </div>
    {/if}
    {#if canCountdown}
      <div class='line' data-row use:row={{ menu }}>
        <div class='item' data-item use:click={() => client.startTogether()}>
          <Timer size='3rem' /><div class='text'><div class='title'>Start together</div><div class='description'>Everyone jumps here, then plays after 3 seconds</div></div>
        </div>
      </div>
    {/if}
  {/if}
  {#if watching && $following}
    <div class='line' data-row use:row={{ menu }}>
      {#if isHost}
        <div class='item' data-item use:click={() => client.resyncEveryone()}>
          <Crown size='3rem' /><div class='text'><div class='title'>Resync everyone</div><div class='description'>Brings everyone to your position</div></div>
        </div>
      {:else}
        <div class='item' data-item use:click={() => client.resync()}>
          <RefreshCw size='3rem' /><div class='text'><div class='title'>Resync</div><div class='description'>Jump to the position of the host</div></div>
        </div>
      {/if}
    </div>
  {/if}
  {#if canInviteAll}
    <div class='line' data-row use:row={{ menu }}>
      <div class='item' data-item use:click={inviteAll}>
        <MonitorPlay size='3rem' /><div class='text'><div class='title'>Invite everyone not watching</div><div class='description'>Each one gets a prompt to join what you watch</div></div>
      </div>
    </div>
  {/if}
  <div class='line' data-row use:row={{ menu }}>
    <div class='item' data-item role='switch' aria-checked={!$following} use:click={() => client.setFollowing(!$following)}>
      <Users size='3rem' /><div class='text'><div class='title'>Watch on my own</div><div class='description'>Play, pause and seek without following the lobby, and without moving the others</div></div>
      <div class='toggle' class:on={!$following}>{#if !$following}<Check size='2.6rem' strokeWidth='3' />{/if}</div>
    </div>
  </div>
  {#if isHost}
    <div class='line' data-row use:row={{ menu }}>
      <div class='item' data-item role='switch' aria-checked={$lobby.mode === 'host'} use:click={() => client.setMode($lobby.mode === 'host' ? 'everyone' : 'host')}>
        <Crown size='3rem' /><div class='text'><div class='title'>Host only</div><div class='description'>Only you play, pause and seek; the others ask you</div></div>
        <div class='toggle' class:on={$lobby.mode === 'host'}>{#if $lobby.mode === 'host'}<Check size='2.6rem' strokeWidth='3' />{/if}</div>
      </div>
    </div>
  {:else}
    <div class='note'>{hostMode ? 'Only the host plays, pauses and seeks' : 'Everyone plays, pauses and seeks'}</div>
  {/if}
  <div class='line' data-row use:row={{ menu }}>
    {#if $voice.joined}
      <div class='item' data-item use:click={() => client.leaveVoice()}>
        <HeadphoneOff size='3rem' /><div class='text'><div class='title'>Leave the voice chat</div>
          <div class='description'>{$voice.hasMic ? 'You talk and listen' : 'You listen: the TV has no microphone'}</div></div>
      </div>
      {#if $voice.hasMic}
        <div class='button' data-item use:click={() => client.setVoiceMuted(!$voice.muted)}>
          {#if $voice.muted}<MicOff size='2.6rem' /><span>Unmute</span>{:else}<Mic size='2.6rem' /><span>Mute</span>{/if}
        </div>
      {/if}
    {:else}
      <div class='item' data-item use:click={() => !$voice.starting && client.joinVoice()}>
        <Headphones size='3rem' /><div class='text'><div class='title'>{$voice.starting ? 'Joining the voice chat…' : 'Listen to the voice chat'}</div>
          <div class='description'>Hear the members who talk. The TV has no microphone: they do not hear you.</div></div>
      </div>
    {/if}
  </div>
  {#if !loggedIn}
    <div class='line' data-row use:row={{ menu }}>
      <div class='item' data-item use:click={rename}>
        <Pencil size='3rem' /><div class='text'><div class='title'>Your name in the lobby</div></div>
        <div class='value'>{$settings.w2gDisplayName || 'Not set'}</div>
      </div>
    </div>
  {/if}

  <!-- Members -->
  <div class='group'>{members.length} member{members.length > 1 ? 's' : ''}</div>
  {#each members as member (member.userId)}
    {@const inVoice = !!member.voice?.joined}
    <div class='member' data-row use:row={{ menu }}>
      {#if avatarOf(member)}<img class='avatar' src={avatarOf(member)} alt='' />{:else}<div class='avatar'><Users size='3rem' /></div>{/if}
      <div class='text'>
        <div class='title'>
          {#if member.isHost}<Crown size='2.4rem' class='crown' />{/if}
          <span>{member.name}{member.isSelf ? ' (you)' : ''}</span>
          {#if inVoice}{#if member.voice.muted}<MicOff size='2.2rem' class='mark' />{:else}<Headphones size='2.2rem' class={member.voice.speaking ? 'mark live' : 'mark'} />{/if}{/if}
        </div>
        {#if watchingText(member)}<div class='description'>{watchingText(member)}</div>{/if}
        {#if member.badge}<span class='badge' data-kind={member.badge.kind}>{member.badge.text}</span>{/if}
      </div>
      <div class='buttons'>
        {#if member.canInvite}
          <div class='button' data-item use:click={() => client.invite(member.userId)}><MonitorPlay size='2.6rem' /><span>Invite to watch</span></div>
        {/if}
        {#if $voice.joined && inVoice && !member.isSelf}
          <div class='button' data-item use:click={() => client.setMemberVoice(member.userId, { muted: !member.voice.localMuted })}>
            {#if member.voice.localMuted}<VolumeX size='2.6rem' /><span>Unmute</span>{:else}<Volume2 size='2.6rem' /><span>Mute</span>{/if}
          </div>
        {/if}
        {#if isHost && !member.isSelf}
          <!-- A v1 client cannot act as host, nor a channel that copied another member's ids (v2.6). -->
          {#if member.protocol >= 2 && !member.shadow}
            <div class='button' data-item aria-label='Make {member.name} the host' use:click={() => makeHost(member)}><Crown size='2.6rem' /></div>
          {/if}
          <div class='button danger' data-item aria-label='Remove {member.name}' use:click={() => remove(member)}><UserX size='2.6rem' /></div>
        {/if}
      </div>
    </div>
  {/each}

  <!-- Up next -->
  {#if hasQueue}
    <div class='group'>Up next ({$queue.items.length})</div>
    {#if next}
      <div class='line' data-row use:row={{ menu }}>
        <div class='item' data-item use:click={addNext}><ListPlus size='3rem' /><div class='text'><div class='title'>Add {nextLabel || 'the next episode'}</div></div></div>
      </div>
    {/if}
    {#if isHost}
      <div class='line' data-row use:row={{ menu }}>
        <div class='item' data-item role='switch' aria-checked={$queue.policy === 'approval'} use:click={() => client.setQueuePolicy($queue.policy === 'approval' ? 'open' : 'approval')}>
          <Check size='3rem' /><div class='text'><div class='title'>Members need approval</div><div class='description'>Members suggest, you accept or decline</div></div>
          <div class='toggle' class:on={$queue.policy === 'approval'}>{#if $queue.policy === 'approval'}<Check size='2.6rem' strokeWidth='3' />{/if}</div>
        </div>
      </div>
    {/if}
    {#each $queue.items as item, index (item.id)}
      {@const voted = item.votes.includes(client.selfId)}
      <div class='member' data-row use:row={{ menu }}>
        {#if item.cover}<img class='cover' src={item.cover} alt='' />{:else}<div class='cover'></div>{/if}
        <div class='text'>
          <div class='title'><span>{queueItemLabel(item)}</span></div>
          <div class='description'>Added by {addedBy(item)}</div>
        </div>
        <div class='buttons'>
          <div class='button' class:on={voted} data-item aria-label={voted ? 'Remove your vote' : 'Vote for it'} use:click={() => client.voteQueueItem(item.id)}>
            <ThumbsUp size='2.6rem' />{#if item.votes.length}<span>{item.votes.length}</span>{/if}
          </div>
          {#if isHost}
            {#if index > 0}<div class='button' data-item aria-label='Move up' use:click={() => client.moveQueueItem(item.id, -1)}><ChevronUp size='2.6rem' /></div>{/if}
            {#if index < $queue.items.length - 1}<div class='button' data-item aria-label='Move down' use:click={() => client.moveQueueItem(item.id, 1)}><ChevronDown size='2.6rem' /></div>{/if}
            {#if $following}<div class='button primary' data-item use:click={() => client.playQueueItem(item.id)}><Play size='2.6rem' /><span>Play now</span></div>{/if}
          {/if}
          {#if isHost || mine(item)}
            <div class='button danger' data-item aria-label='Remove' use:click={() => client.removeQueueItem(item.id)}><X size='2.6rem' /></div>
          {/if}
        </div>
      </div>
    {:else}
      <div class='note'>Nothing queued. Add episodes from their details page.</div>
    {/each}
    {#each $queue.pending as item (item.id)}
      <div class='member pending' data-row use:row={{ menu }}>
        <div class='text'>
          <div class='title'><span>{queueItemLabel(item)}</span></div>
          <div class='description'>Suggested by {addedBy(item)}{isHost ? '' : ', waiting for the host'}</div>
        </div>
        <div class='buttons'>
          {#if isHost}
            <div class='button primary' data-item use:click={() => client.answerSuggestion(item.id, true)}><Check size='2.6rem' /><span>Accept</span></div>
            <div class='button' data-item use:click={() => client.answerSuggestion(item.id, false)}><X size='2.6rem' /><span>Decline</span></div>
          {:else if mine(item)}
            <div class='button' data-item use:click={() => client.removeQueueItem(item.id)}><X size='2.6rem' /><span>Cancel</span></div>
          {/if}
        </div>
      </div>
    {/each}
  {/if}

  <div class='line leave' data-row use:row={{ menu }}>
    <div class='item danger' data-item use:click={leave}><DoorOpen size='3rem' /><div class='text'><div class='title'>Leave the lobby</div></div></div>
  </div>
</div>

{#if overlay?.kind === 'keyboard'}
  {@const current = overlay}
  <Keyboard {...current.props} onClose={() => closeOverlay(current)} />
{:else if overlay?.kind === 'confirm'}
  {@const current = overlay}
  <Confirm {...current.props} onClose={() => closeOverlay(current)} />
{/if}

<style>
  .w2g-controls {
    padding: 1rem 1rem 12rem;
  }
  .group {
    margin: 3.2rem 0 1.4rem;
    font-size: 2.2rem;
    font-weight: 700;
    letter-spacing: .1rem;
    text-transform: uppercase;
    color: #80868d;
  }
  .note {
    margin: 0 0 1.2rem;
    padding: 1.2rem 2.8rem;
    font-size: 2.3rem;
    color: #9aa0a6;
  }
  .line {
    display: flex;
    align-items: stretch;
    margin-bottom: 1.2rem;
  }
  .item {
    flex: 1;
    min-width: 0;
    display: flex;
    align-items: center;
    min-height: 9.6rem;
    padding: 1.4rem 2.8rem;
    border-radius: 1.4rem;
    background: rgba(255, 255, 255, .06);
    color: #e8eaed;
    outline: none;
    cursor: pointer;
  }
  .item > :global(svg) {
    flex-shrink: 0;
    margin-right: 2.4rem;
  }
  .item.danger {
    color: #ff8a80;
  }
  .item:focus, .button:focus, .reaction:focus {
    background: #fff;
    color: #0b0c0e;
    box-shadow: 0 0 0 .45rem #02a9ff !important;
  }
  .item.danger:focus, .button.danger:focus {
    color: #b3261e;
    box-shadow: 0 0 0 .45rem #ff5252 !important;
  }
  .text {
    flex: 1;
    min-width: 0;
  }
  .title {
    display: flex;
    align-items: center;
    font-size: 2.9rem;
    font-weight: 600;
    overflow-wrap: anywhere;
  }
  .title :global(.crown) {
    flex-shrink: 0;
    margin-right: 1rem;
    color: #f5c542;
  }
  .title :global(.mark) {
    flex-shrink: 0;
    margin-left: 1rem;
    opacity: .7;
  }
  .title :global(.mark.live) {
    color: #4caf50;
    opacity: 1;
  }
  .description {
    margin-top: .4rem;
    font-size: 2.2rem;
    opacity: .7;
    overflow-wrap: anywhere;
  }
  .value {
    flex-shrink: 0;
    max-width: 30rem;
    margin-left: 3rem;
    padding: 1rem 2.2rem;
    border-radius: 1rem;
    background: rgba(2, 169, 255, .18);
    font-size: 2.5rem;
    font-weight: 600;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .toggle {
    flex-shrink: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    width: 4.4rem;
    height: 4.4rem;
    margin-left: 3rem;
    border-radius: 1rem;
    border: .3rem solid currentColor;
    opacity: .6;
  }
  .toggle.on {
    border-color: #02a9ff;
    background: #02a9ff;
    color: #fff;
    opacity: 1;
  }
  .question {
    position: relative;
    overflow: hidden;
    margin-bottom: 1.2rem;
    padding: 2rem 2.8rem;
    border-radius: 1.4rem;
    background: rgba(2, 169, 255, .14);
    color: #fff;
  }
  .question .text {
    margin-bottom: 1.4rem;
    font-size: 2.8rem;
    font-weight: 600;
    overflow-wrap: anywhere;
  }
  .timer {
    position: absolute;
    left: 0;
    bottom: 0;
    width: 100%;
    height: .5rem;
    background: #02a9ff;
    transform-origin: left;
    animation-name: shrink;
    animation-timing-function: linear;
    animation-fill-mode: forwards;
  }
  @keyframes shrink {
    from { transform: scaleX(1); }
    to { transform: scaleX(0); }
  }
  .buttons {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
  }
  .member .buttons {
    flex-shrink: 0;
    margin-left: 2rem;
  }
  .button {
    display: flex;
    align-items: center;
    justify-content: center;
    min-width: 7rem;
    height: 7rem;
    margin: .6rem 1.2rem .6rem 0;
    padding: 0 2rem;
    border-radius: 1.2rem;
    background: rgba(255, 255, 255, .1);
    color: #e8eaed;
    font-size: 2.5rem;
    font-weight: 600;
    white-space: nowrap;
    outline: none;
    cursor: pointer;
  }
  .line .button {
    height: auto;
    margin: 0 0 0 1.2rem;
  }
  .member .button:last-child {
    margin-right: 0;
  }
  .button span {
    margin-left: 1rem;
  }
  .button.primary {
    background: rgba(2, 169, 255, .3);
  }
  .button.danger {
    color: #ff8a80;
  }
  .button.on {
    background: rgba(76, 175, 80, .3);
  }
  .member {
    display: flex;
    align-items: center;
    min-height: 9.6rem;
    margin-bottom: 1.2rem;
    padding: 1.2rem 2rem;
    border-radius: 1.4rem;
    background: rgba(255, 255, 255, .04);
    color: #e8eaed;
  }
  .member.pending {
    opacity: .85;
  }
  .avatar, .cover {
    flex-shrink: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    margin-right: 2.4rem;
    object-fit: cover;
    background: rgba(255, 255, 255, .12);
  }
  .avatar {
    width: 6.4rem;
    height: 6.4rem;
    border-radius: 50%;
  }
  .cover {
    width: 5.6rem;
    height: 7.8rem;
    border-radius: .8rem;
  }
  .badge {
    display: inline-block;
    margin-top: .8rem;
    padding: .3rem 1.2rem;
    border-radius: 1rem;
    background: rgba(255, 255, 255, .1);
    font-size: 2rem;
  }
  /* The colors of the PC badges (routes/w2g/components/User.svelte). */
  .badge[data-kind='sync'] {
    background: rgba(76, 175, 80, .25);
    color: #81c784;
  }
  .badge[data-kind='ahead'], .badge[data-kind='behind'], .badge[data-kind='speed'], .badge[data-kind='other'] {
    background: rgba(255, 193, 7, .22);
    color: #ffd54f;
  }
  .badge[data-kind='nosignal'], .badge[data-kind='old'] {
    background: rgba(255, 82, 82, .3);
  }
  .badge[data-kind='own'] {
    background: rgba(66, 153, 225, .22);
    color: #90c8f8;
  }
  .reactions {
    display: flex;
    justify-content: space-between;
    margin-bottom: 1.2rem;
  }
  .reaction {
    display: flex;
    align-items: center;
    justify-content: center;
    width: 7.2rem;
    height: 7.2rem;
    border-radius: 1.2rem;
    background: rgba(255, 255, 255, .06);
    font-size: 3.6rem;
    outline: none;
    cursor: pointer;
  }
  .leave {
    margin-top: 3.2rem;
  }
  /* Narrower in the panel of the player. */
  .player .title {
    font-size: 2.6rem;
  }
  .player .item {
    min-height: 8.4rem;
    padding: 1.2rem 2.4rem;
  }
  .player .member {
    flex-wrap: wrap;
  }
  .player .member .buttons {
    width: 100%;
    margin: 1rem 0 0 8.8rem;
  }
  .player .reaction {
    width: 6.4rem;
    height: 6.4rem;
    font-size: 3.2rem;
  }
</style>
