# Tsumi for LG TVs (webOS) — prototype

The app of `common/` packaged as a webOS web app, for webOS 6 (2021 TVs) or newer, with a JS service that does on the
TV what the Electron main process does for the network on PC.

| | |
|---|---|
| `src/main/` | The platform side, loaded before `common/main.js`: polyfills (`polyfills.js`), the in-page IPC and the `window.electron` bridge (`preload.js`), the remote's Back and media keys (`remote.js`), the luna bus (`luna.js`), the AniList sign-in with a QR code (`login.js`, its window in `dialog.js`, QR codes by `vendor/qrcode.js`, MIT), Simkl and MDBList (`sync.js`, see below), pages to open on the phone (`links.js`). |
| `src/main/shims/` | What the Simkl and MDBList classes of the PC main process (`electron/src/main/simkl.js`, `mdblist.js`) take from Electron and Node, for the page: `webpack.config.cjs` points their imports there. |
| `src/tv/` | The TV interface, in place of the PC one (`common/App.svelte`): a menu on the left (Home, Search, My list, Calendar, Watch Together, Settings), rows of posters, a details page, a keyboard on the screen for the search, the settings (`settings/`: the categories and their lines in `lines.js`, the lists of choices, the keyboard and the questions they open), Watch Together (`WatchTogether.svelte` and `w2g/`: the lobby with the remote, on its page and in a panel over the player). Made for the arrows and OK of the remote (`focus.js`). The data, the sign-in, the extensions and the player of `common/` are the PC app's. `TvApp.svelte` is its root, `main.js` its entry (`webpack.config.cjs` swaps it for `common/main.js`). |
| `src/main/support.js` | Features of this build (no downloads, Cast, Discord, external player, updater). |
| `service/` | The JS service (`<app id>.service`): an HTTP server on 127.0.0.1 with the `/fetch` and `/proxy` routes of `electron/src/main/streamProxy.js`, made with the same code (`proxyUpstream.js`, `cast/hls.js`). The app gets its address with the luna method `start`. |
| `appinfo.json` | The webOS manifest; the version is the PC app's (`electron/package.json`), set at build time. |
| `resources/` | Icons (80×80 and 130×130). |

The TV engines are old (webOS 6: Chromium 79 and Node 8.12; webOS 22 and 23: Chromium 87 / 94 and Node 12; webOS 24:
Chromium 108 and Node 16), so both the app and the service go through Babel.

## Build

Babel is not a dependency of the workspace yet. Point `TSUMI_WEBOS_BABEL` at a folder whose `node_modules` holds
`@babel/core`, `@babel/preset-env` and `babel-loader` (for example the global `@enact/cli`), then:

```sh
cd webos
NODE_ENV=production node ../node_modules/webpack/bin/webpack.js --config webpack.config.cjs
node tools/package.mjs                 # dist/com.mxfia19.tsumi_<version>_all.ipk
node tools/package.mjs --install tv    # + ares-install and ares-launch on the device "tv" of ares-setup-device
```

With `TSUMI_TV_UI=classic`, the build shows the PC interface instead of the TV one.

Simkl needs the Client ID of the PC build in `SIMKL_CLIENT_ID` (as `electron/webpack.config.cjs`); without it, Settings >
Trackers says Simkl is not available.

`ares-package`, `ares-install` and `ares-launch` come from `@webos-tools/cli`. The TV needs Developer Mode, or root
with the Homebrew Channel.

## Debugging

- `ares-inspect --app com.mxfia19.tsumi --device tv` opens the Web Inspector of the app.
- In a desktop browser (`build/app` served over http), the page has no luna bus: it uses the service address saved in
  `localStorage["tsumi-webos-service"]`, from a service started by hand.

## Not done yet

- Signing in: the PC app gets the token back through a `tsumi://` link, which webOS cannot hand to an app (its app
  manager only opens web addresses). For AniList the TV shows a QR code instead: the sign-in happens on the phone,
  through the broker of Sora TV (`sora-tv/anilist-broker-deno`, an AniList client of its own: the AniList page asks to
  allow "Sora TV"), and the TV polls it for the token (PKCE, once). MyAnimeList has no broker yet: its button says so.
  A broker of Tsumi's own would need its own AniList and MyAnimeList clients.
- Trackers: Simkl and MDBList run the classes of the PC main process in the page (`src/main/sync.js`). Simkl signs in
  with a code, its page opens on the phone by a QR code; MDBList takes the personal API key (its sign-in, like Trakt's,
  comes back through a `tsumi://` link). Trakt is not available: it signs in only through such a link (PKCE), and its
  device flow needs the client secret. The secrets stay in the app's localStorage: webOS has no encryption for an app.
- Downloads, logs, the external player, the Year in Review image: they go through the Electron main process.
- The remote: Back and the media keys are mapped. The TV interface has its own keyboards (the search, the settings);
  elsewhere (a text field of a window of the PC app), the TV's own keyboard opens.
- Settings: the TV has the settings of the PC app that do something on a TV. Not there: the external player, downloads,
  logs, devtools, updates, exit action, DNS over HTTPS, ANGLE, Discord, the push-to-talk of Watch Together, import /
  export through the clipboard, the subtitle fonts of the computer, CSS variables, and what only the PC interface shows
  (cards, sidebar, banner).
- Watch Together: the engine of the PC app (`common/routes/w2g`, WebRTC through public trackers), the same lobbies as the
  PC and iPhone apps. A lobby is joined by typing its code: the `tsumi://w2g/` invite links cannot reach a webOS app. The
  TV has no microphone: in the voice chat it listens only. Each member plays the episode with the extensions of their
  own app.
- Extensions run in the TV engine: one written with syntax newer than the TV's Chromium fails there.
