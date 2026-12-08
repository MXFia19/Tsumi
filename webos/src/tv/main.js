// Entry of the TV interface (webpack.config.cjs puts it in place of common/main.js): the same start as the PC app, with
// TvApp.svelte as the root. The data, sign-in, extensions and player of common/ are used as they are.
import 'quartermoon/css/quartermoon-variables.css'
import '@fontsource-variable/nunito'
import { cacheReady } from '@/modules/cache.js'
import '@/css.css'
import '@/themes.css'
import '@/typography.css'

await cacheReady()
const { default: TvApp } = await import('./TvApp.svelte')
// eslint-disable-next-line no-new
new TvApp({ target: document.body })
