<script>
  // The lobby on the website: the episode an app member plays, with controls that act for the whole lobby; the
  // members, voice chat, reactions and the chat beside it. The video is the link of the episode, which the browser
  // plays itself when it can (PROTOCOL.md v2.8), else the video a member of the desktop app sends (v2.7 relay).
  import { onDestroy, createEventDispatcher, tick } from 'svelte'
  import { Play, Pause, Maximize, Minimize, Volume2, VolumeX, Mic, MicOff, Headphones, PhoneOff, Link, LogOut, Crown, Send, Globe, Monitor, Captions } from 'lucide-svelte'
  import { formatClock, remoteName, REACTIONS, LocalActionTracker, LINK_START_TIMEOUT_MS } from '@/routes/w2g/components/sync.js'
  import { toWebVtt } from '@/routes/w2g/components/links.js'
  import { loadHls } from './hls.js'

  /** @type {import('@/routes/w2g/components/w2g.js').W2GClient} */
  export let client

  const dispatch = createEventDispatcher()
  const relay = client.relay
  const link = client.link
  const messages = client.messages
  const voice = client.voice
  const requests = client.requests
  const countdown = client.countdown
  const lobby = client.lobby

  // ---- the video
  let stage
  let videoEl
  let shownStream = null
  let needsTap = false
  let volume = 1
  let muted = false
  // Full screen: the stage in the browser's full screen; on iPhones, which only put a video in full screen, the video
  // in the iOS player (its own controls, the subtitles of the video); else the stage over the whole window.
  let elementFullscreen = false
  let videoFullscreen = false
  let windowFullscreen = false
  $: fullscreen = elementFullscreen || videoFullscreen || windowFullscreen

  $: linkMode = $link.state === 'ready'
  $: showVideo(linkMode ? $link : null, $relay.stream, videoEl)
  /** The link to play, else the relay's stream. */
  function showVideo (view, stream, element) {
    if (!element) return
    if (view) {
      if (playing !== view) loadLink(view, element)
      return
    }
    if (playing) unloadLink(element)
    if (stream === shownStream) return
    shownStream = stream
    element.autoplay = true
    element.srcObject = stream
    if (stream) play()
  }
  function play () {
    needsTap = false
    videoEl?.play()?.catch(() => { needsTap = true })
  }
  $: if (videoEl) {
    videoEl.volume = volume
    videoEl.muted = muted
  }
  $: if (videoEl) {
    videoEl.textTracks.onaddtrack = () => refreshTracks()
    videoEl.textTracks.onchange = () => refreshTracks()
  }

  // ---- v2.8: the link of the episode, played here
  /** @type {import('@/routes/w2g/components/w2g.js').LinkView | null} the link in the video */
  let playing = null
  let loaded = false
  let triedHls = false
  let hls = null
  let startTimer = null
  let videoPaused = true
  let videoDuration = 0
  let buffering = false
  /** @type {string[]} object URLs of the subtitle files */
  let subtitleUrls = []
  /** @type {TextTrack[]} */
  let textTracks = []
  let shownTrack = -1
  /** @type {TextTrack | null} */
  let chosenTrack = null
  /**
   * Names of the subtitle files' tracks. Their `label` stays empty: hls.js counts every labelled subtitle track of the
   * video as one of the playlist's, and would pick the wrong one.
   * @type {WeakMap<TextTrack, string>}
   */
  const trackNames = new WeakMap()
  const trackName = track => (track && (trackNames.get(track) || track.label)) || 'on'

  // Local play / pause / seek are reported once the burst of media events settled; the ones caused by a lobby state
  // are recognised and never sent back (as in the app's player).
  const tracker = new LocalActionTracker()
  let settleTimer = null

  async function loadLink (view, element) {
    unloadLink(element)
    playing = view
    loaded = false
    triedHls = false
    shownStream = null
    element.srcObject = null
    // The lobby's position first, then it plays (or not) like the others.
    element.autoplay = false
    tracker.reset(null)
    report()
    startTimer = setTimeout(() => { if (playing === view && !loaded) fail(view) }, LINK_START_TIMEOUT_MS)
    // HLS: hls.js wherever the browser has Media Source Extensions (as the app: steadier seeks than the video
    // element's own HLS), the video element on iPhones.
    if (view.type === 'hls' && (window.MediaSource || window.ManagedMediaSource)) await startHls(view, element)
    else element.src = view.url
  }

  async function startHls (view, element) {
    triedHls = true
    const Hls = await loadHls()
    if (playing !== view) return
    if (!Hls?.isSupported?.()) {
      // hls.js could not be loaded (blocked CDN): the video element, if it plays HLS.
      if (element.canPlayType('application/vnd.apple.mpegurl') && !element.getAttribute('src')) element.src = view.url
      else fail(view)
      return
    }
    hls?.destroy()
    element.removeAttribute('src')
    const instance = new Hls({ enableWorker: true, testBandwidth: false, fragLoadingMaxRetry: 2, manifestLoadingMaxRetry: 1, levelLoadingMaxRetry: 2 })
    hls = instance
    instance.on(Hls.Events.ERROR, (event, data) => {
      if (!data?.fatal || hls !== instance) return
      // A stall mid-episode is tried once more; anything else ends the link.
      if (loaded && data.type === Hls.ErrorTypes.MEDIA_ERROR) instance.recoverMediaError()
      else fail(view)
    })
    instance.on(Hls.Events.SUBTITLE_TRACKS_UPDATED, () => setTimeout(refreshTracks, 0))
    instance.loadSource(view.url)
    instance.attachMedia(element)
  }

  /** The video element can't open the link: hls.js when it may be a playlist, else the link failed. */
  function onVideoError () {
    if (!playing || hls) return
    const view = playing
    if (!loaded && !triedHls && view.type !== 'file' && videoEl?.error?.code === MediaError.MEDIA_ERR_SRC_NOT_SUPPORTED) startHls(view, videoEl)
    else fail(view)
  }

  function fail (view) {
    if (playing !== view) return
    unloadLink(videoEl)
    const name = view.senderName || 'the app'
    toast(`${name}'s link doesn't play in a browser${view.needs.length ? ` (its server wants a ${view.needs[0]} header)` : ''}. Watching through their video instead, if they share it.`, { ms: 8000 })
    client.linkFailed()
  }

  function unloadLink (element) {
    clearTimeout(startTimer)
    clearTimeout(settleTimer)
    settleTimer = null
    hls?.destroy()
    hls = null
    playing = null
    loaded = false
    buffering = false
    if (element) {
      for (const track of element.querySelectorAll('track')) track.remove()
      element.removeAttribute('src')
      element.load()
    }
    for (const url of subtitleUrls) URL.revokeObjectURL(url)
    subtitleUrls = []
    refreshTracks()
  }

  /** The subtitle files of the link, as WebVTT (the browser shows no SRT or ASS), the first one shown. */
  async function loadSubtitles (view, element) {
    let first = true
    let failed = 0
    for (const [index, subtitle] of view.subtitles.entries()) {
      try {
        const response = await fetch(subtitle.url, { credentials: 'omit' })
        if (!response.ok) throw new Error(String(response.status))
        const text = await response.text()
        const vtt = text.length < 8_000_000 ? toWebVtt(text) : null
        if (!vtt) throw new Error('not a subtitle file')
        if (playing !== view) return
        const url = URL.createObjectURL(new Blob([vtt], { type: 'text/vtt' }))
        subtitleUrls = [...subtitleUrls, url]
        const track = document.createElement('track')
        track.kind = 'subtitles'
        trackNames.set(track.track, subtitle.label || (view.subtitles.length > 1 ? `Subtitles ${index + 1}` : 'Subtitles'))
        track.src = url
        element.appendChild(track)
        // The file of the link first (the app shows it too), over the playlist's own subtitles.
        if (first) {
          first = false
          chosenTrack = track.track
          track.track.mode = 'showing'
        }
      } catch {
        failed++
      }
    }
    if (failed && playing === view) toast('The subtitles of this episode could not be loaded in the browser.')
    refreshTracks()
  }

  /**
   * Subtitle tracks of the video: the files above, and the ones of an HLS playlist (hls.js adds them, and shows its
   * default one). One shows at a time: the one shown before (the file of the link, or the user's pick).
   */
  function refreshTracks () {
    textTracks = videoEl ? [...videoEl.textTracks].filter(track => track.kind === 'subtitles' || track.kind === 'captions') : []
    const showing = textTracks.filter(track => track.mode === 'showing')
    if (showing.length > 1) {
      const keep = showing.includes(chosenTrack) ? chosenTrack : showing[0]
      for (const track of showing) if (track !== keep) track.mode = 'disabled'
    }
    shownTrack = textTracks.findIndex(track => track.mode === 'showing')
    chosenTrack = textTracks[shownTrack] ?? null
  }
  function nextTrack () {
    if (!textTracks.length) return
    const next = shownTrack + 1 >= textTracks.length ? -1 : shownTrack + 1
    chosenTrack = textTracks[next] ?? null
    textTracks.forEach((track, index) => { track.mode = index === next ? 'showing' : 'disabled' })
    shownTrack = next
  }

  function onLoadedMetadata () {
    videoDuration = Number.isFinite(videoEl?.duration) ? videoEl.duration : 0
    if (!playing || loaded) return
    loaded = true
    clearTimeout(startTimer)
    // Now: hls.js empties every subtitle track of the video when it loads its playlist.
    loadSubtitles(playing, videoEl)
    tracker.reset({ time: videoEl.currentTime, paused: videoEl.paused })
    report()
    // To the position of the member who gave the link (or the host), then the lobby's play / pause.
    client.linkLoaded()
  }

  /** @param {'play' | 'pause' | 'seeking' | 'seeked'} event */
  function mediaEvent (event) {
    videoPaused = !!videoEl?.paused
    if (!playing || !videoEl) return
    tracker.note(event, videoEl.currentTime)
    if (event === 'seeked') report(true)
    clearTimeout(settleTimer)
    settleTimer = setTimeout(settle, 300)
  }
  function settle () {
    settleTimer = null
    if (!playing || !videoEl) return
    if (videoEl.seeking || seeking) {
      settleTimer = setTimeout(settle, 300)
      return
    }
    const change = tracker.settle({ time: videoEl.currentTime, paused: videoEl.paused }, Date.now())
    report()
    if (!change || !loaded) return
    client.playerStateChanged({ ...change, rate: videoEl.playbackRate || 1 })
  }
  function onTimeupdate () {
    if (!playing || !videoEl) return
    tracker.observe({ time: videoEl.currentTime, paused: videoEl.paused, seeking: videoEl.seeking })
    client.updateLocalTime(videoEl.currentTime)
  }
  function onWaiting () {
    buffering = true
    report()
  }
  function onPlaying () {
    buffering = false
    videoPaused = !!videoEl?.paused
    report()
  }

  /** A lobby state for our player: someone's action, the host's position, auto-sync, a countdown. */
  const applyLobby = ({ time, paused, rate }) => {
    if (!playing || !loaded || !videoEl || !Number.isFinite(time)) return
    tracker.expect({ time, paused }, Date.now())
    if (Math.abs((videoEl.currentTime || 0) - time) > 0.25) videoEl.currentTime = time
    if (Number.isFinite(rate) && rate > 0 && rate !== videoEl.playbackRate) videoEl.playbackRate = rate
    if (paused) videoEl.pause()
    else if (videoEl.paused) play()
  }
  /** The host accepted our request: done as our own action (link), or sent for the lobby (relay). */
  const onPerform = ({ kind, time }) => {
    if (!playing) {
      client.relayControl(kind, time)
      return
    }
    if (kind === 'pause') videoEl?.pause()
    else if (kind === 'play') play()
    else if (kind === 'seek' && Number.isFinite(time) && videoEl) videoEl.currentTime = time
  }
  client.on('player', applyLobby)
  client.on('perform', onPerform)

  /** Our status, while a link plays: the others see us on its episode, in sync or not. */
  function report (force = false) {
    if (!playing) return
    const status = client.signals.value[playing.sender]?.status
    const state = !loaded ? 'loading' : videoEl?.paused ? 'paused' : buffering ? 'buffering' : 'playing'
    client.setLocalStatus({
      state,
      time: videoEl?.currentTime || 0,
      mediaKey: playing.mediaKey,
      rate: videoEl?.playbackRate || 1,
      source: `Link · ${status?.source || playing.senderName || ''}`,
      nowPlaying: status?.nowPlaying ? { mediaId: status.nowPlaying.mediaId, title: status.nowPlaying.title, label: status.nowPlaying.episode } : null
    }, { force })
  }

  $: info = $relay.info
  $: relayShown = $relay.state === 'connected' && !!$relay.stream
  $: connected = linkMode || relayShown
  $: canControl = linkMode ? loaded : relayShown && !!info && info.state !== 'idle'
  $: isPaused = linkMode ? videoPaused : !info || info.paused
  $: duration = linkMode ? videoDuration : info?.duration || 0
  $: loading = linkMode ? !loaded : info?.state === 'loading'

  // Position, read four times a second: the video's, or the sender's from its last info.
  let position = 0
  let seeking = false
  let seekValue = 0
  let now = Date.now()
  const ticker = setInterval(() => {
    now = Date.now()
    if (!seeking) position = playing ? videoEl?.currentTime || 0 : client.relayPosition(now)
  }, 250)
  onDestroy(() => clearInterval(ticker))

  function togglePlay () {
    if (!canControl) return
    if (!playing) client.relayControl(info.paused ? 'play' : 'pause')
    else if (videoEl.paused) play()
    else videoEl.pause()
  }
  function seekTo (target) {
    if (!canControl) return
    if (playing) videoEl.currentTime = Math.max(0, Math.min(target, videoDuration || target))
    else client.relayControl('seek', Math.max(0, target))
  }
  function seekInput (event) {
    seeking = true
    seekValue = Number(event.currentTarget.value)
  }
  function seekDone (event) {
    const target = Number(event.currentTarget.value)
    seeking = false
    position = target
    seekTo(target)
  }

  const fullscreenElement = () => document.fullscreenElement ?? document.webkitFullscreenElement ?? null
  async function toggleFullscreen () {
    if (windowFullscreen) {
      windowFullscreen = false
      return
    }
    if (fullscreenElement()) {
      try { await (document.exitFullscreen ?? document.webkitExitFullscreen)?.call(document) } catch {}
      return
    }
    // Not on iPhones (fullscreenEnabled is false there). webkitRequestFullscreen: Safari on iPads before 16.4.
    if (document.fullscreenEnabled ?? document.webkitFullscreenEnabled) {
      if (stage.requestFullscreen) {
        try {
          await stage.requestFullscreen()
          return
        } catch {}
      } else if (stage.webkitRequestFullscreen) {
        stage.webkitRequestFullscreen()
        return
      }
    }
    // iPhone: the video's own full screen, once it has a picture (called at once: iOS wants it from the tap).
    if (videoEl?.webkitEnterFullscreen && videoEl.readyState >= HTMLMediaElement.HAVE_METADATA) {
      try {
        videoEl.webkitEnterFullscreen()
        return
      } catch {}
    }
    windowFullscreen = true
  }
  function onFullscreen () {
    elementFullscreen = !!fullscreenElement()
  }
  /** Back from the iOS player: the relay's video keeps playing (its pause there only stopped the picture here). */
  function onVideoFullscreenEnd () {
    videoFullscreen = false
    if (!playing && shownStream && videoEl?.paused) play()
  }

  // Controls over the video hide after 3 s without a move while it plays.
  let idle = false
  let idleTimer
  function wake () {
    idle = false
    clearTimeout(idleTimer)
    idleTimer = setTimeout(() => { idle = true }, 3000)
  }
  onDestroy(() => clearTimeout(idleTimer))

  function onKey (event) {
    const target = /** @type {HTMLElement} */ (event.target)
    if (target?.closest?.('input, textarea')) return
    if (event.code === 'Space' || event.key === 'k') {
      event.preventDefault()
      togglePlay()
    } else if (event.key === 'f') {
      toggleFullscreen()
    } else if (event.key === 'Escape' && windowFullscreen) {
      windowFullscreen = false
    } else if (event.key === 'm') {
      muted = !muted
    } else if (event.key === 'c') {
      nextTrack()
    } else if ((event.key === 'ArrowRight' || event.key === 'ArrowLeft') && canControl) {
      event.preventDefault()
      seekTo(position + (event.key === 'ArrowRight' ? 10 : -10))
    }
  }

  function videoText (view, linkView) {
    if (linkView.state === 'asking' && !view.sender) return `Getting the episode from ${linkView.senderName || 'the app'}…`
    const name = view.senderName || 'the app'
    if (view.state === 'asking' || view.state === 'connecting' || (view.state === 'connected' && !view.stream)) return `Connecting to ${name}'s video…`
    switch (view.reason) {
      case 'full': return 'The member who shares the video already sends it to 4 people. Waiting for a free spot…'
      case 'off': return 'The members on the app have "Share My Episode With the Website" turned off (Settings › Social).'
      case 'failed': return 'The video could not get through between you and the app (a strict network or firewall). Trying again…'
      case 'idle':
      case 'left': return 'Waiting for someone on the Tsumi app to play an episode that the website can open. Torrents and downloaded episodes only come through the video of the desktop app.'
      default: return 'Nobody in this lobby is on the Tsumi app right now. Once someone is and starts an episode, it shows here.'
    }
  }

  // ---- what the others did, reactions, toasts
  /** @type {{ id: number, text: string, action?: (() => void) | null, label?: string }[]} */
  let toasts = []
  let notices = []
  let floating = []
  let nextId = 1
  function toast (text, { action = null, label = '', ms = 5000 } = {}) {
    const id = nextId++
    toasts = [...toasts, { id, text, action, label }]
    setTimeout(() => { toasts = toasts.filter(item => item.id !== id) }, ms)
  }
  function notice (text) {
    const id = nextId++
    notices = [...notices.slice(-2), { id, text }]
    setTimeout(() => { notices = notices.filter(item => item.id !== id) }, 3000)
  }
  const onNotice = ({ text }) => text && notice(text)
  const onInfo = ({ text }) => text && toast(text)
  const onBlocked = ({ action, time }) => {
    const kind = action === 'seek' ? 'seek' : action === 'pause' ? 'pause' : 'play'
    toast('Only the host controls playback', { label: kind === 'pause' ? 'Ask to pause' : kind === 'play' ? 'Ask to resume' : 'Ask to jump', action: () => client.request(kind, time), ms: 8000 })
  }
  const onReaction = ({ emoji, name, isSelf }) => {
    const id = nextId++
    floating = [...floating.slice(-12), { id, emoji, name: isSelf ? 'You' : name, left: 10 + Math.random() * 70 }]
    setTimeout(() => { floating = floating.filter(item => item.id !== id) }, 2600)
  }
  client.on('notice', onNotice)
  client.on('info', onInfo)
  client.on('blocked', onBlocked)
  client.on('reaction', onReaction)

  $: countdownLeft = $countdown ? Math.ceil(($countdown.endsAt - now) / 1000) : 0

  // ---- members, refreshed every second (their badges depend on the time)
  let members = client.describeMembers()
  function refreshMembers () {
    members = client.describeMembers()
  }
  const memberTicker = setInterval(refreshMembers, 1000)
  onDestroy(() => clearInterval(memberTicker))
  // At once when the host or the video changes.
  $: refreshMembers($lobby, $relay, $link)
  $: watching = members.find(member => !member.isSelf && member.userId === (linkMode ? $link.sender : $relay.sender)) ?? null
  $: nowPlaying = watching?.nowPlaying ?? null

  // ---- chat
  let draft = ''
  let chatList
  function send () {
    const text = draft.trim()
    if (!text) return
    client.message(text)
    draft = ''
  }
  $: scrollChat($messages)
  async function scrollChat () {
    if (!chatList) return
    const atBottom = chatList.scrollHeight - chatList.scrollTop - chatList.clientHeight < 80
    await tick()
    if (atBottom) chatList.scrollTop = chatList.scrollHeight
  }
  function senderName (entry) {
    if (entry.type === 'outgoing') return 'You'
    return remoteName(entry.user)
  }

  // ---- voice
  async function toggleVoice () {
    if ($voice.joined) client.leaveVoice()
    else if (!await client.joinVoice()) toast($voice.error || 'Could not join voice')
  }

  // ---- lobby
  function grouped (code) {
    return String(code).match(/.{1,4}/g)?.join(' ') ?? ''
  }
  $: inviteLink = `${location.origin}${location.pathname}#${client.code}`
  async function copyLink () {
    try {
      await navigator.clipboard.writeText(inviteLink)
      toast('Link copied. On the Tsumi app, friends use Join Lobby with the code.')
    } catch {
      toast(inviteLink, { ms: 10000 })
    }
  }
  function requestText (request) {
    if (request.kind === 'pause') return `${request.name} wants to pause`
    if (request.kind === 'play') return `${request.name} wants to resume`
    return `${request.name} wants to jump to ${formatClock(request.time ?? 0)}`
  }

  onDestroy(() => {
    client.off('player', applyLobby)
    client.off('perform', onPerform)
    unloadLink(null)
    client.off('notice', onNotice)
    client.off('info', onInfo)
    client.off('blocked', onBlocked)
    client.off('reaction', onReaction)
  })
</script>

<svelte:window on:keydown={onKey} />
<svelte:document on:fullscreenchange={onFullscreen} on:webkitfullscreenchange={onFullscreen} />

<div class='lobby'>
  <section class='stage' class:idle={idle && connected && !isPaused} class:window={windowFullscreen} bind:this={stage} on:mousemove={wake} on:click={wake} role='presentation'>
    <!-- svelte-ignore a11y-media-has-caption -->
    <video bind:this={videoEl} playsinline autoplay on:dblclick={toggleFullscreen}
      on:webkitbeginfullscreen={() => { videoFullscreen = true }} on:webkitendfullscreen={onVideoFullscreenEnd}
      on:loadedmetadata={onLoadedMetadata} on:durationchange={() => { videoDuration = Number.isFinite(videoEl?.duration) ? videoEl.duration : 0 }}
      on:play={() => mediaEvent('play')} on:pause={() => mediaEvent('pause')} on:seeking={() => mediaEvent('seeking')} on:seeked={() => mediaEvent('seeked')}
      on:timeupdate={onTimeupdate} on:waiting={onWaiting} on:playing={onPlaying} on:error={onVideoError}></video>

    {#if !connected}
      <div class='waiting'>
        <Monitor size='40' strokeWidth='1.6' />
        <p>{videoText($relay, $link)}</p>
      </div>
    {:else if loading}
      <div class='loading'>Loading the episode…</div>
    {/if}

    {#if needsTap && connected}
      <button class='tap btn primary' on:click={play}><Volume2 size='18' />Start the video with sound</button>
    {/if}

    {#if countdownLeft > 0}
      <div class='countdown'>{countdownLeft}</div>
    {/if}

    <div class='notices'>
      {#each notices as item (item.id)}<div class='notice'>{item.text}</div>{/each}
    </div>
    <div class='floating'>
      {#each floating as item (item.id)}
        <div class='float' style={`left: ${item.left}%`}><span class='emoji'>{item.emoji}</span><span class='who'>{item.name}</span></div>
      {/each}
    </div>

    <div class='bar'>
      <button class='icon' on:click={togglePlay} disabled={!canControl} title={isPaused ? 'Play for everyone (Space)' : 'Pause for everyone (Space)'}>
        {#if isPaused}<Play size='22' />{:else}<Pause size='22' />{/if}
      </button>
      <span class='time'>{formatClock(seeking ? seekValue : position)}</span>
      <input class='seek' type='range' min='0' max={duration} step='1' value={seeking ? seekValue : position}
        disabled={!canControl || !duration} on:input={seekInput} on:change={seekDone} aria-label='Position' />
      <span class='time'>{formatClock(duration)}</span>
      {#if linkMode && textTracks.length}
        <button class='icon' class:off={shownTrack < 0} on:click={nextTrack} title={shownTrack < 0 ? 'Subtitles: off (C)' : `Subtitles: ${trackName(textTracks[shownTrack])} (C)`}>
          <Captions size='20' />
        </button>
      {/if}
      <button class='icon' on:click={() => { muted = !muted }} title='Sound, only for you (M)'>
        {#if muted || volume === 0}<VolumeX size='20' />{:else}<Volume2 size='20' />{/if}
      </button>
      <input class='volume' type='range' min='0' max='1' step='0.05' bind:value={volume} on:input={() => { muted = false }} aria-label='Volume' />
      <button class='icon' on:click={toggleFullscreen} title='Full screen (F)'>
        {#if fullscreen}<Minimize size='20' />{:else}<Maximize size='20' />{/if}
      </button>
    </div>
  </section>

  <aside>
    <header>
      <div>
        <div class='label'>Lobby code</div>
        <div class='code'>{grouped(client.code)}</div>
      </div>
      <span class='actions'>
        <button class='btn' on:click={copyLink} title='Copy the link of this lobby'><Link size='16' />Invite</button>
        <button class='btn' on:click={() => dispatch('leave')} title='Leave the lobby'><LogOut size='16' /></button>
      </span>
    </header>

    {#if nowPlaying}
      <div class='playing'>
        <div class='title'>{nowPlaying.title || 'Episode'}{nowPlaying.episode ? ` · ${nowPlaying.episode}` : ''}</div>
        <div class='from'>{linkMode ? `Played from ${watching?.name}'s link` : `Video from ${watching?.name}`}</div>
      </div>
    {/if}

    {#if $requests.length}
      <div class='requests'>
        {#each $requests as request (request.id)}
          <div class='request'>
            <span>{requestText(request)}</span>
            <button class='btn small' on:click={() => client.answerRequest(request.id, true)}>Accept</button>
            <button class='btn small' on:click={() => client.answerRequest(request.id, false)}>Decline</button>
          </div>
        {/each}
      </div>
    {/if}

    <div class='members'>
      {#each members as member (member.userId)}
        <div class='member' class:speaking={member.voice?.joined && member.voice?.speaking}>
          <div class='avatar'>{(member.name || '?').slice(0, 1).toUpperCase()}</div>
          <div class='who'>
            <div class='name'>
              {member.isSelf ? `${member.name} (you)` : member.name}
              {#if member.isHost}<span title='Host'><Crown size='14' /></span>{/if}
              {#if member.isSelf || member.client === 'tsumi-web'}<span class='tag' title='On the website'><Globe size='12' /></span>{/if}
              {#if member.voice?.joined}<span class='tag' title={member.voice.muted ? 'In voice, muted' : 'In voice'}>{#if member.voice.muted}<MicOff size='12' />{:else}<Mic size='12' />{/if}</span>{/if}
            </div>
            <div class='badge'>{member.userId === $relay.sender && relayShown ? 'Sends you the video' : linkMode && member.userId === $link.sender ? 'Gave you the link' : member.badge?.text ?? ''}</div>
          </div>
        </div>
      {/each}
    </div>

    <div class='tools'>
      <button class='btn' class:on={$voice.joined} on:click={toggleVoice} disabled={$voice.starting}>
        {#if $voice.joined}<PhoneOff size='16' />Leave voice{:else}<Headphones size='16' />Join voice{/if}
      </button>
      {#if $voice.joined && $voice.hasMic}
        <button class='btn' on:click={() => client.setVoiceMuted(!$voice.muted)}>
          {#if $voice.muted}<MicOff size='16' />Unmute{:else}<Mic size='16' />Mute{/if}
        </button>
      {/if}
      <div class='reactions'>
        {#each REACTIONS as emoji (emoji)}<button on:click={() => client.react(emoji)} title='React'>{emoji}</button>{/each}
      </div>
    </div>

    <div class='chat' bind:this={chatList}>
      {#each $messages as entry, index (index)}
        {#if entry.type === 'system'}
          <div class='line system'>{entry.message}</div>
        {:else}
          <div class='line' class:mine={entry.type === 'outgoing'}><b>{senderName(entry)}</b> {entry.message}</div>
        {/if}
      {/each}
    </div>
    <form class='compose' on:submit|preventDefault={send}>
      <input class='field' bind:value={draft} maxlength='2048' placeholder='Message' autocomplete='off' />
      <button class='btn primary' type='submit' disabled={!draft.trim()} title='Send'><Send size='16' /></button>
    </form>
  </aside>

  <div class='toasts'>
    {#each toasts as item (item.id)}
      <div class='toast'>
        <span>{item.text}</span>
        {#if item.action}<button class='btn small primary' on:click={() => { item.action?.(); toasts = toasts.filter(other => other.id !== item.id) }}>{item.label}</button>{/if}
      </div>
    {/each}
  </div>
</div>

<style>
  .lobby {
    height: 100%;
    display: grid;
    grid-template-columns: minmax(0, 1fr) 22rem;
  }
  .stage {
    position: relative;
    background: #000;
    overflow: hidden;
  }
  .stage.idle {
    cursor: none;
  }
  /* Full screen without the browser's: the stage over the whole window (the toasts stay above it). */
  .stage.window {
    position: fixed;
    inset: 0;
    z-index: 5;
    aspect-ratio: auto;
  }
  video {
    position: absolute;
    inset: 0;
    width: 100%;
    height: 100%;
    object-fit: contain;
    background: #000;
  }
  .waiting {
    position: absolute;
    inset: 0;
    display: flex;
    flex-direction: column;
    align-items: center;
    justify-content: center;
    gap: .8rem;
    padding: 2rem;
    text-align: center;
    color: var(--muted);
  }
  .waiting p {
    max-width: 28rem;
    margin: 0;
    font-size: 1.05rem;
  }
  .loading {
    position: absolute;
    top: 1rem;
    left: 50%;
    transform: translateX(-50%);
    padding: .4rem .9rem;
    border-radius: 1rem;
    background: rgba(0, 0, 0, .6);
  }
  .tap {
    position: absolute;
    top: 50%;
    left: 50%;
    transform: translate(-50%, -50%);
  }
  .countdown {
    position: absolute;
    inset: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    font-size: 8rem;
    font-weight: 800;
    text-shadow: 0 .3rem 2rem rgba(0, 0, 0, .8);
    pointer-events: none;
  }
  .notices {
    position: absolute;
    top: 1rem;
    left: 1rem;
    display: flex;
    flex-direction: column;
    gap: .4rem;
    pointer-events: none;
  }
  .notice {
    padding: .45rem .8rem;
    border-radius: .5rem;
    background: rgba(0, 0, 0, .65);
  }
  .floating {
    position: absolute;
    inset: 0;
    pointer-events: none;
    overflow: hidden;
  }
  .float {
    position: absolute;
    bottom: 4rem;
    display: flex;
    flex-direction: column;
    align-items: center;
    animation: rise 2.6s ease-out forwards;
  }
  .float .emoji {
    font-size: 2.4rem;
  }
  .float .who {
    font-size: .75rem;
    color: #fff;
    text-shadow: 0 1px 3px #000;
  }
  @keyframes rise {
    from { transform: translateY(0); opacity: 1; }
    to { transform: translateY(-14rem); opacity: 0; }
  }
  .bar {
    position: absolute;
    left: 0;
    right: 0;
    bottom: 0;
    display: flex;
    align-items: center;
    gap: .6rem;
    padding: 1.6rem 1rem .8rem;
    background: linear-gradient(transparent, rgba(0, 0, 0, .75));
    transition: opacity .25s;
  }
  .stage.idle .bar {
    opacity: 0;
  }
  .icon {
    display: inline-flex;
    padding: .35rem;
    border: 0;
    border-radius: .4rem;
    background: none;
  }
  .icon:hover:not(:disabled) {
    background: rgba(255, 255, 255, .12);
  }
  .icon.off {
    opacity: .5;
  }
  video::cue {
    background: rgba(0, 0, 0, .6);
    font-size: 1.15em;
  }
  .time {
    font-variant-numeric: tabular-nums;
    font-size: .85rem;
    min-width: 3.2rem;
    text-align: center;
  }
  /* Shrinks below the range input's own width, so the buttons after it stay on a phone's screen. */
  .seek {
    flex: 1;
    min-width: 0;
    accent-color: var(--accent);
  }
  .volume {
    width: 5.5rem;
    accent-color: var(--accent);
  }
  aside {
    display: flex;
    flex-direction: column;
    min-height: 0;
    background: var(--panel);
    border-left: 1px solid var(--line);
  }
  header {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: .5rem;
    padding: 1rem;
    border-bottom: 1px solid var(--line);
  }
  /* The whole code stays readable: the buttons go under it when the column is narrow. */
  header > div {
    flex: 1 0 auto;
  }
  header .actions {
    display: flex;
    gap: .5rem;
  }
  .label {
    font-size: .72rem;
    font-weight: 700;
    letter-spacing: .06rem;
    text-transform: uppercase;
    color: var(--muted);
  }
  .code {
    font-family: ui-monospace, Consolas, monospace;
    font-size: 1.05rem;
    white-space: nowrap;
  }
  .playing {
    padding: .8rem 1rem;
    border-bottom: 1px solid var(--line);
  }
  .playing .title {
    font-weight: 700;
  }
  .playing .from {
    font-size: .85rem;
    color: var(--muted);
  }
  .requests {
    padding: .6rem 1rem;
    border-bottom: 1px solid var(--line);
  }
  .request {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: .4rem;
    margin: .3rem 0;
  }
  .request span {
    flex: 1 1 100%;
  }
  .btn.small {
    height: 2rem;
    padding: 0 .7rem;
    font-size: .85rem;
  }
  .members {
    max-height: 14rem;
    overflow-y: auto;
    padding: .5rem .6rem;
    border-bottom: 1px solid var(--line);
  }
  .member {
    display: flex;
    align-items: center;
    gap: .6rem;
    padding: .35rem .4rem;
    border-radius: .5rem;
  }
  .avatar {
    flex-shrink: 0;
    width: 2rem;
    height: 2rem;
    display: flex;
    align-items: center;
    justify-content: center;
    border-radius: 50%;
    background: var(--panel-2);
    font-weight: 700;
  }
  .member.speaking .avatar {
    box-shadow: 0 0 0 2px #3ddc84;
  }
  .who {
    min-width: 0;
  }
  .name {
    display: flex;
    align-items: center;
    gap: .3rem;
    font-weight: 600;
  }
  .tag {
    display: inline-flex;
    color: var(--muted);
  }
  .badge {
    font-size: .8rem;
    color: var(--muted);
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .tools {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: .4rem;
    padding: .7rem 1rem;
    border-bottom: 1px solid var(--line);
  }
  .tools .btn.on {
    background: rgba(61, 220, 132, .18);
  }
  .reactions {
    display: flex;
    flex-wrap: wrap;
  }
  .reactions button {
    padding: .2rem .25rem;
    border: 0;
    background: none;
    font-size: 1.2rem;
    border-radius: .4rem;
  }
  .reactions button:hover {
    background: var(--panel-2);
  }
  .chat {
    flex: 1;
    min-height: 6rem;
    overflow-y: auto;
    padding: .7rem 1rem;
  }
  .line {
    margin: .25rem 0;
    overflow-wrap: anywhere;
  }
  .line.system {
    font-size: .85rem;
    font-style: italic;
    color: var(--muted);
  }
  .line.mine b {
    color: var(--accent);
  }
  .compose {
    display: flex;
    gap: .4rem;
    padding: .7rem;
    border-top: 1px solid var(--line);
  }
  .toasts {
    position: fixed;
    right: 23rem;
    bottom: 5rem;
    display: flex;
    flex-direction: column;
    gap: .5rem;
    z-index: 10;
  }
  .toast {
    display: flex;
    align-items: center;
    gap: .7rem;
    max-width: 26rem;
    padding: .7rem .9rem;
    border-radius: .7rem;
    background: var(--panel-2);
    box-shadow: 0 .5rem 2rem rgba(0, 0, 0, .5);
  }
  @media (max-width: 800px) {
    .lobby {
      grid-template-columns: 1fr;
      grid-template-rows: auto minmax(0, 1fr);
    }
    .stage {
      aspect-ratio: 16 / 9;
    }
    aside {
      border-left: 0;
    }
    .toasts {
      right: 1rem;
      bottom: 1rem;
    }
    .volume {
      display: none;
    }
    .bar {
      gap: .35rem;
      padding: 1.6rem .6rem .6rem;
    }
    .time {
      min-width: 2.6rem;
    }
  }
</style>
