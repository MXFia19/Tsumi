<script>
  // A name of the Cast & Crew row of the details page. OK opens the page of the person (Person.svelte).
  import { User } from 'lucide-svelte'
  import { click } from '@/modules/click.js'
  import { modal } from '@/modules/navigation.js'

  /** @type {import('@/modules/people/logic.js').Person} */
  export let person
  let failed = false
</script>

<div class='tv-person' data-item aria-label={person.role ? `${person.name}, ${person.role}` : person.name} use:click={() => modal.open(modal.PERSON, { id: person.id, name: person.name, image: person.image })}>
  <div class='picture'>
    {#if person.image && !failed}
      <img src='https://image.tmdb.org/t/p/w185{person.image}' alt='' loading='lazy' decoding='async' on:error={() => { failed = true }} />
    {:else}
      <User size='6rem' />
    {/if}
  </div>
  <div class='name'>{person.name}</div>
  {#if person.role}<div class='role'>{person.role}</div>{/if}
</div>

<style>
  .tv-person {
    flex: none;
    width: 17rem;
    margin-right: 3rem;
    outline: none;
    cursor: pointer;
  }
  .picture {
    display: flex;
    align-items: center;
    justify-content: center;
    height: 25.5rem;
    border-radius: 1rem;
    overflow: hidden;
    background: #22262b;
    color: #6d747c;
    transition: transform .15s ease-out, box-shadow .15s ease-out;
  }
  img {
    width: 100%;
    height: 100%;
    object-fit: cover;
    display: block;
  }
  .tv-person:focus .picture {
    transform: scale(1.06);
    box-shadow: 0 0 0 .45rem #fff, 0 1.2rem 3rem rgba(0, 0, 0, .6);
  }
  .name, .role {
    display: -webkit-box;
    -webkit-line-clamp: 2;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }
  .name {
    margin-top: 1.4rem;
    font-size: 2.2rem;
    line-height: 1.25;
    color: #e8eaed;
  }
  .role {
    margin-top: .4rem;
    font-size: 2rem;
    line-height: 1.25;
    color: #9aa0a6;
  }
  .tv-person:focus .name, .tv-person:focus .role {
    color: #fff;
  }
  /* Its own focus style: not the ring of css.css (*:focus-visible). */
  .tv-person:focus {
    box-shadow: none !important;
  }
</style>
