<script>
  // A question over the settings (delete, reset, install): the text, then Cancel and the action. ← / → go from one button
  // to the other, Back cancels. Cancel has the focus first, the action being the one that cannot be undone.
  import { onMount, onDestroy, tick } from 'svelte'
  import { click } from '@/modules/click.js'
  import { takeBack } from '../../main/remote.js'
  import { focusItem } from '../focus.js'

  export let title = ''
  /** @type {string[]} paragraphs */
  export let text = []
  /** @type {Array<[string, string]>} label, value */
  export let details = []
  export let button = 'OK'
  export let danger = false
  /** @type {() => void} */
  export let onConfirm
  /** @type {() => void} */
  export let onClose

  let buttons
  const release = takeBack(() => onClose())
  onDestroy(release)

  function confirm () {
    onClose()
    onConfirm()
  }

  function onKey (event) {
    if (event.key === 'Escape') {
      event.preventDefault()
      event.stopPropagation()
      onClose()
      return
    }
    if (!event.key.startsWith('Arrow')) return
    event.preventDefault()
    event.stopPropagation()
    const list = [...buttons.querySelectorAll('[data-item]')]
    const index = list.indexOf(document.activeElement)
    const next = event.key === 'ArrowRight' ? list[index + 1] : event.key === 'ArrowLeft' ? list[index - 1] : null
    if (next) focusItem(next)
  }

  onMount(async () => {
    await tick()
    focusItem(buttons.querySelector('[data-item]'))
  })
</script>

<!-- svelte-ignore a11y-no-static-element-interactions -->
<div class='confirm-backdrop' on:keydown={onKey}>
  <div class='dialog' role='alertdialog' aria-label={title}>
    <h2>{title}</h2>
    {#each text.filter(Boolean) as paragraph, index (index)}<p>{paragraph}</p>{/each}
    {#if details.length}
      <div class='details'>
        {#each details as [label, value], index (index)}
          <div class='detail'><div class='label'>{label}</div><div class='value'>{value}</div></div>
        {/each}
      </div>
    {/if}
    <div class='buttons' bind:this={buttons}>
      <div class='button' data-item use:click={onClose}>Cancel</div>
      <div class='button primary' class:danger data-item use:click={confirm}>{button}</div>
    </div>
  </div>
</div>

<style>
  .confirm-backdrop {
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
  .dialog {
    width: 96rem;
    max-height: 90vh;
    overflow-y: auto;
    padding: 4.8rem 5.6rem 4.4rem;
    border-radius: 2.4rem;
    background: #17191c;
    color: #e8eaed;
    box-shadow: 0 2rem 6rem rgba(0, 0, 0, .6);
  }
  .dialog::-webkit-scrollbar {
    display: none;
  }
  h2 {
    margin: 0 0 2rem;
    font-size: 4rem;
    font-weight: 700;
    color: #fff;
  }
  p {
    margin: 0 0 1.4rem;
    font-size: 2.6rem;
    line-height: 1.45;
    overflow-wrap: break-word;
  }
  .details {
    margin: 2rem 0 0;
  }
  .detail {
    display: flex;
    padding: 1rem 0;
    font-size: 2.4rem;
    border-top: .1rem solid rgba(255, 255, 255, .08);
  }
  .detail .label {
    flex-shrink: 0;
    width: 26rem;
    color: #9aa0a6;
  }
  .detail .value {
    flex: 1;
    min-width: 0;
    overflow-wrap: break-word;
  }
  .buttons {
    display: flex;
    justify-content: flex-end;
    margin-top: 3.6rem;
  }
  .button {
    margin-left: 2rem;
    padding: 1.6rem 4.4rem;
    border-radius: 1.2rem;
    background: #2a2e33;
    font-size: 2.8rem;
    font-weight: 600;
    outline: none;
    cursor: pointer;
  }
  .button.primary {
    background: rgba(2, 169, 255, .25);
  }
  .button.primary.danger {
    background: rgba(255, 82, 82, .25);
  }
  .button:focus {
    background: #fff;
    color: #0b0c0e;
    box-shadow: 0 0 0 .45rem #02a9ff !important;
  }
  .button.danger:focus {
    box-shadow: 0 0 0 .45rem #ff5252 !important;
  }
</style>
