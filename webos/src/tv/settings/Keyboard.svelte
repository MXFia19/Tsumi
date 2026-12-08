<script>
  // A keyboard on the screen, for the text of a setting (a name, an address, a key). The arrows go from key to key, OK
  // types; Done gives the text to `submit`, which can answer with an error to show (the keyboard then stays). The keys of
  // a keyboard plugged into the TV type too. Back or Esc closes it without changing anything.
  import { onMount, onDestroy, tick } from 'svelte'
  import { ArrowBigUp, Delete, Space, X, Check } from 'lucide-svelte'
  import { click } from '@/modules/click.js'
  import { takeBack } from '../../main/remote.js'
  import { focusItem } from '../focus.js'

  export let title = ''
  export let description = ''
  export let initial = ''
  export let placeholder = ''
  /** 'url' adds the keys of a web address; 'hex' has the digits and a-f only (the code of a Watch Together lobby). */
  export let layout = 'text'
  export let maxLength = 500
  /** @type {(text: string) => (string | void | Promise<string | void>)} an error message keeps the keyboard open */
  export let submit
  /** @type {() => void} */
  export let onClose

  const hex = layout === 'hex'
  const LETTERS = (hex ? ['1234567890', 'abcdef'] : ['1234567890', 'qwertyuiop', 'asdfghjkl-', 'zxcvbnm_./']).map(line => line.split(''))
  const SYMBOLS = hex ? [] : layout === 'url' ? [':', '?', '=', '&', '%', '#', '@', '~', '+', ','] : ['!', '?', '&', "'", '(', ')', ':', ',', '+', '#']

  let text = initial || ''
  let upper = false
  let error = ''
  let busy = false
  let board
  let field
  // The end of a long text stays in view.
  function scrollEnd () {
    tick().then(() => { if (field) field.scrollLeft = field.scrollWidth })
  }
  $: scrollEnd(text)

  const release = takeBack(() => onClose())
  onDestroy(release)

  function type (value) {
    if (hex) value = value.toLowerCase().replace(/[^0-9a-f]/g, '')
    if (busy || !value || text.length >= maxLength) return
    text = (text + value).slice(0, maxLength)
    error = ''
  }
  function letter (key) {
    type(upper ? key.toUpperCase() : key)
  }
  function erase () {
    text = text.slice(0, -1)
    error = ''
  }
  function clear () {
    text = ''
    error = ''
  }
  async function done () {
    if (busy) return
    busy = true
    error = ''
    try {
      const answer = await submit(text)
      if (typeof answer === 'string' && answer) error = answer
      else onClose()
    } catch (failure) {
      error = failure?.message || String(failure)
    } finally {
      busy = false
    }
  }

  /** The key of the line above / below nearest to this one (the lines do not have the same keys). */
  function nearest (key, step) {
    const keys = [...board.querySelectorAll('[data-item]')]
    const rect = key.getBoundingClientRect()
    const centre = rect.left + rect.width / 2
    const lines = [...new Set(keys.map(other => other.offsetTop))].sort((a, b) => a - b)
    const line = lines[lines.indexOf(key.offsetTop) + step]
    if (line === undefined) return null
    return keys.filter(other => other.offsetTop === line).reduce((best, other) => {
      const box = other.getBoundingClientRect()
      const distance = Math.abs(box.left + box.width / 2 - centre)
      return !best || distance < best.distance ? { other, distance } : best
    }, null)?.other
  }

  function onKey (event) {
    if (event.key === 'Escape') {
      event.preventDefault()
      event.stopPropagation()
      onClose()
      return
    }
    const key = event.target.closest?.('[data-item]')
    if (key && event.key.startsWith('Arrow')) {
      event.preventDefault()
      event.stopPropagation()
      const keys = [...board.querySelectorAll('[data-item]')].filter(other => other.offsetTop === key.offsetTop)
      const index = keys.indexOf(key)
      let next = null
      if (event.key === 'ArrowLeft') next = keys[index - 1]
      else if (event.key === 'ArrowRight') next = keys[index + 1]
      else next = nearest(key, event.key === 'ArrowDown' ? 1 : -1)
      if (next) focusItem(next)
      return
    }
    // A keyboard plugged into the TV.
    if (event.ctrlKey || event.altKey || event.metaKey) return
    if (event.key === 'Backspace') {
      event.preventDefault()
      event.stopPropagation()
      erase()
    } else if (event.key?.length === 1) {
      event.preventDefault()
      event.stopPropagation()
      type(event.key)
    }
  }

  onMount(async () => {
    await tick()
    focusItem(board.querySelector('[data-item]'))
  })
</script>

<!-- svelte-ignore a11y-no-static-element-interactions -->
<div class='keyboard-backdrop' on:keydown={onKey}>
  <div class='sheet'>
    <h2>{title}</h2>
    {#if description}<p class='intro'>{description}</p>{/if}
    <div class='field' class:empty={!text} bind:this={field}>
      <span class='text'>{text || placeholder}</span><span class='caret'></span>
    </div>
    <div class='status' class:error>{busy ? 'Checking…' : error}</div>
    <div class='board' bind:this={board}>
      {#each LETTERS as line, index (index)}
        <div class='line'>
          {#each line as key (key)}
            <div class='key' data-item use:click={() => letter(key)}>{upper ? key.toUpperCase() : key}</div>
          {/each}
        </div>
      {/each}
      {#if SYMBOLS.length}
        <div class='line'>
          {#each SYMBOLS as key (key)}
            <div class='key' data-item use:click={() => type(key)}>{key}</div>
          {/each}
        </div>
      {/if}
      <div class='line'>
        {#if !hex}
          <div class='key wide' class:active={upper} data-item use:click={() => { upper = !upper }} aria-label='Capital letters'><ArrowBigUp size='3rem' /><span>Caps</span></div>
        {/if}
        {#if layout === 'url'}
          <div class='key wide' data-item use:click={() => type('https://')}><span>https://</span></div>
        {/if}
        {#if !hex}
          <div class='key wide' data-item use:click={() => type(' ')}><Space size='3rem' /><span>Space</span></div>
        {/if}
        <div class='key' data-item use:click={erase} aria-label='Delete'><Delete size='3rem' /></div>
        <div class='key' data-item use:click={clear} aria-label='Clear'><X size='3rem' /></div>
        <div class='key wide done' data-item use:click={done}><Check size='3rem' /><span>Done</span></div>
      </div>
    </div>
  </div>
</div>

<style>
  .keyboard-backdrop {
    position: fixed;
    top: 0;
    left: 0;
    right: 0;
    bottom: 0;
    z-index: 40;
    display: flex;
    align-items: center;
    justify-content: center;
    background: rgba(0, 0, 0, .7);
  }
  .sheet {
    width: 118rem;
    padding: 4.4rem 5rem 4rem;
    border-radius: 2.4rem;
    background: #17191c;
    box-shadow: 0 2rem 6rem rgba(0, 0, 0, .6);
  }
  h2 {
    margin: 0 0 1rem;
    font-size: 4rem;
    font-weight: 700;
    color: #fff;
  }
  .intro {
    margin: 0 0 2rem;
    font-size: 2.3rem;
    color: #9aa0a6;
  }
  .field {
    display: flex;
    align-items: center;
    height: 8rem;
    padding: 0 2.4rem;
    border-radius: 1.2rem;
    background: rgba(255, 255, 255, .1);
    font-size: 3rem;
    color: #fff;
    white-space: pre;
    overflow: hidden;
  }
  .field.empty .text {
    color: #80868d;
    font-size: 2.6rem;
  }
  .caret {
    flex-shrink: 0;
    width: .3rem;
    height: 4rem;
    margin-left: .3rem;
    background: #02a9ff;
    animation: blink 1s steps(1) infinite;
  }
  .field.empty .caret {
    order: -1;
    margin: 0 1rem 0 0;
  }
  @keyframes blink {
    50% { opacity: 0; }
  }
  .status {
    min-height: 3.6rem;
    margin: 1.2rem 0 1.6rem;
    font-size: 2.3rem;
    color: #9aa0a6;
  }
  .status.error {
    color: #ff6b6b;
  }
  .line {
    display: flex;
  }
  .key {
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
    width: 9.8rem;
    height: 7.4rem;
    margin: 0 1rem 1rem 0;
    border-radius: 1rem;
    background: rgba(255, 255, 255, .08);
    color: #e8eaed;
    font-size: 3rem;
    font-weight: 600;
    outline: none;
    cursor: pointer;
  }
  .key.wide {
    width: auto;
    padding: 0 2.6rem;
    font-size: 2.5rem;
  }
  .key.wide span {
    margin-left: 1.2rem;
  }
  .key.wide span:only-child {
    margin-left: 0;
  }
  .key.active {
    color: #02a9ff;
  }
  .key.done {
    margin-left: auto;
    margin-right: 0;
    background: rgba(2, 169, 255, .22);
  }
  .key:focus {
    background: #fff;
    color: #0b0c0e;
    box-shadow: 0 0 0 .4rem #02a9ff !important;
  }
</style>
