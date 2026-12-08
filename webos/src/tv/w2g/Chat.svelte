<script>
  // The chat of a Watch Together lobby, to read: its last messages, the newest at the bottom (they are written with
  // "Send a message", Controls.svelte). The lines of the lobby (joins, leaves, actions) in grey.
  import { tick } from 'svelte'
  import { memberName } from '@/routes/w2g/components/sync.js'

  /** @type {import('@/routes/w2g/components/w2g.js').W2GClient} */
  export let client
  export let limit = 60

  $: messages = client.messages
  $: chat = $messages.slice(-limit)

  let box
  async function scrollDown () {
    await tick()
    if (box) box.scrollTop = box.scrollHeight
  }
  $: scrollDown(chat)
</script>

<div class='chat' bind:this={box}>
  {#each chat as entry (entry)}
    {#if entry.type === 'system'}
      <div class='entry system'>{entry.message}</div>
    {:else}
      <div class='entry' class:own={entry.type === 'outgoing'}><span class='name'>{entry.type === 'outgoing' ? 'You' : memberName(entry.user)}</span> {entry.message}</div>
    {/if}
  {:else}
    <div class='empty'>No messages yet.</div>
  {/each}
</div>

<style>
  .chat {
    height: 100%;
    overflow-y: auto;
    padding: 1rem 0;
  }
  .chat::-webkit-scrollbar {
    display: none;
  }
  .entry {
    padding: .7rem 0;
    font-size: 2.5rem;
    line-height: 1.4;
    color: #e8eaed;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
  }
  .entry.own {
    color: #c4c8cd;
  }
  .name {
    font-weight: 700;
    color: #fff;
  }
  .entry.system {
    font-size: 2.1rem;
    font-style: italic;
    color: #80868d;
  }
  .empty {
    padding: 2rem 0;
    font-size: 2.3rem;
    color: #80868d;
  }
</style>
