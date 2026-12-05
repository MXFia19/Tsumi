/*
 * TypeScript of a Seanime extension -> JavaScript, in the extension sandbox after runtime/sucrase.js (desktop:
 * common/modules/providers/seanime.js, iOS: Extensions/ProviderExtensions.swift). Seanime itself transpiles with
 * esbuild (loader ts, no module wrapper): sucrase removes the types the same way and leaves the rest as it is.
 */
// Answers { code } rather than a bare string: the iOS host JSON-parses string results.
async function __tsumiStripTypes (code) {
  return { code: Sucrase.transform(String(code), { transforms: ['typescript'], disableESTransforms: true }).code }
}
