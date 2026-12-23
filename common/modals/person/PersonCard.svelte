<script>
  import { User } from 'lucide-svelte'
  import { click } from '@/modules/click.js'
  import { modal } from '@/modules/navigation.js'

  /** A name of the "Cast & Crew" list: opens the page of the person. @type {import('@/modules/people/logic.js').Person} */
  export let person
  let failed = false
</script>

<!-- "small-card": ToggleList counts how many fit on a row with it. -->
<div class='small-card person p-10 pointer' title={person.role ? `${person.name} · ${person.role}` : person.name} use:click={() => modal.open(modal.PERSON, { id: person.id, name: person.name, image: person.image })}>
  <div class='photo rounded overflow-hidden bg-dark-light d-flex align-items-center justify-content-center'>
    {#if person.image && !failed}
      <img class='w-full h-full' src='https://image.tmdb.org/t/p/w185{person.image}' alt='' loading='lazy' draggable='false' on:error={() => { failed = true }} />
    {:else}
      <User size='4rem' class='text-muted' />
    {/if}
  </div>
  <div class='text-white font-weight-bold font-size-14 mt-10 name'>{person.name}</div>
  {#if person.role}<div class='text-muted font-size-12 name role'>{person.role}</div>{/if}
</div>

<style>
  .person {
    width: 14rem;
    flex: none;
  }
  .photo {
    aspect-ratio: 2 / 3;
    transition: transform .2s ease;
  }
  .photo img {
    object-fit: cover;
  }
  .person:hover .photo, .person:focus-visible .photo {
    transform: scale(1.04);
  }
  .name {
    display: -webkit-box;
    -webkit-line-clamp: 2;
    -webkit-box-orient: vertical;
    overflow: hidden;
    line-height: 1.25;
  }
  .role {
    margin-top: .3rem;
    text-transform: none;
  }
</style>
