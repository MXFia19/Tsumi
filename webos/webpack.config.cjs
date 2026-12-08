// LG webOS TV build (webOS 6 or newer, see README.md): the app of common/ as a webOS web app (build/app), and the JS
// service that does on the TV what the Electron main process does for the network (build/service, service/service.js).
// Both go through Babel: the TV engines are old (webOS 6: Chromium 79 and Node 8.12, webOS 23: Chromium 94 and Node 12).
const { join, resolve } = require('path')
const { readFileSync } = require('fs')
const webpack = require('webpack')
const { merge } = require('webpack-merge')
const CopyWebpackPlugin = require('copy-webpack-plugin')
const commonConfig = require('../common/webpack.config.cjs')

const mode = process.env.NODE_ENV?.trim() || 'development'
const appInfo = JSON.parse(readFileSync(join(__dirname, 'appinfo.json'), 'utf8'))
// Same version as the PC app; webOS only takes x.y.z.
const version = require('../electron/package.json').version.replace(/[^0-9.].*$/, '')
const serviceId = `${appInfo.id}.service`

// Babel is not a dependency of the workspace yet: it is found in node_modules as usual, or in the folder
// TSUMI_WEBOS_BABEL points at (one that holds @babel/core, @babel/preset-env and babel-loader in its node_modules).
const babelPaths = [__dirname, process.env.TSUMI_WEBOS_BABEL].filter(Boolean)
const babelModule = name => require.resolve(name, { paths: babelPaths })

function babelRule (test, targets, extra = {}) {
  return {
    test,
    // After svelte-loader for .svelte files ("post": runs on its output).
    enforce: 'post',
    // `?raw` files are handed as text to the extension sandbox (modules/providers/runtimesources.js).
    resourceQuery: { not: [/raw/] },
    use: {
      loader: babelModule('babel-loader'),
      options: {
        babelrc: false,
        configFile: false,
        cacheDirectory: true,
        sourceType: 'unambiguous',
        presets: [[babelModule('@babel/preset-env'), { targets, bugfixes: true, modules: false }]]
      }
    },
    ...extra
  }
}

const alias = {
  '@/modules/support.js': join(__dirname, 'src', 'main', 'support.js'),
  '@': resolve(__dirname, '..', 'common')
}

// Simkl and MDBList (src/main/sync.js) are the classes of the PC main process: what they import from Electron and Node
// is replaced by the TV pieces of src/main/shims.
const pcMain = resolve(__dirname, '..', 'electron', 'src', 'main').toLowerCase()
const shims = { electron: 'electron.js', 'node:path': 'path.js', 'node:crypto': 'crypto.js', './secretFile.js': 'secretFile.js' }
const pcMainShims = new webpack.NormalModuleReplacementPlugin(/^(electron|node:path|node:crypto|\.\/secretFile\.js)$/, resource => {
  if (resource.context?.toLowerCase().startsWith(pcMain)) resource.request = join(__dirname, 'src', 'main', 'shims', shims[resource.request])
})

/** @type {import('webpack').Configuration} */
const appConfig = merge(
  // The polyfills first: common/ code runs as soon as its modules are imported.
  { entry: [join(__dirname, 'src', 'main', 'polyfills.js'), join(__dirname, 'src', 'main', 'main.js')] },
  commonConfig(__dirname, alias, 'browser', 'index'),
  {
    name: 'app',
    output: { path: join(__dirname, 'build', 'app') },
    // The webpack runtime itself must run on Chromium 79.
    target: ['web', 'es2017'],
    devtool: mode === 'development' ? 'source-map' : false,
    module: { rules: [babelRule(/\.(m?js|svelte)$/, { chrome: '79' })] },
    plugins: [
      new webpack.DefinePlugin({
        TSUMI_WEBOS_SERVICE: JSON.stringify(serviceId),
        TSUMI_WEBOS_VERSION: JSON.stringify(version),
        // The Simkl Client ID of the PC build (electron/webpack.config.cjs): without it, Simkl is "not available". No
        // MDBList one: its sign-in comes back through a tsumi:// link, which the TV can't get (the API key works).
        __SIMKL_CLIENT_ID__: JSON.stringify(process.env.SIMKL_CLIENT_ID?.trim() || ''),
        __MDBLIST_CLIENT_ID__: JSON.stringify('')
      }),
      pcMainShims,
      new CopyWebpackPlugin({
        patterns: [
          { from: join(__dirname, 'appinfo.json'), transform: content => JSON.stringify({ ...JSON.parse(content.toString()), version }, null, 2) },
          { from: join(__dirname, 'resources', 'icon.png') },
          { from: join(__dirname, 'resources', 'largeIcon.png') }
        ]
      })
    ],
    performance: { hints: false }
  }
)

// The TV interface (src/tv, its root TvApp.svelte) in place of the PC one (common/main.js and App.svelte). Built with
// TSUMI_TV_UI=classic, the app shows the PC interface instead.
if (process.env.TSUMI_TV_UI?.trim() !== 'classic') {
  const pcMain = resolve(__dirname, '..', 'common', 'main.js')
  if (!appConfig.entry.includes(pcMain)) throw new Error('webos/webpack.config.cjs: the entry of common/ moved, update the TV interface swap')
  appConfig.entry = appConfig.entry.map(file => file === pcMain ? join(__dirname, 'src', 'tv', 'main.js') : file)
}

/** @type {import('webpack').Configuration} */
const serviceConfig = {
  name: 'service',
  mode,
  devtool: false,
  target: 'node8.12',
  entry: join(__dirname, 'service', 'service.js'),
  output: {
    path: join(__dirname, 'build', 'service'),
    filename: 'service.js',
    library: { type: 'commonjs2' }
  },
  // webos-service comes with the TV; Node 8 does not know the node: prefix of the core modules.
  externals: [({ request }, callback) => {
    if (request === 'webos-service') return callback(null, 'commonjs webos-service')
    if (request?.startsWith('node:')) return callback(null, `commonjs ${request.slice(5)}`)
    callback()
  }],
  externalsPresets: { node: true },
  resolve: { extensions: ['.mjs', '.js'] },
  module: { rules: [babelRule(/\.m?js$/, { node: '8.12' })] },
  optimization: { minimize: false },
  plugins: [
    new webpack.DefinePlugin({ TSUMI_WEBOS_SERVICE: JSON.stringify(serviceId) }),
    new CopyWebpackPlugin({
      patterns: [{
        from: join(__dirname, 'service', 'services.json'),
        transform: content => JSON.stringify({ ...JSON.parse(content.toString()), id: serviceId, services: JSON.parse(content.toString()).services.map(entry => ({ ...entry, name: serviceId })) }, null, 2)
      }, {
        from: join(__dirname, 'service', 'package.json'),
        transform: content => JSON.stringify({ ...JSON.parse(content.toString()), name: serviceId, version }, null, 2)
      }]
    })
  ],
  performance: { hints: false }
}

module.exports = [appConfig, serviceConfig]
