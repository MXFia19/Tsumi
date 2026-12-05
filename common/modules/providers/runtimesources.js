// Sources of the provider runtime as text (webpack rule `?raw`, common/webpack.config.cjs): the sandbox evaluates
// them before the code of a Seanime / Nuvio extension (providerscript.js). The iOS app bundles the same files.
import cryptojs from './runtime/cryptojs.js?raw'
import providers from './runtime/providers.js?raw'
import sucrase from './runtime/sucrase.js?raw'
import striptypes from './runtime/striptypes.js?raw'

export const providerRuntime = { cryptojs, providers, sucrase, striptypes }
