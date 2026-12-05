<script>
  import { click } from '@/modules/click.js'
  import SettingCard from '@/routes/settings/components/SettingCard.svelte'
  import MovieAlertsSettings from '@/routes/settings/components/MovieAlertsSettings.svelte'
  import Helper from '@/modules/helper.js'
  import { Trash2 } from 'lucide-svelte'
  export let settings

  // Settings > Notifications: system notifications, the AniList feed, announcements, the Releases feeds and the movie
  // release alerts.
  const listStatus = [['Watching', 'CURRENT'], ['Planning', 'PLANNING'], ['Paused', 'PAUSED'], ['Completed', 'COMPLETED'], ['Dropped', 'DROPPED'], ['Rewatching', 'REPEATING'], ['Not on List', 'NOTONLIST']]
</script>

<h4 class='mb-10 font-weight-bold'>Notification Settings</h4>
<SettingCard title='System Notifications' description='Allows custom system notifications to be sent, with this disabled you will still get in-app notifications. If you enable system notifications and have MULTIPLE Notification Feeds specified, such as Releases and Anilist you WILL be spammed with multiple notifications. Consider choosing a single feed based on your needs.'>
  <div class='custom-switch'>
    <input type='checkbox' id='system-notify' bind:checked={settings.systemNotify} />
    <label for='system-notify'>{settings.systemNotify ? 'On' : 'Off'}</label>
  </div>
</SettingCard>
{#if Helper.isAniAuth()}
  <SettingCard title='AniList Notifications' description='Get notifications from your AniList account, showing when episodes have aired and any new anime titles you are following have been added to the database. Limited will only get important notifications like when a new season is announced.'>
    <select class='form-control bg-dark w-120 mw-120 mw-full text-truncate' bind:value={settings.aniNotify}>
      <option value='all' selected>All</option>
      <option value='limited'>Limited</option>
      <option value='none'>None</option>
    </select>
  </SettingCard>
{/if}

<h4 class='mb-10 font-weight-bold'>Announcements</h4>
{#each ['Sub', 'Dub', 'Hentai', 'Western'] as type}
  {#if type !== 'Hentai' || settings.adult === 'hentai'}
    <SettingCard title='{type} Announcements' description={`Get ${type} announcement notifications when an airing date is confirmed. Choose to get all announcements, updates on sequels for related anime you're following, or turn off notifications entirely.`}>
      <select class='form-control bg-dark w-120 mw-120 text-truncate' bind:value={settings[`${type.toLowerCase()}Announce`]}>
        <option value='all' selected>All</option>
        <option value='following' selected>Following</option>
        <option value='none'>None</option>
      </select>
    </SettingCard>
  {/if}
{/each}

<h4 class='mb-10 font-weight-bold'>Releases</h4>
<SettingCard title='Releases Notifications' description='When a new episode is added to any of the Releases feeds, a notification will be sent depending on your list status.'>
  <div>
    {#each settings.releasesNotify as status, i}
      <div class='input-group mb-10 w-210 mw-full'>
        <select id='dubs-notify-{i}' class='w-100 form-control mw-full bg-dark text-truncate' bind:value={settings.releasesNotify[i]}>
          <option disabled value=''>Select a status</option>
          {#each listStatus.filter(option => !settings.releasesNotify.includes(option[1]) || status === option[1]) as option}
            <option value={option[1]}>{option[0]}</option>
          {/each}
        </select>
        <div class='input-group-append'>
          <button type='button' use:click={() => { settings.releasesNotify.splice(i, 1); settings.releasesNotify = settings.releasesNotify }} class='btn btn-danger btn-square input-group-append px-5 d-flex align-items-center'><Trash2 size='1.8rem' /></button>
        </div>
      </div>
    {/each}
    <button type='button' disabled={listStatus.every(option => settings.releasesNotify.includes(option[1]))} use:click={() => { settings.releasesNotify = [...settings.releasesNotify, ''] }} class='btn btn-primary mb-10 mr-10 d-flex align-items-center justify-content-center'><span>Add Status</span></button>
  </div>
</SettingCard>
<MovieAlertsSettings />

<style>
  .w-210 {
    width: 21rem;
  }
  .w-120 {
    width: 12rem;
  }
</style>
