<script context='module'>
  // The category open last, open again when Settings opens.
  let lastCategory = 'account'
</script>

<script>
  // Settings of the TV interface: the categories on the left, their settings on the right (settings/lines.js has them
  // all, the PC app's that do something on a TV). ↑ / ↓ go through a column, → and ← from one column to the other, ←
  // from the categories to the menu. OK switches a setting, or opens a list of choices, the keyboard, a question, or a
  // page under the category (an extension, a section of the home page), that Back or ← closes.
  import { onDestroy, onMount, tick } from 'svelte'
  import { Check, ChevronRight, User } from 'lucide-svelte'
  import { toast } from 'svelte-sonner'
  import { click } from '@/modules/click.js'
  import { settings } from '@/modules/settings.js'
  import { sections } from '@/modules/sections.js'
  import { simklStatus } from '@/modules/sync/simkl.js'
  import { mdblistStatus } from '@/modules/sync/mdblist.js'
  import { pendingListUpdates } from '@/modules/sync/listqueue.js'
  import { movieAlerts } from '@/modules/moviealerts.js'
  import { manager } from '@/modules/extension.js'
  import { takeBack } from '../main/remote.js'
  import { focusItem, focusMenu } from './focus.js'
  import { CATEGORIES, build } from './settings/lines.js'
  import Picker from './settings/Picker.svelte'
  import Keyboard from './settings/Keyboard.svelte'
  import Confirm from './settings/Confirm.svelte'

  let selected = lastCategory
  /** Pages open under the category: { id, label, from (the line that opened it), ... }. */
  let stack = []
  /** The window open over the settings: { kind: 'picker' | 'keyboard' | 'confirm', props, from }. */
  let overlay = null

  let categoryList
  let panel

  // The load state of the extensions (Settings > Extensions) changes outside the settings.
  let extensionTick = 0
  onDestroy(manager.subscribe(() => { extensionTick++ }))

  const ui = {
    open: (view, from) => open(view, from),
    confirm: (props) => openOverlay('confirm', props, overlay?.from || lastLine)
  }

  $: category = CATEGORIES.find(entry => entry.id === selected) || CATEGORIES[0]
  $: view = stack.length ? stack[stack.length - 1] : { id: selected }
  $: lines = build(view, {
    settings: $settings,
    simkl: $simklStatus,
    mdblist: $mdblistStatus,
    pending: $pendingListUpdates,
    alerts: $movieAlerts,
    sections: $sections,
    extensionTick
  }, ui)
  // A list of choices shows the value as it is now (several choices change while the list stays open).
  $: overlayLine = overlay && lines.find(line => line.id === overlay.from)

  function select (id) {
    if (id === selected) return
    selected = id
    lastCategory = id
    setStack([])
    if (panel) panel.scrollTop = 0
  }

  // ---- Focus

  /** The line focused last, and its place, to come back to it (a line can go: a setting that hides another). */
  let lastLine = ''
  let lastIndex = 0
  /** The line focused last in each category or page. */
  const lastInView = new Map()
  const viewKey = (entry) => JSON.stringify([entry.id, entry.key ?? '', entry.index ?? '', entry.section ?? ''])

  function items () {
    return panel ? [...panel.querySelectorAll('[data-line]')] : []
  }

  function remember (item) {
    lastLine = item.dataset.line
    lastIndex = items().indexOf(item)
    lastInView.set(viewKey(view), lastLine)
  }

  /** Focus a line, with the heading and notes around it in view. */
  function reveal (item) {
    if (!item || !panel) return false
    item.focus({ preventScroll: true })
    remember(item)
    const box = panel.getBoundingClientRect()
    let top = item.getBoundingClientRect().top
    for (let previous = item.previousElementSibling; previous && !previous.hasAttribute('data-line'); previous = previous.previousElementSibling) {
      top = previous.getBoundingClientRect().top
    }
    let bottom = item.getBoundingClientRect().bottom
    for (let next = item.nextElementSibling; next && !next.hasAttribute('data-line'); next = next.nextElementSibling) {
      bottom = next.getBoundingClientRect().bottom
    }
    const margin = box.height * 0.06
    if (top < box.top + margin) panel.scrollBy({ top: top - box.top - margin, behavior: 'smooth' })
    else if (bottom > box.bottom - margin * 2) panel.scrollBy({ top: Math.min(bottom - box.bottom + margin * 2, top - box.top - margin), behavior: 'smooth' })
    return document.activeElement === item
  }

  function focusLine (id, fallback = 0) {
    const list = items()
    return reveal(list.find(item => item.dataset.line === id) || list[Math.max(0, Math.min(fallback, list.length - 1))])
  }

  function focusCategory (id = selected) {
    const entry = categoryList?.querySelector(`[data-category="${id}"]`)
    if (!focusItem(entry)) return
    select(id)
  }

  function enterPanel () {
    const id = lastInView.get(viewKey(view))
    if (!focusLine(id, 0)) focusCategory()
  }

  // The pointer of the Magic Remote focuses too.
  function onFocusIn (event) {
    const item = event.target.closest?.('[data-line]')
    if (item) remember(item)
  }

  /** The line focused went (a setting hid it, a list changed): the one at its place. */
  async function keepFocus () {
    await tick()
    if (overlay || !panel) return
    const active = document.activeElement
    if (active && active !== document.body && active.isConnected) return
    if (lastLine && document.querySelector('.tv-settings')) focusLine(lastLine, lastIndex)
  }
  $: keepFocus(lines)

  function onKey (event) {
    const key = event.key
    if (!['ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight'].includes(key)) return
    const entry = event.target.closest?.('[data-category]')
    const line = event.target.closest?.('[data-line]')
    if (!entry && !line) return
    event.preventDefault()
    event.stopPropagation()
    const step = key === 'ArrowDown' ? 1 : key === 'ArrowUp' ? -1 : 0
    if (entry) {
      const list = [...categoryList.querySelectorAll('[data-category]')]
      const next = step && list[list.indexOf(entry) + step]
      if (next) focusCategory(next.dataset.category)
      else if (key === 'ArrowLeft') focusMenu()
      else enterPanel()
      return
    }
    if (step) {
      const list = items()
      const next = list[list.indexOf(line) + step]
      if (next) reveal(next)
      else if (step < 0) panel.scrollTo({ top: 0, behavior: 'smooth' })
    } else if (key === 'ArrowLeft') {
      if (stack.length) back()
      else focusCategory()
    }
  }

  // ---- Pages under a category

  async function open (next, from) {
    lastInView.set(viewKey(view), from || lastLine)
    setStack([...stack, { ...next, from: from || lastLine }])
    await tick()
    if (panel) panel.scrollTop = 0
    focusLine('', 0)
  }

  async function back () {
    if (!stack.length) return
    const closed = stack[stack.length - 1]
    setStack(stack.slice(0, -1))
    await tick()
    if (!focusLine(closed.from, 0)) focusCategory()
  }

  // Back closes the page open under the category, before it leaves Settings.
  let releaseBack = null
  function holdBack (open) {
    if (open && !releaseBack) releaseBack = takeBack(() => back())
    else if (!open && releaseBack) {
      releaseBack()
      releaseBack = null
    }
  }
  function setStack (next) {
    stack = next
    holdBack(next.length > 0)
  }
  onDestroy(() => holdBack(false))

  // ---- Lines

  function openOverlay (kind, props, from) {
    overlay = { kind, props, from }
  }

  async function closeOverlay (closed) {
    if (overlay !== closed) return
    overlay = null
    await tick()
    const active = document.activeElement
    if (active && active !== document.body && active.isConnected) return
    if (!focusLine(closed.from, lastIndex)) focusCategory()
  }

  async function run (line) {
    try {
      await line.run()
    } catch (error) {
      console.error('Setting action failed', error)
      toast.error(line.title, { description: error?.message || String(error) })
    }
  }

  function activate (id) {
    const line = lines.find(entry => entry.id === id)
    if (!line) return
    if (line.type === 'toggle') {
      line.set(!line.on)
    } else if (line.type === 'choice' || line.type === 'multi') {
      openOverlay('picker', { title: line.title, description: line.description, options: line.options, multi: line.type === 'multi', onPick: line.type === 'multi' ? line.flip : line.set }, line.id)
    } else if (line.type === 'text') {
      openOverlay('keyboard', line.keyboard, line.id)
    } else if (line.type === 'link') {
      open(line.view, line.id)
    } else if (line.type === 'action') {
      const go = () => {
        run(line)
        if (line.back) back()
      }
      if (line.confirm) openOverlay('confirm', { ...line.confirm, onConfirm: go }, line.id)
      else go()
    }
  }

  onMount(async () => {
    await tick()
    // Opened by Back from a page that took the focus with it: the category open last.
    const active = document.activeElement
    if (!active || active === document.body || !active.isConnected) focusCategory()
  })
</script>

<!-- svelte-ignore a11y-no-static-element-interactions -->
<div class='tv-settings' data-page on:keydown={onKey} on:focusin={onFocusIn}>
  <h1>Settings</h1>
  <div class='categories' data-row bind:this={categoryList}>
    {#each CATEGORIES as entry (entry.id)}
      <div class='category' class:selected={entry.id === selected} data-item data-category={entry.id} data-last={entry.id === selected ? 'true' : undefined}
        use:click={enterPanel} on:focus={() => select(entry.id)}>
        <svelte:component this={entry.icon} size='3.2rem' strokeWidth='2.2' />
        <span>{entry.title}</span>
      </div>
    {/each}
  </div>
  <div class='crumbs'>
    {#if stack.length}
      <span class='root'>{category.title}</span>
      {#each stack as page, index (index)}<ChevronRight size='2.6rem' /><span>{page.label}</span>{/each}
    {:else}
      {category.title}
    {/if}
  </div>
  <div class='panel' bind:this={panel}>
    {#each lines as line (line.id)}
      {#if line.type === 'group'}
        <div class='group'>{line.title}</div>
      {:else if line.type === 'note'}
        <div class='note'><div class='title'>{line.title}</div>{#if line.description}<div class='description'>{line.description}</div>{/if}</div>
      {:else}
        <div class='line' class:danger={line.danger} class:dim={line.dim} data-item data-line={line.id}
          role={line.type === 'toggle' ? 'switch' : 'button'} aria-checked={line.type === 'toggle' ? !!line.on : undefined}
          use:click={() => activate(line.id)}>
          {#if line.avatar}
            {#if line.image}<img class='avatar' src={line.image} alt='' />{:else}<div class='avatar'><User size='3rem' /></div>{/if}
          {:else if line.image}
            <img class='icon' src={line.image} alt='' on:error={(event) => { event.currentTarget.style.visibility = 'hidden' }} />
          {/if}
          <div class='text'>
            <div class='title'>{line.title}</div>
            {#if line.description}<div class='description'>{line.description}</div>{/if}
          </div>
          {#if line.type === 'toggle'}
            <div class='toggle' class:on={line.on}>{#if line.on}<Check size='2.6rem' strokeWidth='3' />{/if}</div>
          {:else if line.value}
            <div class='choice'>{line.value}</div>
          {/if}
          {#if line.type === 'link' || line.chevron}<ChevronRight size='3.4rem' />{/if}
        </div>
      {/if}
    {/each}
  </div>
</div>

{#if overlay?.kind === 'picker'}
  {@const current = overlay}
  <Picker {...current.props} selected={overlayLine?.current ?? null} onClose={() => closeOverlay(current)} />
{:else if overlay?.kind === 'keyboard'}
  {@const current = overlay}
  <Keyboard {...current.props} onClose={() => closeOverlay(current)} />
{:else if overlay?.kind === 'confirm'}
  {@const current = overlay}
  <Confirm {...current.props} onClose={() => closeOverlay(current)} />
{/if}

<style>
  .tv-settings {
    position: absolute;
    top: 0;
    left: 0;
    right: 0;
    bottom: 0;
  }
  h1 {
    margin: 6rem 0 0 14rem;
    font-size: 4.8rem;
    font-weight: 700;
    color: #fff;
  }
  .categories {
    position: absolute;
    top: 15rem;
    left: 14rem;
    width: 38rem;
  }
  .category {
    display: flex;
    align-items: center;
    height: 7.6rem;
    margin-bottom: 1rem;
    padding: 0 2.4rem;
    border-radius: 1.4rem;
    color: #9aa0a6;
    font-size: 2.8rem;
    font-weight: 600;
    outline: none;
    cursor: pointer;
  }
  .category span {
    margin-left: 2rem;
  }
  .category.selected {
    background: rgba(255, 255, 255, .08);
    color: #fff;
  }
  .category:focus {
    background: #fff;
    color: #0b0c0e;
    box-shadow: 0 0 0 .45rem #02a9ff !important;
  }
  .crumbs {
    position: absolute;
    top: 15rem;
    left: 58rem;
    right: 8rem;
    display: flex;
    align-items: center;
    height: 5rem;
    font-size: 2.6rem;
    font-weight: 700;
    color: #fff;
    white-space: nowrap;
    overflow: hidden;
  }
  .crumbs :global(svg) {
    flex-shrink: 0;
    margin: 0 .8rem;
    color: #80868d;
  }
  .crumbs span {
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .crumbs .root {
    flex-shrink: 0;
    color: #80868d;
  }
  .panel {
    position: absolute;
    top: 21rem;
    left: 57rem;
    right: 7rem;
    bottom: 0;
    padding: 1rem 1rem 16rem;
    overflow-y: auto;
  }
  .panel::-webkit-scrollbar {
    display: none;
  }
  .group {
    margin: 3.2rem 0 1.4rem;
    font-size: 2.2rem;
    font-weight: 700;
    letter-spacing: .1rem;
    text-transform: uppercase;
    color: #80868d;
  }
  .group:first-child {
    margin-top: .6rem;
  }
  .note {
    margin: 0 0 1.2rem;
    padding: 1.4rem 2.8rem;
    border-radius: 1.4rem;
    border: .2rem dashed rgba(255, 255, 255, .12);
    color: #c4c8cd;
  }
  .note .title {
    font-size: 2.6rem;
  }
  .line {
    display: flex;
    align-items: center;
    min-height: 9.6rem;
    margin-bottom: 1.2rem;
    padding: 1.4rem 2.8rem;
    border-radius: 1.4rem;
    background: rgba(255, 255, 255, .06);
    color: #e8eaed;
    outline: none;
    cursor: pointer;
  }
  .line.danger {
    color: #ff8a80;
  }
  .line.dim {
    opacity: .5;
  }
  .line:focus {
    background: #fff;
    color: #0b0c0e;
    opacity: 1;
    box-shadow: 0 0 0 .45rem #02a9ff !important;
  }
  .line.danger:focus {
    color: #b3261e;
    box-shadow: 0 0 0 .45rem #ff5252 !important;
  }
  .text {
    flex: 1;
    min-width: 0;
  }
  .title {
    font-size: 2.9rem;
    font-weight: 600;
    overflow-wrap: break-word;
  }
  .description {
    margin-top: .4rem;
    font-size: 2.2rem;
    opacity: .7;
    overflow-wrap: break-word;
  }
  .avatar, .icon {
    flex-shrink: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    width: 6.4rem;
    height: 6.4rem;
    margin-right: 2.4rem;
    object-fit: cover;
    background: rgba(255, 255, 255, .12);
  }
  .avatar {
    border-radius: 50%;
  }
  .icon {
    border-radius: 1.2rem;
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
  .choice {
    flex-shrink: 0;
    max-width: 36rem;
    margin-left: 3rem;
    padding: 1rem 2.2rem;
    border-radius: 1rem;
    background: rgba(2, 169, 255, .18);
    color: inherit;
    font-size: 2.5rem;
    font-weight: 600;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
</style>
