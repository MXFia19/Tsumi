import { cache, caches } from '@/modules/cache.js'
import { writable } from 'simple-store-svelte'
import { defaults } from '@/modules/util.js'
import { libraryRows, withLibraryRows, forYouRows, withForYouRows } from '@/modules/homesections.js'
import { toast } from 'svelte-sonner'
import { IPC } from '@/modules/bridge.js'
import Debug from 'debug'
const debug = Debug('ui:settings')

/** @type {{viewer: import('./al').Query<{Viewer: import('./al').Viewer}>, token: string, expires_in?: number, reauth?: boolean} | null} */
export let alToken = JSON.parse(localStorage.getItem('ALviewer')) || null
/** @type {{viewer: import('./mal').Query<{Viewer: import('./mal').Viewer}>, token: string, refresh: string, refresh_in: number, reauth: boolean} | null} */
export let malToken = JSON.parse(localStorage.getItem('MALviewer')) || null

let storedSettings = cache.getEntry(caches.GENERAL, 'settings')
let scopedDefaults
try {
  setDefaults()
} catch (e) {
  resetSettings()
}

function setDefaults () {
  // A home layout of a version without the movies & series library gets its rows, once: they can then be removed.
  if (storedSettings.homeSections && !storedSettings.homeLibraryRows) storedSettings = { ...storedSettings, homeSections: withLibraryRows(storedSettings.homeSections), homeLibraryRows: true }
  // Same for the suggestions.
  if (storedSettings.homeSections && !storedSettings.homeForYouRows) storedSettings = { ...storedSettings, homeSections: withForYouRows(storedSettings.homeSections), homeForYouRows: true }
  const dynamicCustom = (storedSettings.customSections || defaults.customSections).map(([title]) => [title, 'TRENDING_DESC', ['TV', 'MOVIE']])
  const dynamicWestern = (storedSettings.westernSections || defaults.westernSections).map(([title]) => [title, 'N/A', ['TV', 'MOVIE']])

  const baseLayout = [
    ['Continue Watching', 'UPDATED_TIME_DESC', []],
    ...libraryRows(),
    ...forYouRows(),
    ['Anime - Trending now', 'N/A', ['TV', 'MOVIE']],
    dynamicWestern.find(s => s[0] === 'Western - Trending Now') || ['Western - Trending Now', 'N/A', ['TV', 'MOVIE']],
    ['Anime - Recent Subs', 'N/A', ['TV', 'MOVIE', 'OVA', 'ONA']],
    ['Western - Recent TV Episodes', 'N/A', ['TV']],
    dynamicCustom.find(s => s[0] === 'Anime - Romance') || ['Anime - Romance', 'TRENDING_DESC', ['TV', 'MOVIE']],
    dynamicWestern.find(s => s[0] === 'Western - Crime Dramas') || ['Western - Crime Dramas', 'N/A', ['TV', 'MOVIE']],
    ['Anime - Recent Dubs', 'N/A', ['TV', 'MOVIE', 'OVA', 'ONA']],
    dynamicCustom.find(s => s[0] === 'Anime - Isekai Comedy') || ['Anime - Isekai Comedy', 'TRENDING_DESC', ['TV', 'MOVIE']],
    dynamicWestern.find(s => s[0] === 'Western - Sci-Fi & Fantasy') || ['Western - Sci-Fi & Fantasy', 'N/A', ['TV', 'MOVIE']],
    ['Anime - Popular This Season', 'N/A', ['TV', 'MOVIE']],
    ['Anime - All Time Popular', 'N/A', ['TV', 'MOVIE']],
    ['Sequels You Missed', 'POPULARITY_DESC', []],
    ['Planning List', 'POPULARITY_DESC', []]
  ]

  const baseTitles = new Set(baseLayout.map(s => s[0]))
  const extras = [
    ...dynamicCustom.filter(s => !baseTitles.has(s[0])),
    ...dynamicWestern.filter(s => !baseTitles.has(s[0]))
  ]

  scopedDefaults = {
    homeSections: [...baseLayout, ...extras]
  }
}

/** @type {import('simple-store-svelte').Writable<number[]>} */
export const sync = writable(cache.getEntry(caches.GENERAL, 'sync') || [])

sync.subscribe(value => {
  cache.setEntry(caches.GENERAL, 'sync', value)
})

/**
 * The settings store keeps an object: anything else is ignored. A binding of a destroyed component (Svelte 4 calls it
 * with undefined) once emptied the settings, which broke every reader and would have been saved.
 * @param {import('simple-store-svelte').Writable<typeof defaults>} store
 * @returns {import('simple-store-svelte').Writable<typeof defaults>}
 */
function objectStore (store) {
  const set = (value) => {
    if (value && typeof value === 'object') store.set(value)
    else console.error('Settings: ignored a non-object value', value)
  }
  return {
    subscribe: store.subscribe,
    set,
    update: (fn) => set(fn(store.value)),
    get value () { return store.value },
    set value (value) { set(value) }
  }
}

/** @type {import('simple-store-svelte').Writable<typeof defaults>} */
export const settings = objectStore(writable({ ...defaults, ...scopedDefaults, ...storedSettings }))

settings.subscribe(value => {
  cache.setEntry(caches.GENERAL, 'settings', value)
})

function resetSettings () {
  storedSettings = { ...defaults }
  setDefaults()
  settings.value = { ...defaults, ...scopedDefaults, ...storedSettings }
}

/** @type {import('simple-store-svelte').Writable<typeof defaults>} */
export const profiles = writable(JSON.parse(localStorage.getItem('profiles')) || [])

profiles.subscribe(value => {
  localStorage.setItem('profiles', JSON.stringify(value))
})

export function isAuthorized () {
  return alToken || malToken
}

window.addEventListener('paste', ({ clipboardData }) => {
  if (clipboardData.items?.[0]) {
    if (clipboardData.items[0].type === 'text/plain' && clipboardData.items[0].kind === 'string') {
      clipboardData.items[0].getAsString(text => {
        if (text.includes('access_token=')) {
          let token = text.split('access_token=')?.[1]?.split('&token_type')?.[0]
          if (token) {
            if (token.endsWith('/')) token = token.slice(0, -1)
            handleToken(token)
          }
        } else if (text.includes('code=') && text.includes('&state')) {
          let code = text.split('code=')[1].split('&state')[0]
          let state = text.split('&state=')[1]
          if (code && state) {
            if (code.endsWith('/')) code = code.slice(0, -1)
            if (state.endsWith('/')) state = state.slice(0, -1)
            if (state.includes('%')) state = decodeURIComponent(state)

            code = code.replace(/(\r\n|\n|\r)/gm, '')
            state = state.replace(/(\r\n|\n|\r)/gm, '')
            handleMalToken(code, state)
          }
        } else {
          const anilistRegex = /(?:https?:\/\/)?anilist\.co\/anime\/(\d+)/
          const malRegex = /(?:https?:\/\/)?myanimelist\.net\/anime\/(\d+)/
          const anilistMatch = text.match(anilistRegex)
          const malMatch = text.match(malRegex)
          let protocol = text
          if (anilistMatch) {
            protocol = `tsumi://anime/${anilistMatch[1]}`
          } else if (malMatch) {
            protocol = `tsumi://malanime/${malMatch[1]}`
          }
          IPC.emit('handle-protocol', protocol)
        }
      })
    }
  }
})
IPC.on('altoken', handleToken)
async function handleToken (token) {
  const { anilistClient } = await import('./anilist.js')
  const viewer = await anilistClient.viewer({ token })
  if (!viewer.data?.Viewer) {
    toast.error('Failed to sign in with AniList. Please try again.', { description: JSON.stringify(viewer) })
    debug('Failed to sign in with AniList:', JSON.stringify(viewer))
    return
  }
  const { decodeTokenExpiry } = await import('./auth/token.js')
  // expires_in: the token's JWT exp (AniList tokens last about a year, see auth/expiry.js).
  await swapProfiles({ token, viewer, expires_in: decodeTokenExpiry(token) || undefined, reauth: false }, true)
}

IPC.on('maltoken', handleMalToken)
async function handleMalToken (code, state) {
  const { clientID, malClient } = await import('./myanimelist.js')
  if (!state || !code) {
    toast.error('Failed to sign in with MyAnimeList. Please try again.')
    debug('Failed to get the state and code from MyAnimeList.')
    return
  }
  const response = await fetch('https://myanimelist.net/v1/oauth2/token', {
    method: 'POST',
    headers: {
      'Content-Type': 'application/x-www-form-urlencoded'
    },
    body: new URLSearchParams({
      client_id: clientID,
      grant_type: 'authorization_code',
      code,
      code_verifier: sessionStorage.getItem(state)
    })
  })
  if (!response.ok) {
    toast.error('Failed to sign in with MyAnimeList. Please try again.', { description: JSON.stringify(response.status) })
    debug('Failed to get MyAnimeList User Token:', response.status)
    return
  }
  const oauth = await response.json()
  const viewer = await malClient.viewer(oauth.access_token)
  if (!viewer?.data?.Viewer?.id) {
    toast.error('Failed to sign in with MyAnimeList. Please try again.', { description: JSON.stringify(viewer) })
    debug('Failed to sign in with MyAnimeList:', JSON.stringify(viewer))
    return
  }
  await swapProfiles({ token: oauth.access_token, refresh: oauth.refresh_token, refresh_in: Math.floor((Date.now() + 14 * 24 * 60 * 60 * 1000) / 1000), reauth: false, viewer }, true)
}

export async function refreshMalToken (token) {
  const { clientID } = await import('./myanimelist.js')
  const currentProfile = malToken?.token === token
  const refresh = currentProfile ? malToken.refresh : profiles.value.find(profile => profile.token === token)?.refresh
  // Never the tokens themselves: the log can be exported and shared (Settings > App > Export Logs).
  debug(`Attempting to refresh the MyAnimeList authorization token of ${currentProfile ? 'the current profile' : 'another profile'}`)
  let response
  if (refresh && refresh.length > 0) {
    response = await fetch('https://myanimelist.net/v1/oauth2/token', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded'
      },
      body: new URLSearchParams({
        client_id: clientID,
        grant_type: 'refresh_token',
        refresh_token: refresh
      })
    })
  }
  // MyAnimeList is down or busy: the session is not over, the request is retried (limiter) or fails for this time.
  if (response && !response.ok && (response.status === 429 || response.status >= 500)) throw response
  if (!refresh || refresh.length <= 0 || !response?.ok) {
    const expiredProfile = currentProfile ? malToken : profiles.value.find(profile => profile.token === token)
    if (expiredProfile && !expiredProfile.reauth) {
      const { promptSession } = await import('./auth/expiry.js')
      promptSession(expiredProfile, 'expired') // "Your MyAnimeList session has expired": Log in again / Log out
    }
    debug(`Failed to refresh MyAnimeList User Token ${!refresh || refresh.length <= 0 ? 'as the refresh token could not be fetched!' : 'the refresh token has likely expired: ' + response?.status}`)
    if (currentProfile) {
      malToken.reauth = true
      localStorage.setItem('MALviewer', JSON.stringify(malToken))
    } else {
      profiles.update(profiles => profiles.map(profile => profile.token === token ? { ...profile, reauth: true } : profile))
    }
    return
  }
  const oauth = await response.json()
  const { malClient } = await import('./myanimelist.js')
  const previous = currentProfile ? malToken : profiles.value.find(profile => profile.token === token)
  const fetched = await malClient.viewer(oauth.access_token).catch(() => null)
  // A failed viewer request keeps the known viewer: its id identifies the profile (synced profiles, pending list
  // updates of sync/listqueue.js).
  const viewer = fetched?.data?.Viewer?.id ? fetched : (previous?.viewer || fetched)
  const refresh_in = Math.floor((Date.now() + 14 * 24 * 60 * 60 * 1000) / 1000)
  if (malToken?.token === token) {
    malToken = { viewer, token: oauth.access_token, refresh: oauth.refresh_token, refresh_in, reauth: false }
    localStorage.setItem('MALviewer', JSON.stringify(malToken))
  } else {
    profiles.update(profiles =>
      profiles.map(profile => {
        if (profile.token === token) {
          return { viewer, token: oauth.access_token, refresh: oauth.refresh_token, refresh_in, reauth: false }
        }
        return profile
      })
    )
  }
  debug('Successfully refreshed the MyAnimeList authorization token')
  return oauth
}

export async function swapProfiles (profile, newProfile) {
  const currentProfile = isAuthorized()
  if (!isAuthorized() && profile != null) await cache.abandon(profile.viewer.data.Viewer.id)

  if (profile == null && profiles.value.length > 0) {
    let firstProfile
    profiles.update(profiles => {
      firstProfile = profiles[0]
      setViewer(firstProfile)
      return profiles.slice(1)
    })
  } else if (profile != null) {
    if (profile?.viewer?.data?.Viewer?.id === currentProfile?.viewer?.data?.Viewer?.id && newProfile) {
      localStorage.setItem(alToken ? 'ALviewer' : 'MALviewer', JSON.stringify(profile))
    } else if (profiles.value.some(p => p.viewer?.data?.Viewer?.id === profile?.viewer?.data?.Viewer?.id && newProfile)) {
      profiles.update(profiles => profiles.map(p => p.viewer?.data?.Viewer?.id === profile?.viewer?.data?.Viewer?.id ? profile : p))
    } else {
      if (currentProfile) profiles.update(currentProfiles => [currentProfile, ...currentProfiles])
      setViewer(profile)
      profiles.update(profiles => profiles.filter(p => p.viewer?.data?.Viewer?.id !== profile.viewer?.data?.Viewer?.id))
    }
  } else {
    await cache.abandon('default')
    localStorage.removeItem(alToken ? 'ALviewer' : 'MALviewer')
    alToken = null
    malToken = null
  }
  location.reload()
}

function setViewer (profile) {
  localStorage.removeItem(alToken ? 'ALviewer' : 'MALviewer')
  if (profile?.viewer?.data?.Viewer?.avatar) {
    alToken = profile
    malToken = null
  } else {
    malToken = profile
    alToken = null
  }
  localStorage.setItem(profile.viewer?.data?.Viewer?.avatar ? 'ALviewer' : 'MALviewer', JSON.stringify(profile))
}
