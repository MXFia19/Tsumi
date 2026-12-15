// What the TV screens show of a media (AniList media, or a TMDB title in the same shape: modules/tmdb.js).
import { anilistClient } from '@/modules/anilist.js'
import { formatMap } from '@/modules/anime/anime.js'

/** The title in the language of the settings (or the AniList account). */
export function title (media) {
  return (media && anilistClient.title(media)) || media?.title?.userPreferred || media?.title?.romaji || media?.title?.english || ''
}

/** The description as plain text. */
export function plain (text) {
  if (!text) return ''
  return String(text).replace(/<br\s*\/?>/gi, '\n').replace(/<[^>]+>/g, '').replace(/&quot;/g, '"').replace(/&#039;|&apos;/g, "'").replace(/&amp;/g, '&').replace(/\n{2,}/g, '\n').trim()
}

export function year (media) {
  return media?.seasonYear || media?.startDate?.year || null
}

/** "TV · 2026 · 12 episodes · 84%" */
export function facts (media) {
  if (!media) return ''
  const parts = []
  const format = formatMap[media.format] || media.format
  if (format) parts.push(format)
  if (year(media)) parts.push(year(media))
  if (media.format !== 'MOVIE' && media.episodes) parts.push(`${media.episodes} episode${media.episodes > 1 ? 's' : ''}`)
  if (media.format === 'MOVIE' && media.duration) parts.push(`${Math.floor(media.duration / 60) ? `${Math.floor(media.duration / 60)} h ` : ''}${media.duration % 60} min`)
  if (media.averageScore) parts.push(`${media.averageScore}%`)
  return parts.join(' · ')
}

/** The poster: the largest cover. */
export function poster (media) {
  return media?.coverImage?.extraLarge || media?.coverImage?.large || media?.coverImage?.medium || media?.bannerImage || ''
}

/** A wide picture: the banner, else the cover. */
export function backdrop (media) {
  return media?.bannerImage || media?.coverImage?.extraLarge || ''
}

/** The episode the Watch button plays: the one after the progress of the list entry. */
export function nextEpisode (media) {
  if (!media || media.format === 'MOVIE') return 1
  const entry = media.mediaListEntry
  if (!entry?.progress) return 1
  if (entry.status === 'COMPLETED') return 1
  const next = entry.progress + 1
  return media.episodes ? Math.min(next, media.episodes) : next
}

/** "Watch", "Watch episode 4", "Watch again" */
export function watchLabel (media) {
  if (!media) return 'Watch'
  const entry = media.mediaListEntry
  // A series of TMDB has its progress in the library of this TV, once started (modules/library).
  if (media.format === 'MOVIE' || (typeof media.id === 'string' && !entry?.progress)) return 'Watch'
  if (entry?.status === 'COMPLETED' && entry.progress) return 'Watch again'
  return `Watch episode ${nextEpisode(media)}`
}
