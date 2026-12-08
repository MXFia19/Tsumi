// Watch Together website (README.md): joins the lobbies of the Tsumi apps from a browser, with the engine of the
// desktop app (common/routes/w2g/components), and watches the video a member of the desktop app sends (v2.7 relay).
// A static site: build/ goes on any HTTPS host (GitHub Pages...). No server: the lobbies are peer to peer.
const { join, resolve } = require('path')
const HtmlWebpackPlugin = require('html-webpack-plugin')
const MiniCssExtractPlugin = require('mini-css-extract-plugin')

const mode = process.env.NODE_ENV?.trim() || 'production'
const isDev = mode === 'development'
const common = resolve(__dirname, '..', 'common')
const root = resolve(__dirname, '..')
const shim = name => join(__dirname, 'src', 'shims', name)

/** @type {import('webpack').Configuration} */
module.exports = {
  name: 'web',
  mode,
  devtool: isDev ? 'source-map' : false,
  entry: join(__dirname, 'src', 'main.js'),
  output: {
    path: join(__dirname, 'build'),
    filename: isDev ? 'site.js' : 'site.[contenthash:8].js',
    publicPath: '',
    clean: true
  },
  stats: { warnings: false },
  module: {
    rules: [
      {
        test: /\.svelte$/,
        use: { loader: 'svelte-loader', options: { compilerOptions: { dev: isDev }, emitCss: true } }
      },
      { test: /\.css$/, use: [MiniCssExtractPlugin.loader, 'css-loader'] },
      // Svelte 4 on Webpack 5.
      { test: /node_modules[\\/]svelte[\\/].*\.mjs$/, resolve: { fullySpecified: false } }
    ]
  },
  resolve: {
    aliasFields: ['browser'],
    // What the Watch Together engine imports from the app, replaced by the website's pieces (src/shims).
    alias: {
      '@/modules/helper.js': shim('helper.js'),
      '@/modules/settings.js': shim('settings.js'),
      '@/modules/support.js': shim('support.js'),
      '@/modules/util.js': shim('util.js'),
      '@/modules/bridge.js': shim('bridge.js'),
      '@': common,
      debug: join(common, 'modules', 'debug.js'),
      module: false,
      url: false,
      'bittorrent-tracker/lib/client/websocket-tracker.js': join(root, 'node_modules', 'bittorrent-tracker', 'lib', 'client', 'websocket-tracker.js')
    },
    extensions: ['.mjs', '.js', '.svelte'],
    mainFields: ['svelte', 'browser', 'module', 'main'],
    conditionNames: ['svelte', 'browser', 'import', 'default'],
    modules: [join(common, 'node_modules'), join(root, 'node_modules'), 'node_modules']
  },
  resolveLoader: { modules: [join(root, 'node_modules'), join(common, 'node_modules'), 'node_modules'] },
  plugins: [
    new MiniCssExtractPlugin({ filename: isDev ? 'site.css' : 'site.[contenthash:8].css' }),
    new HtmlWebpackPlugin({
      filename: 'index.html',
      inject: false,
      templateContent: ({ htmlWebpackPlugin }) => /* html */`<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0, viewport-fit=cover">
<meta name="theme-color" content="#0f1113">
<meta name="referrer" content="no-referrer">
<meta name="description" content="Watch together with friends who use the Tsumi app, from your browser.">
<title>Tsumi · Watch Together</title>
<link rel="icon" href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 64 64'%3E%3Crect width='64' height='64' rx='14' fill='%2302a9ff'/%3E%3Cpath d='M25 19l22 13-22 13z' fill='white'/%3E%3C/svg%3E">
${htmlWebpackPlugin.tags.headTags}
</head>
<body>
${htmlWebpackPlugin.tags.bodyTags}
</body>
</html>`
    })
  ],
  performance: { hints: false },
  target: 'web'
}
