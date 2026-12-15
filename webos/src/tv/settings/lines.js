// The settings of the TV interface, as lines that Settings.svelte draws: the settings of the PC app (routes/settings)
// that do something on a TV, by category, with the same effects as there. A category or a page under it (an extension,
// a section of the home page) is a view; `build(view, state, ui)` gives its lines.
//
// A line: { id, type, title, description?, value?, image?, danger?, ... } where type is
// - 'group': a heading; 'note': a text that is not focused;
// - 'toggle': `on`, `set(on)`;
// - 'choice': `options` ([value, label, detail?]), `current`, `set(value)` (a list to pick from);
// - 'multi': `options`, `current` (values on), `flip(value)` (a list where each choice turns on or off);
// - 'text': `keyboard` (the props of Keyboard.svelte);
// - 'action': `run()`, `confirm` (Confirm.svelte asks first), `back` (the view closes after it);
// - 'link': `view` (a page under this one).
//
// Not on the TV (no Electron main process, nothing to show them): the external player, downloads, logs, devtools,
// updates, exit action, DNS over HTTPS, ANGLE, Discord, the push-to-talk of Watch Together (the TV has no microphone),
// import / export through the clipboard, the subtitle fonts of the computer, CSS variables, and what only the PC
// interface shows (cards, sidebar, banner).
/* global TSUMI_WEBOS_VERSION */
import { User, Play, Captions, House, AppWindow, Bell, Users, Puzzle, LayoutDashboard } from 'lucide-svelte'
import { toast } from 'svelte-sonner'
import { settings } from '@/modules/settings.js'
import Helper from '@/modules/helper.js'
import { modal } from '@/modules/navigation.js'
import { cache } from '@/modules/cache.js'
import { setScale } from '@/modules/themes.js'
import { SPOILER_LEVELS, SPOILER_STATUSES } from '@/modules/spoilers.js'
import { HOLD_SPEEDS, holdSpeedLabel } from '@/modules/holdspeed.js'
import { genreList, tagList } from '@/modules/anime/anime.js'
import { tmdbGenreList } from '@/modules/tmdb.js'
import { uniqueSectionTitle, renameHomeSection, removeHomeSection } from '@/modules/homesections.js'
import { simklLink, simklCancel, simklUnlink, simklOpenSignIn } from '@/modules/sync/simkl.js'
import { mdblistStatus, mdblistConnect, mdblistCancel, mdblistUnlink } from '@/modules/sync/mdblist.js'
import { retryListUpdates, discardListUpdates } from '@/modules/sync/listqueue.js'
import { toggleMovieAlert } from '@/modules/moviealerts.js'
import { manager } from '@/modules/extension.js'
import { extensionKind, EXTENSION_KIND_LABELS } from '@/modules/extensionUtils.js'
import { maskUrl } from '@/modules/sandbox/network.js'
import { linksResults } from '@/modules/sora/moduleresult.js'
import { openOnPhone } from '../../main/links.js'

export const CATEGORIES = [
  { id: 'account', title: 'Account', icon: User },
  { id: 'playback', title: 'Playback', icon: Play },
  { id: 'subtitles', title: 'Subtitles', icon: Captions },
  { id: 'home', title: 'Home', icon: House },
  { id: 'interface', title: 'Interface', icon: AppWindow },
  { id: 'notifications', title: 'Notifications', icon: Bell },
  { id: 'w2g', title: 'Watch Together', icon: Users },
  { id: 'extensions', title: 'Extensions', icon: Puzzle },
  { id: 'app', title: 'App', icon: LayoutDashboard }
]

// ---- Lines

function put (key, value) {
  settings.update(current => ({ ...current, [key]: value }))
}

const group = (title) => ({ id: `group-${title}`, type: 'group', title })
const note = (id, title, description = '') => ({ id, type: 'note', title, description })

function labelOf (options, value) {
  return options.find(([option]) => option === value)?.[1] ?? (value == null || value === '' ? 'None' : String(value))
}

function toggle (s, key, title, description, extra = {}) {
  return { id: key, type: 'toggle', title, description, on: !!s[key], set: on => put(key, on), ...extra }
}

function choice (s, key, title, description, options, extra = {}) {
  const current = s[key]
  return { id: key, type: 'choice', title, description, options, current, value: labelOf(options, current), set: value => put(key, value), ...extra }
}

function flipped (list, value) {
  const values = Array.isArray(list) ? list.filter(Boolean) : []
  return values.includes(value) ? values.filter(other => other !== value) : [...values, value]
}

function summary (options, current, none = 'None') {
  const values = (Array.isArray(current) ? current : []).filter(Boolean)
  if (!values.length) return none
  return values.length <= 2 ? values.map(value => labelOf(options, value)).join(', ') : `${values.length} selected`
}

function multi (s, key, title, description, options, extra = {}) {
  const current = (Array.isArray(s[key]) ? s[key] : []).filter(Boolean)
  return { id: key, type: 'multi', title, description, options, current, value: summary(options, current), flip: value => put(key, flipped(settings.value[key], value)), ...extra }
}

const action = (id, title, description, run, extra = {}) => ({ id, type: 'action', title, description, run, ...extra })
const link = (id, title, description, view, extra = {}) => ({ id, type: 'link', title, description, view, ...extra })

/** The value set, among the choices when it is not one of them (set on PC, or before). */
function withCurrent (options, current, label) {
  if (current == null || options.some(([value]) => value === current)) return options
  return [...options, [current, label(current)]].sort((a, b) => Number(a[0]) - Number(b[0]))
}

const strings = list => list.map(value => [value, value])

// ---- Account

const LIST_STATUSES = [['CURRENT', 'Watching'], ['PLANNING', 'Planning'], ['PAUSED', 'Paused'], ['COMPLETED', 'Completed'], ['DROPPED', 'Dropped'], ['REPEATING', 'Rewatching'], ['NOTONLIST', 'Not on list']]

let retrying = false
async function retryPending () {
  if (retrying) return
  retrying = true
  try {
    const left = await retryListUpdates()
    if (left) toast.warning('List updates still pending', { description: `${left} ${left === 1 ? 'update' : 'updates'} could not be saved yet: Tsumi tries again later.` })
    else toast.success('List updates saved')
  } finally {
    retrying = false
  }
}

function account (s, state) {
  const viewer = Helper.getUser()
  const lines = [
    group('Profile'),
    action('profile', viewer ? `${viewer.name} · ${Helper.isAniAuth() ? 'AniList' : 'MyAnimeList'}` : 'Not logged in', viewer ? 'Switch account or log out' : 'Log in with AniList or MyAnimeList', () => modal.open(modal.PROFILE), { image: Helper.getUserAvatar() || null, avatar: true, chevron: true }),
    group('Your list'),
    toggle(s, 'playerAutocomplete', 'Update my list', 'Count an episode or a movie as watched on your list near its end.')
  ]
  if (s.playerAutocomplete) {
    const percents = withCurrent([50, 60, 70, 75, 80, 85, 90, 95, 100].map(value => [value, `${value} %`]), Number(s.playerAutocompleteThreshold), value => `${value} %`)
    lines.push(choice(s, 'playerAutocompleteThreshold', 'Watched from', 'How far into an episode it counts as watched.', percents, { current: Number(s.playerAutocompleteThreshold), value: `${Number(s.playerAutocompleteThreshold)} %` }))
  }
  lines.push(toggle(s, 'syncPlaybackPosition', 'Resume on another device', 'Keeps where you stopped in the note of the list entry (AniList) or its comments (MyAnimeList), to go on from there on another device.'))
  const pending = state.pending.length
  if (pending) {
    const error = [...state.pending].reverse().find(entry => entry.error && entry.error !== 'offline')?.error
    lines.push(action('pending-retry', `Send ${pending} list ${pending === 1 ? 'update' : 'updates'} again`, error ? `Last error: ${error}` : 'Progress not saved to your list yet: Tsumi also tries again by itself.', retryPending))
    lines.push(action('pending-discard', 'Discard these list updates', 'They will not be saved to your list.', () => discardListUpdates(), {
      danger: true,
      confirm: { title: 'Discard the list updates?', text: [`${pending} ${pending === 1 ? 'episode' : 'episodes'} watched will not be saved to your list.`], button: 'Discard', danger: true }
    }))
  }

  // Simkl (electron/src/main/simkl.js in the page, webos/src/main/sync.js): signs in with a code, on the phone.
  const simkl = state.simkl
  lines.push(group('Simkl'))
  if (!simkl.available) {
    lines.push(note('simkl-na', 'Simkl is not available in this build.'))
  } else if (simkl.state === 'linking') {
    lines.push(note('simkl-wait', simkl.code ? `Waiting for Simkl · code ${simkl.code}` : 'Asking Simkl for a code…', simkl.code ? 'Scan the QR code with your phone, or type the code on simkl.com/pin.' : ''))
    if (simkl.code) lines.push(action('simkl-open', 'Show the QR code again', '', simklOpenSignIn))
    lines.push(action('simkl-cancel', 'Cancel', '', simklCancel))
  } else if (simkl.state === 'connected') {
    lines.push(action('simkl-account', `Connected${simkl.user ? ` as ${simkl.user}` : ''}`, 'Disconnect Simkl', simklUnlink, {
      confirm: { title: 'Disconnect Simkl?', text: ['Tsumi will stop scrobbling to your Simkl account.'], button: 'Disconnect', danger: true }
    }))
    lines.push(toggle(s, 'simklLibrary', 'Sync my movies and series', 'My list and your Simkl lists stay together. Only what you change in Tsumi is sent.'))
    lines.push(toggle(s, 'simklScrobble', 'Scrobble to Simkl', 'Simkl shows what you are watching and marks it watched past 80 %.'))
    if (s.simklScrobble) lines.push(toggle(s, 'simklScrobbleAnime', 'Anime too', 'Also scrobble the anime, not only the shows and movies.'))
  } else {
    lines.push(action('simkl-connect', 'Connect Simkl', 'Scrobble the anime, shows and movies you watch. You sign in on your phone with a QR code.', simklLink, { chevron: true }))
  }
  if (simkl.error && simkl.available) lines.push(note('simkl-error', simkl.error))

  // MDBList: the API key of the user (its sign-in comes back through a tsumi:// link, which the TV cannot open).
  const mdblist = state.mdblist
  lines.push(group('MDBList'))
  if (!mdblist.available) {
    lines.push(note('mdblist-na', 'MDBList is not available in this build.'))
  } else if (mdblist.state === 'connected') {
    lines.push(action('mdblist-account', `Connected${mdblist.user ? ` as ${mdblist.user}` : ''}`, 'Disconnect MDBList', mdblistUnlink, {
      confirm: { title: 'Disconnect MDBList?', text: ['Tsumi will stop scrobbling to MDBList and forget your API key.'], button: 'Disconnect', danger: true }
    }))
    lines.push(toggle(s, 'mdblistLibrary', 'Sync my movies and series', 'My list and your MDBList history and watchlist stay together. Only what you change in Tsumi is sent.'))
    lines.push(toggle(s, 'mdblistScrobble', 'Scrobble to MDBList', 'MDBList marks the shows and movies watched past 80 % and keeps your progress.'))
    if (s.mdblistScrobble) lines.push(toggle(s, 'mdblistScrobbleAnime', 'Anime too', 'Also scrobble the anime, not only the shows and movies.'))
  } else if (mdblist.state === 'linking') {
    lines.push(note('mdblist-wait', 'Waiting for MDBList…'))
    lines.push(action('mdblist-cancel', 'Cancel', '', mdblistCancel))
  } else {
    lines.push({
      id: 'mdblist-key',
      type: 'text',
      title: 'Connect with your API key',
      description: 'MDBList > Preferences > API Access. The key stays on this TV.',
      chevron: true,
      keyboard: {
        title: 'MDBList API key',
        description: 'Type the API key of your MDBList account (mdblist.com > Preferences > API Access).',
        placeholder: 'API key',
        submit: async (text) => {
          const key = text.trim()
          if (!key) return 'Type the key first.'
          await mdblistConnect(key)
          const now = mdblistStatus.value
          if (now.state !== 'connected') return now.error || 'MDBList did not accept this key.'
          toast.success('MDBList connected')
        }
      }
    })
    lines.push(action('mdblist-get-key', 'Get your API key', 'Opens the page of your MDBList account on your phone, with a QR code.', () => openOnPhone('https://mdblist.com/preferences/#api'), { chevron: true }))
  }
  if (mdblist.error && mdblist.available && mdblist.state !== 'connected') lines.push(note('mdblist-error', mdblist.error))

  lines.push(note('trakt', 'Trakt is not available on the TV', 'It signs in through a link that only a computer or a phone can open.'))
  return lines
}

// ---- Playback, subtitles

function playback (s) {
  const seeks = withCurrent([2, 5, 10, 15, 20, 30, 60, 85, 90].map(value => [value, `${value} s`]), Number(s.playerSeek), value => `${value} s`)
  const lines = [
    group('Episodes'),
    toggle(s, 'preferDubs', 'Prefer dubbed episodes', 'Look for the dubbed version first. Continue Watching waits for the next dub once you have caught up.'),
    toggle(s, 'playerAutoplay', 'Play the next episode', 'Start the next episode when one ends.'),
    toggle(s, 'playerSkip', 'Skip openings and endings', 'Skip intros, recaps, credits and previews when their times are known.'),
    group('Player'),
    choice(s, 'playerSeek', 'Seek step', 'Seconds skipped forward or back at a time.', seeks, { current: Number(s.playerSeek), value: `${Number(s.playerSeek)} s` }),
    toggle(s, 'playerHoldSpeedUp', 'Hold to speed up', 'Hold play / pause, or the pointer on the video, to play faster until you let go.')
  ]
  if (s.playerHoldSpeedUp) {
    const speeds = withCurrent(HOLD_SPEEDS.map(speed => [speed, holdSpeedLabel(speed)]), Number(s.playerHoldSpeed), holdSpeedLabel)
    lines.push(choice(s, 'playerHoldSpeed', 'Speed while held', '', speeds, { current: Number(s.playerHoldSpeed), value: holdSpeedLabel(s.playerHoldSpeed) }))
  }
  lines.push(
    toggle(s, 'playerPause', 'Pause when leaving the app', 'Pause when another app comes in front, play again when you come back.'),
    toggle(s, 'playerDeband', 'Deband video', 'Smooths the bands of colour of dark scenes. Heavy for a TV: leave it off if playback stutters.')
  )
  return lines
}

const LANGUAGES = [
  ['', 'None'], ['eng', 'English'], ['jpn', 'Japanese'], ['chi', 'Chinese'], ['por', 'Portuguese'], ['spa', 'Spanish (Spain)'],
  ['lat', 'Spanish (Latin America)'], ['ger', 'German'], ['pol', 'Polish'], ['cze', 'Czech'], ['dan', 'Danish'], ['gre', 'Greek'],
  ['fin', 'Finnish'], ['fre', 'French'], ['hun', 'Hungarian'], ['ita', 'Italian'], ['kor', 'Korean'], ['dut', 'Dutch'], ['nor', 'Norwegian'],
  ['rum', 'Romanian'], ['rus', 'Russian'], ['slo', 'Slovak'], ['swe', 'Swedish'], ['ara', 'Arabic'], ['idn', 'Indonesian']
]

const RENDER_HEIGHTS = [['0', 'Full resolution'], ['1440', '1440p'], ['1080', '1080p'], ['720', '720p'], ['480', '480p']]

function subtitles (s) {
  return [
    group('Language'),
    choice(s, 'subtitleLanguage', 'Subtitles', 'Language picked when a video has several. It does not look for sources in this language.', LANGUAGES),
    toggle(s, 'onlineSubtitlesAuto', 'Online subtitles', 'Add subtitles found online in this language (English with None) when the video has none.'),
    group('Rendering'),
    toggle(s, 'disableSubtitleBlur', 'Fast subtitle rendering', 'No blur: sharper edges and less work for the TV. In rare cases a style looks different.'),
    choice(s, 'subtitleRenderHeight', 'Render subtitles at most at', 'Lower is lighter for the TV: the subtitles are scaled up to the screen.', RENDER_HEIGHTS, { current: String(s.subtitleRenderHeight ?? '0'), value: labelOf(RENDER_HEIGHTS, String(s.subtitleRenderHeight ?? '0')) })
  ]
}

// ---- Home: sections and their order, the user's own sections

const SORTS = [['TRENDING_DESC', 'Trending'], ['POPULARITY_DESC', 'Popularity'], ['TITLE_ROMAJI', 'Title'], ['SCORE_DESC', 'Score'], ['START_DATE_DESC', 'Release date']]
const FORMATS = [['TV', 'TV show'], ['MOVIE', 'Movie'], ['TV_SHORT', 'TV short'], ['SPECIAL', 'Special'], ['OVA', 'OVA'], ['ONA', 'ONA']]
const WESTERN_TYPES = [['Both', 'Shows and movies'], ['TV Shows', 'Shows'], ['Movies', 'Movies']]

/** Sorts of a home section (HomeSections.svelte): the user's lists have their own. */
function sortsOf (title) {
  const list = [...SORTS]
  if (/(Continue Watching|(?:Re)?watching List|Completed List|Paused List|Planning List|Dropped List|Watch Later)/i.test(title)) {
    if (/Completed List/i.test(title)) list.push(['FINISHED_ON_DESC', 'Completed date'])
    if (!/Planning List|Watch Later/i.test(title)) list.push(['STARTED_ON_DESC', 'Start date'])
    list.push(['UPDATED_TIME_DESC', 'Last updated'])
    if (!/(Completed|Planning) List|Watch Later/i.test(title)) list.push(['PROGRESS_DESC', 'Your progress'])
    if (/(Completed|Dropped) List/i.test(title)) list.push(['USER_SCORE_DESC', 'Your score'])
  }
  return list
}

const fixedSort = sort => typeof sort !== 'string' || sort.includes('N/A')
const fixedFormats = formats => !Array.isArray(formats) || formats.includes('N/A')

/** The entry of a section for settings.homeSections, as the list of all sections has it. */
function sectionEntry (title, sections) {
  const section = sections.find(other => other.title === title)
  return section ? [section.title, section.sort, section.format] : [title, 'TRENDING_DESC', []]
}

function setHomeSections (update) {
  settings.update(value => ({ ...value, homeSections: update(structuredClone(value.homeSections || [])) }))
}

function home (s) {
  const lines = [
    group('Rows'),
    link('home-sections', 'Sections and order', 'The rows of the home page, in their order.', { id: 'home-sections', label: 'Sections and order' }, { value: `${(s.homeSections || []).length} rows` }),
    link('anime-sections', 'Anime sections', 'Rows of your own, from AniList genres and tags.', { id: 'custom-sections', key: 'customSections', label: 'Anime sections' }, { value: String((s.customSections || []).length) }),
    link('western-sections', 'Western sections', 'Rows of your own, of shows and movies from TMDB genres.', { id: 'custom-sections', key: 'westernSections', label: 'Western sections' }, { value: String((s.westernSections || []).length) }),
    group('Content')
  ]
  if (Helper.isAuthorized()) lines.push(toggle(s, 'hideMyAnime', 'Hide my anime', 'Leave out of the general rows what you are watching, rewatching, have completed or dropped.'))
  lines.push(choice(s, 'adult', 'Adult content', 'Adult adds 18+ titles to the search. Hentai adds hentai too, with its own row and announcements.', [['none', 'None'], ['adult', 'Adult'], ['hentai', 'Hentai']]))
  return lines
}

function homeSections (s, state, ui) {
  const list = s.homeSections || []
  const lines = list.map(([title, sort, formats], index) => link(`hs-${title}`, title, [fixedSort(sort) ? '' : labelOf(sortsOf(title), sort), fixedFormats(formats) || !formats.length ? '' : summary(FORMATS, formats)].filter(Boolean).join(' · '), { id: 'home-section', section: title, label: title }, { value: `${index + 1}` }))
  const remaining = state.sections.filter(section => !section.hide && !list.some(([title]) => title === section.title))
  if (remaining.length) {
    lines.push({
      id: 'hs-add',
      type: 'choice',
      title: 'Add a section',
      description: 'It goes at the end of the home page.',
      options: remaining.map(section => [section.title, section.title]),
      current: null,
      value: `${remaining.length} more`,
      set: title => setHomeSections(sections => sections.some(([other]) => other === title) ? sections : [...sections, sectionEntry(title, state.sections)])
    })
  }
  if (!list.length) lines.unshift(note('hs-none', 'No rows on the home page.'))
  return lines
}

function homeSection (s, state, ui, view) {
  const list = s.homeSections || []
  const index = list.findIndex(([title]) => title === view.section)
  if (index === -1) return [note('hs-gone', 'This section is not on the home page any more.')]
  const [title, sort, formats] = list[index]
  const move = step => setHomeSections(sections => {
    const from = sections.findIndex(([other]) => other === title)
    const to = from + step
    if (from === -1 || to < 0 || to >= sections.length) return sections
    const [item] = sections.splice(from, 1)
    sections.splice(to, 0, item)
    return sections
  })
  const lines = [
    note('hs-place', `Row ${index + 1} of ${list.length}`),
    action('hs-up', 'Move up', index === 0 ? 'It is the first row.' : '', () => move(-1), { dim: index === 0 }),
    action('hs-down', 'Move down', index === list.length - 1 ? 'It is the last row.' : '', () => move(1), { dim: index === list.length - 1 })
  ]
  if (!fixedSort(sort)) {
    lines.push({ id: 'hs-sort', type: 'choice', title: 'Sort by', description: '', options: sortsOf(title), current: sort, value: labelOf(sortsOf(title), sort), set: value => setHomeSections(sections => sections.map(entry => entry[0] === title ? [entry[0], value, entry[2]] : entry)) })
  }
  if (!fixedFormats(formats)) {
    lines.push({ id: 'hs-formats', type: 'multi', title: 'Formats', description: 'Only these formats (none: all of them).', options: FORMATS, current: formats, value: summary(FORMATS, formats, 'All'), flip: value => setHomeSections(sections => sections.map(entry => entry[0] === title ? [entry[0], entry[1], flipped(entry[2], value)] : entry)) })
  }
  lines.push(action('hs-remove', 'Remove from the home page', '', () => setHomeSections(sections => sections.filter(([other]) => other !== title)), {
    danger: true,
    back: true,
    confirm: { title: `Remove “${title}”?`, text: ['The row leaves the home page. You can add it again from Sections and order.'], button: 'Remove', danger: true }
  }))
  return lines
}

/** Every section title, but `except`: two sections with one title collide on the home page (InterfaceTab.svelte). */
function takenTitles (s, sections, except) {
  const titles = [...sections.map(({ title }) => title), ...(s.customSections || []).map(([title]) => title), ...(s.westernSections || []).map(([title]) => title)]
  return titles.filter(title => title !== except)
}

function setCustom (key, index, update) {
  settings.update(value => {
    const list = structuredClone(value[key] || [])
    if (!list[index]) return value
    list[index] = update(list[index])
    return { ...value, [key]: list }
  })
}

function customSections (s, state, ui, view) {
  const key = view.key
  const western = key === 'westernSections'
  const list = s[key] || []
  const lines = list.map(([title, genres, third], index) => link(`cs-${index}`, title, western
    ? [summary(strings(tmdbGenreList), genres, 'All genres'), labelOf(WESTERN_TYPES, third)].join(' · ')
    : [summary(strings(genreList), genres, ''), summary(strings(tagList), third, '')].filter(Boolean).join(' · ') || 'Every anime', { id: 'custom-section', key, index, label: title }, { value: (s.homeSections || []).some(([other]) => other === title) ? 'On home' : '' }))
  lines.push({
    id: 'cs-new',
    type: 'text',
    title: 'New section',
    description: western ? 'Then pick its genres and whether it shows shows, movies or both.' : 'Then pick its genres and tags.',
    chevron: true,
    keyboard: {
      title: 'Name of the section',
      placeholder: western ? 'Western - Crime dramas' : 'Anime - Romance',
      submit: (text) => {
        const name = text.trim()
        if (!name) return 'Type a name first.'
        const current = settings.value
        const title = uniqueSectionTitle(name, takenTitles(current, state.sections))
        const entry = western ? [title, [], 'Both'] : [title, [], [], [], []]
        settings.update(value => ({ ...value, [key]: [...(value[key] || []), entry], homeSections: [...(value.homeSections || []), [title, 'TRENDING_DESC', []]] }))
        ui.open({ id: 'custom-section', key, index: (current[key] || []).length, label: title }, 'cs-new')
      }
    }
  })
  return lines
}

function customSection (s, state, ui, view) {
  const { key, index } = view
  const western = key === 'westernSections'
  const entry = (s[key] || [])[index]
  if (!entry) return [note('cs-gone', 'This section was deleted.')]
  const [title, genres, third] = entry
  const onHome = (s.homeSections || []).some(([other]) => other === title)
  const lines = [
    {
      id: 'cs-name',
      type: 'text',
      title: 'Name',
      value: title,
      keyboard: {
        title: 'Name of the section',
        initial: title,
        submit: (text) => {
          const name = text.trim()
          if (!name) return 'Type a name first.'
          const to = uniqueSectionTitle(name, takenTitles(settings.value, state.sections, title), title)
          if (to === title) return
          settings.update(value => {
            const list = structuredClone(value[key] || [])
            if (!list[index]) return value
            list[index][0] = to
            return { ...value, [key]: list, homeSections: renameHomeSection(value.homeSections, title, to) }
          })
        }
      }
    },
    {
      id: 'cs-home',
      type: 'toggle',
      title: 'Show on the home page',
      description: 'At the end of the rows: Sections and order moves it.',
      on: onHome,
      set: on => setHomeSections(sections => on ? (sections.some(([other]) => other === title) ? sections : [...sections, sectionEntry(title, state.sections)]) : sections.filter(([other]) => other !== title))
    },
    {
      id: 'cs-genres',
      type: 'multi',
      title: 'Genres',
      description: western ? 'TMDB genres: titles with all of them.' : 'AniList genres: anime with all of them.',
      options: strings(western ? tmdbGenreList : genreList),
      current: genres || [],
      value: summary(strings(western ? tmdbGenreList : genreList), genres, 'All'),
      flip: value => setCustom(key, index, item => { item[1] = flipped(item[1], value); return item })
    }
  ]
  if (western) {
    lines.push({ id: 'cs-type', type: 'choice', title: 'Shows', options: WESTERN_TYPES, current: third, value: labelOf(WESTERN_TYPES, third), set: value => setCustom(key, index, item => { item[2] = value; return item }) })
  } else {
    lines.push({ id: 'cs-tags', type: 'multi', title: 'Tags', description: 'AniList tags: anime with all of them.', options: strings(tagList), current: third || [], value: summary(strings(tagList), third, 'None'), flip: value => setCustom(key, index, item => { item[2] = flipped(item[2], value); return item }) })
  }
  lines.push(action('cs-delete', 'Delete this section', '', () => {
    settings.update(value => {
      const list = structuredClone(value[key] || [])
      if (list[index]?.[0] !== title) return value
      list.splice(index, 1)
      const next = { ...value, [key]: list }
      // Off the home page, unless another section has this title.
      if (![...(next.customSections || []), ...(next.westernSections || [])].some(([other]) => other === title)) next.homeSections = removeHomeSection(next.homeSections, title)
      return next
    })
  }, {
    danger: true,
    back: true,
    confirm: { title: `Delete “${title}”?`, text: ['The section is deleted, and its row leaves the home page.'], button: 'Delete', danger: true }
  }))
  return lines
}

// ---- Interface, notifications

const SCALES = [0.8, 0.9, 1, 1.1, 1.2]
const SPOILER_DETAILS = {
  off: 'Everything shows.',
  minimal: 'Hides the pictures of the episodes you have not watched.',
  moderate: 'Also their descriptions, the reviews and spoiler tags.',
  strict: 'Also their titles, the synopsis and the score.',
  hermit: 'Also the length of the episodes.'
}

function interfaceLines (s) {
  const scales = withCurrent(SCALES.map(value => [value, `${Math.round(value * 100)} %`]), Number(s.uiScale), value => `${Math.round(value * 100)} %`)
  const lines = [
    group('Display'),
    choice(s, 'uiScale', 'Interface size', 'Size of the text and of everything on the screen.', scales, { current: Number(s.uiScale), value: `${Math.round(Number(s.uiScale) * 100)} %`, set: value => { put('uiScale', value); setScale() } })
  ]
  if (!Helper.isAniAuth()) lines.push(choice(s, 'titleLang', 'Titles in', 'Language of the titles of the anime.', [['english', 'English'], ['romaji', 'Japanese (romaji)']]))
  lines.push(
    group('Spoilers'),
    choice(s, 'spoilers', 'Spoiler protection', 'Hides what comes after your progress, for the titles with the statuses below. Each level adds to the one before.', SPOILER_LEVELS.map(([label, value]) => [value, label, SPOILER_DETAILS[value]]))
  )
  if (s.spoilers && s.spoilers !== 'off') lines.push(multi(s, 'spoilerStatus', 'Protected titles', 'Titles with one of these list statuses. Add Planning or Not on list to protect the next seasons too.', SPOILER_STATUSES.map(([label, value]) => [value, label])))
  return lines
}

const ANNOUNCES = [['all', 'All'], ['following', 'Following'], ['none', 'None']]

function notifications (s, state) {
  const lines = [group('Episodes')]
  if (Helper.isAniAuth()) lines.push(choice(s, 'aniNotify', 'AniList notifications', 'Episodes aired and new titles you follow. Limited: only the titles on your list that you watch or plan.', [['all', 'All'], ['limited', 'Limited'], ['none', 'None']]))
  lines.push(multi(s, 'releasesNotify', 'New episodes', 'A notification when a new episode of a title with one of these list statuses comes out.', LIST_STATUSES), group('Announcements'))
  for (const [type, label] of [['Sub', 'Subbed anime'], ['Dub', 'Dubbed anime'], ['Hentai', 'Hentai'], ['Western', 'Shows and movies']]) {
    if (type === 'Hentai' && s.adult !== 'hentai') continue
    const key = `${type.toLowerCase()}Announce`
    lines.push(choice(s, key, label, 'When an airing date is confirmed: all of them, the sequels of what you follow, or none.', ANNOUNCES, { current: s[key] || 'none', value: labelOf(ANNOUNCES, s[key] || 'none') }))
  }
  lines.push(group('Movies'), link('movie-alerts', 'Movie release alerts', 'Movies you are told about when they come out in theaters, then on digital. The bell of a movie turns one on.', { id: 'movie-alerts', label: 'Movie release alerts' }, { value: String(state.alerts.length) }))
  return lines
}

function movieAlerts (s, state) {
  if (!state.alerts.length) return [note('alerts-none', 'No movie alerts.', 'The bell on the page of a movie turns one on.')]
  return state.alerts.map(alert => action(`alert-${alert.idTmdb}`, alert.title || alert.media?.title?.userPreferred || 'Movie', 'OK removes the alert.', () => {
    toggleMovieAlert({ ...(alert.media || {}), id: alert.id, idTmdb: alert.idTmdb, isTmdb: true, format: 'MOVIE' })
  }, {
    confirm: { title: 'Remove this alert?', text: [`You will not be told when ${alert.title || 'this movie'} comes out.`], button: 'Remove', danger: true }
  }))
}

// ---- Extensions

function extensionName (key, config) {
  return config?.manifest?.sourceName || key
}

function extensionFacts (config) {
  const manifest = config?.manifest || {}
  return [EXTENSION_KIND_LABELS[extensionKind(manifest)], manifest.version && `v${manifest.version}`, manifest.language].filter(Boolean).join(' · ')
}

/** Installs a previewed extension, once the user saw what it is (the install dialog of ExtensionTab.svelte). */
function confirmInstall (preview, ui) {
  const { loaded } = preview
  const kind = loaded.type || 'sora'
  const manifest = loaded.manifest || {}
  ui.confirm({
    title: preview.existingKey ? `Update ${manifest.sourceName || 'this extension'}?` : `Install ${manifest.sourceName || 'this extension'}?`,
    text: [
      'Extensions run apart from the app and cannot reach your home network, but they see what you search and play: add only sources you trust.',
      preview.existingKey ? `Already installed${preview.installedVersion ? ` (${preview.installedVersion})` : ''}: it is updated in place, with your choices.` : '',
      preview.insecureScript ? 'Its script is downloaded without encryption (http): it could be altered on the way.' : ''
    ],
    details: [
      ['Kind', EXTENSION_KIND_LABELS[kind]],
      ...(manifest.version ? [['Version', String(manifest.version)]] : []),
      ...(manifest.language ? [['Language', String(manifest.language)]] : []),
      ['Sites', preview.domains.length ? preview.domains.join(', ') : 'Not known in advance']
    ],
    button: preview.existingKey ? 'Update' : 'Install',
    onConfirm: () => {
      try {
        manager.installExtension(preview)
        toast.success(preview.existingKey ? 'Extension updated' : 'Extension installed', { description: manifest.sourceName || '' })
      } catch (error) {
        toast.error('Could not install the extension', { description: error?.message || String(error) })
      }
    }
  })
}

function extensions (s, state, ui) {
  const installed = Object.entries(s.extensions || {})
  const lines = [
    {
      id: 'ext-add',
      type: 'text',
      title: 'Add an extension',
      description: 'The address of a Sora, Stremio, Seanime or Nuvio manifest.',
      chevron: true,
      keyboard: {
        title: 'Add an extension',
        description: 'Address of a Sora, Stremio, Seanime or Nuvio manifest.',
        placeholder: 'https://…',
        layout: 'url',
        submit: async (text) => {
          const url = text.trim()
          if (!url) return 'Type the address first.'
          let preview
          try {
            preview = await manager.previewExtension(url)
          } catch (error) {
            return error?.message || 'Could not load this extension.'
          }
          confirmInstall(preview, ui)
        }
      }
    }
  ]
  if (!installed.length) {
    lines.push(note('ext-none', 'No extensions yet.', 'They find the episodes to play: add one with its address.'))
    return lines
  }
  const options = [['', 'None', 'The list of extensions opens when you play.'], ...installed.map(([key, config]) => [key, extensionName(key, config), extensionFacts(config)])]
  lines.push(
    { id: 'ext-default', type: 'choice', title: 'Default extension', description: 'Used when you play: Tsumi picks the best match and starts, without the list.', options, current: s.defaultExtension || '', value: s.defaultExtension && s.extensions?.[s.defaultExtension] ? extensionName(s.defaultExtension, s.extensions[s.defaultExtension]) : 'None', set: key => key ? manager.setDefault(key) : manager.unsetDefault() },
    group('Installed')
  )
  const sorted = installed.sort(([a], [b]) => (b === s.defaultExtension) - (a === s.defaultExtension) || (b === s.starredExtension) - (a === s.starredExtension))
  for (const [key, config] of sorted) {
    const status = manager.getStatus(key)
    const marks = [key === s.defaultExtension && 'Default', key === s.starredExtension && 'Starred', !config.enabled && 'Off', status?.state === 'loading' && 'Loading…', status?.state === 'error' && 'Error'].filter(Boolean)
    lines.push(link(`ext-${key}`, extensionName(key, config), extensionFacts(config), { id: 'extension', key, label: extensionName(key, config) }, { image: config.manifest?.iconUrl || null, value: marks.join(' · '), danger: status?.state === 'error' }))
  }
  return lines
}

function extension (s, state, ui, view) {
  const { key } = view
  const config = s.extensions?.[key]
  if (!config) return [note('ext-gone', 'This extension was removed.')]
  const status = manager.getStatus(key)
  const kind = extensionKind(config.manifest)
  const lines = []
  if (status?.state === 'error') {
    lines.push(note('ext-error', 'Could not load it', status.error || ''), action('ext-retry', 'Try again', '', () => manager.retry(key)))
  } else if (status?.state === 'loading') {
    lines.push(note('ext-loading', 'Loading…'))
  } else if (status?.updatedFrom) {
    lines.push(note('ext-updated', `Updated from ${status.updatedFrom}`))
  }
  lines.push(
    { id: 'ext-enabled', type: 'toggle', title: 'On', description: config.enabled ? '' : 'Off: playback does not use it.', on: !!config.enabled, set: on => manager.toggleExtension(key, on) },
    { id: 'ext-is-default', type: 'toggle', title: 'Default extension', description: 'Used when you play, without the list of extensions.', on: s.defaultExtension === key, set: on => on ? manager.setDefault(key) : manager.unsetDefault() },
    { id: 'ext-star', type: 'toggle', title: 'Starred', description: 'Always at the top of the search results.', on: s.starredExtension === key, set: on => on ? manager.setStar(key) : manager.unsetStar() }
  )
  if (kind === 'sora') {
    lines.push({ id: 'ext-link', type: 'toggle', title: 'Link results to AniList / TMDB', description: 'Off: its search results open as the module gives them.', on: linksResults(config), set: on => manager.setLinkResults(key, on) })
  } else if (kind === 'nuvio') {
    const scrapers = Array.isArray(config.manifest?.nuvioScrapers) ? config.manifest.nuvioScrapers : []
    const disabled = new Set(Array.isArray(config.disabledScrapers) ? config.disabledScrapers : [])
    lines.push(link('ext-providers', 'Providers', 'The sites of this repository used for playback.', { id: 'providers', key, label: 'Providers' }, { value: `${scrapers.filter(scraper => !disabled.has(scraper.id)).length} of ${scrapers.length} on` }))
  }
  lines.push(
    note('ext-address', `Address: ${maskUrl(config.url)}`, extensionFacts(config)),
    action('ext-remove', 'Remove this extension', '', () => {
      if (settings.value.defaultExtension === key) manager.unsetDefault()
      if (settings.value.starredExtension === key) manager.unsetStar()
      manager.removeExtension(key)
    }, {
      danger: true,
      back: true,
      confirm: { title: `Remove ${extensionName(key, config)}?`, text: ['You can add it again with its address.'], button: 'Remove', danger: true }
    })
  )
  return lines
}

function providers (s, state, ui, view) {
  const { key } = view
  const config = s.extensions?.[key]
  const scrapers = Array.isArray(config?.manifest?.nuvioScrapers) ? config.manifest.nuvioScrapers : []
  if (!scrapers.length) return [note('pv-none', 'This repository has no providers.')]
  const disabled = new Set(Array.isArray(config.disabledScrapers) ? config.disabledScrapers : [])
  const ids = scrapers.map(scraper => scraper.id)
  const types = scraper => (scraper.supportedTypes || []).map(type => type === 'movie' ? 'Movies' : 'Shows').filter((type, index, list) => list.indexOf(type) === index).join(', ')
  return [
    action('pv-all-on', 'Turn them all on', '', () => manager.setScrapersEnabled(key, ids, true)),
    action('pv-all-off', 'Turn them all off', '', () => manager.setScrapersEnabled(key, ids, false)),
    group('Providers'),
    ...scrapers.map(scraper => ({
      id: `pv-${scraper.id}`,
      type: 'toggle',
      title: scraper.name || scraper.id,
      description: [types(scraper), scraper.contentLanguage?.length ? scraper.contentLanguage.join(', ') : ''].filter(Boolean).join(' · '),
      on: !disabled.has(scraper.id),
      set: on => manager.setScraperEnabled(key, scraper.id, on)
    }))
  ]
}

// ---- App

function reset (id, title, description, run, question) {
  return action(id, title, description, run, { danger: true, confirm: { title: `${title}?`, text: [question], button: 'Reset', danger: true } })
}

function app (s) {
  return [
    group('Data'),
    choice(s, 'queryComplexity', 'AniList queries', 'Complex: slower to load, but less likely to hit the AniList rate limit. Simple: split in smaller queries, made when needed.', [['Complex', 'Complex (slower)'], ['Simple', 'Simple (faster)']]),
    choice(s, 'toasts', 'Messages shown', 'Fewer messages can help when a service is down.', [['All', 'All'], ['Warnings / Successes', 'Warnings and successes'], ['Errors', 'Errors only'], ['None', 'None']]),
    group('Reset'),
    reset('reset-notifications', 'Reset notifications', 'Notifications seen before can show again; movie alerts are turned off.', () => cache.resetNotifications(), 'The notifications kept by the app are deleted, and the movie alerts turned off.'),
    reset('reset-history', 'Reset history', 'Local episode progress, subtitle choices and volume boost.', () => cache.resetHistory(), 'Your local episode progress, subtitle choices and volume boost are deleted. Your AniList or MyAnimeList list does not change.'),
    reset('reset-caches', 'Reset caches', 'Everything kept to load faster. The app starts again.', () => cache.resetCaches(), 'Everything the app keeps to load faster is deleted, then the app starts again.'),
    reset('reset-settings', 'Reset settings', 'Every setting back to its default. The app starts again.', () => cache.resetSettings(), 'Every setting goes back to its default (your accounts and extensions too), then the app starts again.'),
    note('version', `Tsumi ${TSUMI_WEBOS_VERSION} for LG TV`)
  ]
}

// ---- Watch Together (routes/settings/tabs/SocialTab.svelte; the lobby itself is on the Watch Together page)

function w2g (s) {
  return [
    group('Sync'),
    toggle(s, 'w2gAutoSync', 'Auto-sync', 'In a lobby, jumps to the host’s position when your video drifts more than 2 seconds away while you both play the same episode. At most once every 10 seconds, and nobody else is told.'),
    group('Voice chat'),
    toggle(s, 'w2gVoiceDucking', 'Lower the video while someone speaks', 'Plays the video at 30% of its volume while another member talks.'),
    // SocialTab.svelte w2gRelay (PROTOCOL.md v2.8 stream links; the v2.7 video relay is desktop only).
    group('Website'),
    toggle(s, 'w2gRelay', 'Share my episode with the website', 'Members who joined your lobby from the website, without the app, get the link of the episode you play, and their browser plays it when it can. Links opened with something of yours (torrents, downloads, an addon or debrid key, a cookie) are never given.'),
    group('Your name'),
    {
      id: 'w2gDisplayName',
      type: 'text',
      title: 'Name in the lobby',
      description: 'Shown to the others while you are not signed in (signed in, they see the name of your account).',
      value: s.w2gDisplayName || 'Not set',
      keyboard: {
        title: 'Your name in the lobby',
        initial: s.w2gDisplayName || '',
        placeholder: 'Your name',
        maxLength: 32,
        submit: (text) => put('w2gDisplayName', text.trim().slice(0, 32))
      }
    },
    group('TURN server'),
    note('w2g-turn', 'An optional relay, when members cannot connect directly (mobile networks, strict firewalls). Leave it empty to connect directly. Used from the next lobby.'),
    {
      id: 'w2gTurnUrl',
      type: 'text',
      title: 'Address',
      value: s.w2gTurnUrl || 'None',
      keyboard: {
        title: 'Address of the TURN server',
        description: 'A turn: or turns: address. Several are separated by spaces.',
        initial: s.w2gTurnUrl || '',
        placeholder: 'turn:example.com:3478',
        layout: 'url',
        submit: (text) => {
          const value = text.trim()
          if (value && !value.split(/[\s,]+/).every(url => /^turns?:\S+$/i.test(url))) return 'A TURN address starts with turn: or turns:'
          put('w2gTurnUrl', value)
        }
      }
    },
    {
      id: 'w2gTurnUsername',
      type: 'text',
      title: 'Username',
      value: s.w2gTurnUsername || 'None',
      keyboard: { title: 'Username of the TURN server', initial: s.w2gTurnUsername || '', placeholder: 'Username', submit: (text) => put('w2gTurnUsername', text.trim()) }
    },
    {
      id: 'w2gTurnCredential',
      type: 'text',
      title: 'Credential',
      description: 'Kept on this TV only.',
      value: s.w2gTurnCredential ? 'Set' : 'None',
      keyboard: { title: 'Credential of the TURN server', placeholder: 'Credential', submit: (text) => put('w2gTurnCredential', text) }
    }
  ]
}

const BUILDERS = {
  account,
  playback,
  subtitles,
  home,
  interface: interfaceLines,
  notifications,
  w2g,
  extensions,
  app,
  'home-sections': homeSections,
  'home-section': homeSection,
  'custom-sections': customSections,
  'custom-section': customSection,
  'movie-alerts': movieAlerts,
  extension,
  providers
}

/**
 * The lines of a view.
 * @param {{ id: string, [key: string]: any }} view a category, or a page under one
 * @param {{ settings: any, simkl: any, mdblist: any, pending: any[], alerts: any[], sections: any[] }} state
 * @param {{ open: (view: object, from?: string) => void, confirm: (options: object) => void }} ui
 */
export function build (view, state, ui) {
  const builder = BUILDERS[view?.id]
  return builder ? builder(state.settings, state, ui, view) : []
}
