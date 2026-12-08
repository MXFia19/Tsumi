# Watch Together website

A page for joining the Watch Together lobbies of the Tsumi apps from a browser, without installing anything. People on the website watch with the app users, and with each other: chat, voice, reactions, play / pause / seek shared with the lobby.

## How the video gets there

The website has no extensions, so it can't find an episode itself. It gets it from a lobby member who watches on a Tsumi app, in one of two ways (`common/routes/w2g/PROTOCOL.md`):

**The link of the episode** (v2.8, every app: desktop, iPhone, Android, TV). The app gives the website the link it plays, and the browser plays it itself, in full quality, for any number of viewers:

- HLS through hls.js (pinned to the desktop app's version and hash), or the browser's own player; other links in the video element. Subtitle files given with the link are shown too (WebVTT, SRT, ASS as plain text; `C` toggles them).
- The website is then a member with its own player: it reports its status and its play / pause / seek like an app.
- Never given: torrents and downloaded episodes, links of a Stremio addon (they carry its configuration, a debrid key or a token), links with an account key, streams opened with a cookie or an authorization. Only the names of the Referer / Origin / User-Agent headers are sent, never their values.
- Some servers refuse a browser (CORS, a Referer they check). After 15 s without the video starting, the website switches to the member's video below, if they send one.

**The member's video** (v2.7, desktop app only). A member who watches on the desktop app sends their video to the website:

- The picture as the player shows it, subtitles drawn in, at most 1280 pixels wide, and the sound.
- Straight from their computer to the browser over WebRTC: no server in between, nothing is uploaded anywhere.
- One app member sends to at most 4 people on the website. With more viewers, have a second app member watch the same episode.

Both are on by default, and turned off together in the app: Settings › Social › "Share My Episode With the Website".

Without an app member watching an episode, the lobby on the website has the chat and voice, but no video.

## Build

From this folder:

```
node ../node_modules/webpack/bin/webpack.js --config webpack.config.cjs
```

`NODE_ENV=development` gives an unminified build with source maps. The result is `build/`: `index.html`, one script, one stylesheet.

The website reuses the desktop app's Watch Together engine (`common/routes/w2g/components`). The few app modules it imports are replaced by the files of `src/shims/` (webpack aliases): no account, settings in `localStorage`, `client: "tsumi-web"`.

## Hosting

`build/` is a static site: any HTTPS host works (GitHub Pages, Cloudflare Pages, Netlify...). HTTPS is needed for the microphone (voice) and the copy button; `http://localhost` works for tests.

The lobbies are peer to peer: they meet through the same public WebTorrent trackers as the apps. Behind a strict network (some company or school networks, some mobile carriers), a link may need a TURN server: the app's TURN setting applies to the app side; the website has none.

## Links

`…/#CODE` and `…/?c=CODE` open the join screen with the code filled in. Any text with the 16-character code works in the code field, the app's invite links (`tsumi://w2g/CODE/`) included.
