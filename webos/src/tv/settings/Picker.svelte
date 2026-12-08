<script>
  // A list of choices over the settings, on the right of the screen. One choice: OK picks it and closes the list.
  // Several (`multi`): OK turns each one on or off, Back or ← closes the list. ↑ / ↓ go through the choices.
  import { onMount, onDestroy, tick } from 'svelte'
  import { Check } from 'lucide-svelte'
  import { click } from '@/modules/click.js'
  import { takeBack } from '../../main/remote.js'
  import { focusItem } from '../focus.js'

  export let title = ''
  export let description = ''
  /** @type {Array<[any, string, string?]>} value, label, description */
  export let options = []
  /** The value picked (one choice), the values on (several). */
  export let selected = null
  export let multi = false
  /** @type {(value: any) => void} */
  export let onPick
  /** @type {() => void} */
  export let onClose

  let list
  const release = takeBack(() => onClose())
  onDestroy(release)

  const isOn = (value, current) => multi ? Array.isArray(current) && current.includes(value) : current === value

  function pick (value) {
    onPick(value)
    if (!multi) onClose()
  }

  function onKey (event) {
    const step = event.key === 'ArrowDown' ? 1 : event.key === 'ArrowUp' ? -1 : 0
    if (event.key === 'ArrowLeft' || event.key === 'Escape') {
      event.preventDefault()
      event.stopPropagation()
      onClose()
      return
    }
    if (!step && event.key !== 'ArrowRight') return
    event.preventDefault()
    event.stopPropagation()
    if (!step) return
    const items = [...list.querySelectorAll('[data-item]')]
    const next = items[items.indexOf(document.activeElement) + step]
    if (next) focusItem(next)
  }

  onMount(async () => {
    await tick()
    const items = [...list.querySelectorAll('[data-item]')]
    focusItem(items.find(item => item.classList.contains('on')) || items[0], 'center')
  })
</script>

<!-- svelte-ignore a11y-no-static-element-interactions -->
<div class='picker-backdrop' on:keydown={onKey}>
  <div class='picker' role='listbox' aria-multiselectable={multi}>
    <h2>{title}</h2>
    {#if description}<p class='intro'>{description}</p>{/if}
    <div class='options' bind:this={list}>
      {#each options as [value, label, detail] (value)}
        <div class='option' class:on={isOn(value, selected)} data-item role='option' aria-selected={isOn(value, selected)} use:click={() => pick(value)}>
          <div class='text'><div class='label'>{label}</div>{#if detail}<div class='detail'>{detail}</div>{/if}</div>
          {#if multi}
            <div class='box' class:checked={isOn(value, selected)}>{#if isOn(value, selected)}<Check size='2.4rem' strokeWidth='3' />{/if}</div>
          {:else if isOn(value, selected)}
            <Check size='3rem' strokeWidth='3' />
          {/if}
        </div>
      {/each}
    </div>
    <div class='hint'>{multi ? 'OK turns a choice on or off · Back closes' : 'OK picks · Back closes'}</div>
  </div>
</div>

<style>
  .picker-backdrop {
    position: fixed;
    top: 0;
    left: 0;
    right: 0;
    bottom: 0;
    z-index: 40;
    background: rgba(0, 0, 0, .55);
  }
  .picker {
    position: absolute;
    top: 0;
    right: 0;
    bottom: 0;
    width: 68rem;
    display: flex;
    flex-direction: column;
    padding: 6rem 4rem 0 5rem;
    background: #17191c;
    box-shadow: -2rem 0 6rem rgba(0, 0, 0, .6);
  }
  h2 {
    margin: 0 0 1rem;
    font-size: 4rem;
    font-weight: 700;
    color: #fff;
  }
  .intro {
    margin: 0 0 1.6rem;
    font-size: 2.3rem;
    color: #9aa0a6;
  }
  .options {
    flex: 1;
    overflow-y: auto;
    padding: 1rem 1rem 12rem;
  }
  .options::-webkit-scrollbar {
    display: none;
  }
  .option {
    display: flex;
    align-items: center;
    min-height: 8rem;
    margin-bottom: 1rem;
    padding: 1.2rem 2.4rem;
    border-radius: 1.2rem;
    background: rgba(255, 255, 255, .06);
    color: #e8eaed;
    outline: none;
    cursor: pointer;
  }
  .option.on {
    color: #02a9ff;
  }
  .option:focus {
    background: #fff;
    color: #0b0c0e;
    box-shadow: 0 0 0 .45rem #02a9ff !important;
  }
  .text {
    flex: 1;
    min-width: 0;
  }
  .label {
    font-size: 2.8rem;
    font-weight: 600;
  }
  .detail {
    margin-top: .3rem;
    font-size: 2.1rem;
    opacity: .7;
  }
  .box {
    display: flex;
    align-items: center;
    justify-content: center;
    width: 4rem;
    height: 4rem;
    margin-left: 2rem;
    border-radius: .9rem;
    border: .3rem solid currentColor;
    opacity: .6;
  }
  .box.checked {
    border-color: #02a9ff;
    background: #02a9ff;
    color: #fff;
    opacity: 1;
  }
  .hint {
    padding: 2rem 0 3rem;
    font-size: 2.1rem;
    color: #80868d;
  }
</style>
