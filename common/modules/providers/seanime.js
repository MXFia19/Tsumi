import { settings } from '@/modules/settings.js'
import { pickStremioSubtitle } from '@/modules/extensionUtils.js'
import { abortError } from '@/modules/sandbox/sandbox.js'
import { scriptUrlCandidates, maskUrl } from '@/modules/sandbox/network.js'
import { providerRuntime } from './runtimesources.js'
import { providerScript, stripTypesScript, applyUserConfig, userPreferences } from './providerscript.js'
import {
  seanimeProblem, normalizeSeanimeManifest, seanimeMedia, seanimeQueries, seanimeYear, seanimeResults,
  seanimeEpisodes, seanimeStreams, applyStoreChanges, decodeProviderRef
} from './providerutils.js'

/*
 * Seanime online streaming providers (https://seanime.app/docs, "onlinestream-provider" extensions).
 *
 * The manifest carries the code (payload) or its address (payloadURI); TypeScript is turned into JavaScript once, at
 * load, by sucrase in the sandbox. Every call runs the provider in the module sandbox with the globals Seanime gives
 * it (runtime/providers.js __tsumiSeanimeCall): getSettings at load, then search / findEpisodes / findEpisodeServer
 * behind the three functions every Tsumi extension answers (searchResults, extractEpisodes, extractStreamUrl).
 * The extension's $store lives here between calls, for the session (Seanime keeps it in memory too).
 */

/**
 * @param {{ manifestUrl: string, manifest: any, getText: (url: string) => Promise<string>, run: Function }} options
 *   run(extension, script, functionName, args, { signal, timeout }) runs a script in the module sandbox.
 */
export async function loadSeanimeExtension ({ manifestUrl, manifest, getText, run }) {
  const problem = seanimeProblem(manifest)
  if (problem) throw new Error(problem)

  let code = typeof manifest.payload === 'string' && manifest.payload ? manifest.payload : null
  let scriptUrl = null
  if (!code) {
    const candidates = scriptUrlCandidates(manifest.payloadURI, manifestUrl)
    let lastError
    for (const candidate of candidates) {
      try {
        code = await getText(candidate)
        scriptUrl = candidate
        break
      } catch (error) {
        lastError = error
      }
    }
    if (code === null) throw new Error(`Failed to load the code from ${maskUrl(candidates[candidates.length - 1])}: ${lastError?.message}`)
  }

  const loaded = {
    manifest: normalizeSeanimeManifest(manifest),
    script: null,
    type: 'seanime',
    url: manifestUrl,
    scriptUrl,
    seanime: { id: manifest.id, code, userConfig: manifest.userConfig || null, settings: { episodeServers: [], supportsDub: false }, store: {} }
  }
  if (String(manifest.language).toLowerCase() === 'typescript') {
    try {
      const stripped = await run(loaded, stripTypesScript(providerRuntime), '__tsumiStripTypes', [code])
      if (typeof stripped?.code !== 'string') throw new Error('no code')
      loaded.seanime.code = stripped.code
    } catch (error) {
      throw new Error(`The TypeScript of this extension could not be read: ${error?.message || error}`)
    }
  }

  let answer
  try {
    answer = await callSeanime({ ...loaded, run }, 'settings', {})
  } catch (error) {
    throw new Error(`The extension failed to start: ${error?.message || error}`)
  }
  loaded.seanime.settings = {
    episodeServers: Array.isArray(answer?.episodeServers) ? answer.episodeServers.filter(name => typeof name === 'string' && name) : [],
    supportsDub: !!answer?.supportsDub
  }
  return loaded
}

// Last script built for each extension (the runtime + its code with the user's values): calls reuse it.
const scripts = new WeakMap()

function seanimeScript (ext, code) {
  const cached = scripts.get(ext.seanime)
  if (cached?.code === code) return cached.script
  const script = providerScript(providerRuntime, code)
  scripts.set(ext.seanime, { code, script })
  return script
}

/** One call of the provider (settings, search, episodes or server) through ext.run. Its $store changes are kept. */
async function callSeanime (ext, method, input, { signal } = {}) {
  // Tsumi has no form for the extension's preferences yet: their defaults (the same on iOS).
  const code = applyUserConfig(ext.seanime.code, ext.seanime.userConfig)
  const context = { preferences: userPreferences(ext.seanime.userConfig), store: ext.seanime.store }
  const answer = await ext.run(ext, seanimeScript(ext, code), '__tsumiSeanimeCall', [method, input, context], { signal })
  applyStoreChanges(ext.seanime.store, answer?.store)
  return answer?.value
}

async function searchResults (ext, title, media, signal) {
  const queries = seanimeQueries(media, title)
  if (!queries.length) return []
  const input = {
    media: seanimeMedia(media, title),
    dub: !!settings.value.preferDubs && !!ext.seanime.settings.supportsDub,
    year: seanimeYear(media)
  }
  const answers = await Promise.allSettled(queries.map(query => callSeanime(ext, 'search', { ...input, query }, { signal })))
  if (signal?.aborted) throw abortError()
  const lists = answers.filter(answer => answer.status === 'fulfilled').map(answer => answer.value)
  if (!lists.length) throw answers[0].reason
  return seanimeResults(lists, media?.coverImage?.extraLarge || media?.coverImage?.medium || '')
}

async function extractEpisodes (ext, href, signal) {
  const ref = decodeProviderRef('seanime', href)
  return seanimeEpisodes(await callSeanime(ext, 'episodes', { id: ref.id }, { signal }), ext.seanime.id)
}

async function extractStreamUrl (ext, href, signal) {
  const { episode } = decodeProviderRef('seanime', href)
  const servers = ext.seanime.settings.episodeServers.length ? ext.seanime.settings.episodeServers : ['default']
  // Every server at once: the streams keep the order of the extension's servers.
  const answers = await Promise.all(servers.map(name =>
    callSeanime(ext, 'server', { episode, server: name }, { signal }).then(server => ({ name, server }), error => ({ name, error: error?.message || String(error) }))
  ))
  if (signal?.aborted) throw abortError()
  const result = seanimeStreams(answers, list => pickStremioSubtitle(list, settings.value.subtitleLanguage))
  if (!result.streams.length) {
    const failed = answers.find(answer => answer.error)
    throw new Error(failed ? `No streams found (${failed.name}: ${failed.error})` : 'No streams found for this episode')
  }
  return result
}

/**
 * @param {any} ext loaded extension (+ key)
 * @param {string} functionName
 * @param {any[]} args
 * @param {{ signal?: AbortSignal, run: Function }} options
 */
export function callSeanimeFunction (ext, functionName, args, { signal, run }) {
  if (!ext?.seanime) throw new Error('Seanime extension not loaded')
  const bound = { ...ext, run }
  switch (functionName) {
    case 'searchResults': return searchResults(bound, args[0], args[1], signal)
    case 'extractEpisodes': return extractEpisodes(bound, args[0], signal)
    case 'extractStreamUrl': return extractStreamUrl(bound, args[0], signal)
    default: throw new Error(`Seanime extensions do not support ${functionName}`)
  }
}
