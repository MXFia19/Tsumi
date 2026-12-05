// Script of a Seanime / Nuvio provider call, the same text as the iOS app builds (Extensions/ProviderExtensions.swift
// ProviderRuntime): runtime/cryptojs.js, runtime/providers.js, then the provider code in its own function, which the
// entry function (__tsumiSeanimeCall / __tsumiNuvioCall) runs once the globals the provider expects are in place.
// Pure (the sources are passed in), unit tested by providers.test.mjs.

/**
 * @param {{ cryptojs: string, providers: string }} runtime sources of runtime/cryptojs.js and runtime/providers.js
 * @param {string} code provider JavaScript (Seanime TypeScript already stripped)
 */
export function providerScript (runtime, code) {
  return runtime.cryptojs + '\n' + runtime.providers + '\n' +
    'function __tsumiProviderCode () {\n' + String(code) + '\n' +
    ";return { Provider: typeof Provider === 'undefined' ? undefined : Provider, getStreams: typeof getStreams === 'undefined' ? undefined : getStreams };\n}\n"
}

/** Script that turns Seanime TypeScript into JavaScript (__tsumiStripTypes). */
export function stripTypesScript (runtime) {
  return runtime.sucrase + '\n' + runtime.striptypes + '\n'
}

/**
 * Seanime manifests set user preferences with {{field}} placeholders in the code: replaced by the saved value, else
 * the field's default; a field with neither keeps its placeholder (as Seanime does).
 * @param {string} code
 * @param {{ fields?: { name: string, default?: string }[] } | null | undefined} userConfig
 * @param {Record<string, string>} [values]
 */
export function applyUserConfig (code, userConfig, values = {}) {
  const fields = Array.isArray(userConfig?.fields) ? userConfig.fields : []
  let out = String(code)
  for (const field of fields) {
    if (!field?.name || !/^[\w-]+$/.test(field.name)) continue
    const value = values[field.name] ?? field.default
    if (value === undefined || value === null) continue
    out = out.split(`{{${field.name}}}`).join(String(value))
  }
  return out
}

/** Preferences $getUserPreference reads: saved values, else non-empty defaults. */
export function userPreferences (userConfig, values = {}) {
  const out = {}
  for (const field of Array.isArray(userConfig?.fields) ? userConfig.fields : []) {
    if (!field?.name) continue
    const value = values[field.name] ?? field.default
    if (value !== undefined && value !== null && value !== '') out[field.name] = String(value)
  }
  return out
}
