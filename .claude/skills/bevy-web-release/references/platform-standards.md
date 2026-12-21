# Web platform and portal standards

The browser and portal rules a Bevy web release has to meet, with the bug each one prevents.
Researched 2026-12; numbers change, so re-check a portal's page before submitting to it.

## Portal limits

| Portal | Package | Size | Load / runtime | Notes |
|---|---|---|---|---|
| itch.io ([docs](https://itch.io/docs/creators/html5)) | zip, `index.html` entry, relative paths only | ≤ 1,000 files, ≤ 500 MB unpacked, ≤ 200 MB per file, paths ≤ 240 chars | runs in an iframe on a CDN; external requests HTTPS only | names are **case-sensitive** (mismatch → 403); a folder URL → 403; auto-gzips wasm/js/html/wav; `.br` served as Brotli only by extension; "click to play" off can leave audio muted; "Mobile friendly" launches fullscreen on phones; SharedArrayBuffer is an opt-in frame option (unreliable, avoid) |
| CrazyGames ([technical](https://docs.crazygames.com/requirements/technical/)) | relative paths | ≤ 250 MB, ≤ 1,500 files; initial download ≤ 50 MB (≤ 20 MB for mobile homepage) | ≤ 20 s to gameplay; must run on a 4 GB RAM Chromebook; Chrome/Edge expected, bad-on-Safari → disabled there | mobile needs mouse + keyboard + touch; `user-select:none`; landscape playable; SDK `gameplayStart`/`gameplayStop` for full launch |
| Poki ([quality](https://developers.poki.com/guide/requirements-quality), [engines](https://developers.poki.com/guide/web-game-engines)) | bundle all fonts/libs (external requests blocked) | initial ≤ 5 MB, total ≤ 8 MB | players leave after ~10 s loading | 16:9 scaling to 640×360 / 836×470 / 1031×580; ESC or Space pauses; game input must not scroll the parent page; SDK events, audio muted during ads |
| YouTube Playables ([stability](https://developers.google.com/youtube/gaming/playables/certification/requirements_stability)) | ≤ 8,000 files, each < 30 MiB | initial < 30 MiB (aim < 15), total < 250 MiB | interactive < 5 s recommended; peak JS heap ≤ 512 MB; saves < 3 MiB | useful as a general budget even off YouTube |
| Newgrounds | `index.html` at zip root (else 403) | — | — | — |

A minimal Bevy 2D app is about 5 MB of wasm after `opt-level="z"`, fat LTO and `wasm-opt -Oz`
(Bevy examples README, 2022 numbers): Brotli and Cargo feature trimming decide whether Poki-size
budgets are reachable.

## Browser rules

- **Audio autoplay** ([Chrome](https://developer.chrome.com/blog/autoplay),
  [MDN user activation](https://developer.mozilla.org/en-US/docs/Web/Security/User_activation)):
  an `AudioContext` made before a gesture starts `suspended`; `resume()` from a gesture.
  iOS suspends it again after backgrounding and only a gesture (`touchend`/`click`) brings it back.
  Cross-origin iframes need `allow="autoplay"` from the host page.
- **Fullscreen and pointer lock** need *transient* activation (`keydown` except Esc,
  `mousedown`, `pointerup`, `touchend`); Esc always leaves both.
- **Hidden tabs** ([Page Visibility](https://developer.mozilla.org/en-US/docs/Web/API/Page_Visibility_API)):
  `requestAnimationFrame` stops, so a Bevy app stops ticking; timers throttle (Chrome after
  10 s, Firefox after 30 s); audio keeps playing unless suspended.
- **Saving** ([Page Lifecycle](https://developer.chrome.com/docs/web-platform/page-lifecycle-api)):
  `hidden` is the last reliable moment; `unload` often never fires on mobile. Save when the
  state changes.
- **Storage** ([quotas and eviction](https://developer.mozilla.org/en-US/docs/Web/API/Storage_API/Storage_quotas_and_eviction_criteria)):
  localStorage ≈ 5 MiB per origin, synchronous, strings only. IndexedDB is async and larger.
  Eviction is all-or-nothing per origin. Safari deletes script-written storage after
  **7 days without a user visit**. Portal iframes may get **partitioned** storage (a save made
  on the portal is not the save made on your own site). `navigator.storage.persist()` asks for
  durable storage.
- **Cross-origin isolation** ([web.dev](https://web.dev/articles/coop-coep)): wasm threads need
  `SharedArrayBuffer`, which needs COOP `same-origin` + COEP `require-corp` on the whole frame
  chain. Portals mostly can't provide it; check `self.crossOriginIsolated`.
- **Wasm serving**: `.wasm` must be served as `application/wasm` or streaming instantiation
  throws `TypeError`. Pages must be served over HTTP(S), never `file://`. WebGPU needs a secure
  context (HTTPS; `localhost` counts).
- **WebGL context loss** ([MDN](https://developer.mozilla.org/en-US/docs/Web/API/HTMLCanvasElement/webglcontextlost_event)):
  frequent on mobile backgrounding. Bevy cannot recover
  ([bevy#10456](https://github.com/bevyengine/bevy/issues/10456): WebGL2 loss crashes; WebGPU
  device loss leaves a black canvas). Test with the `WEBGL_lose_context` extension; the shell
  shows a reload prompt.
- **iOS Safari memory**: no documented limit; Safari kills or reloads the tab instead of failing
  an allocation. Treat ~512 MB peak heap as the ceiling.

## WebGPU availability (late 2025, [web.dev](https://web.dev/blog/webgpu-supported-major-browsers))

Chrome/Edge 113+ (Windows, macOS, ChromeOS), Chrome Android 121+ (Android 12+), Firefox 141
(Windows) and 145 (Apple-silicon macOS), Safari 26 (macOS, iOS, iPadOS). Not everywhere: Linux
Firefox, older iOS, many Android GPUs. A WebGPU build shows nothing on those, so it needs a
detection fallback or a clear message.

## WebGL2 vs WebGPU limits (wgpu)

| Limit | WebGL2 guaranteed | WebGPU default |
|---|---|---|
| Max 2D texture | 2048 | 8192 |
| Storage buffers / storage textures per stage | 0 | 8 / 4 |
| Compute shaders | none | yes |
| Uniform buffer binding | 16 KiB | 64 KiB |
| Color attachments | 4 | 8 |

Bevy 0.19 asks the adapter for its real limits by default (`WgpuSettingsPriority::Functionality`),
so a 4096 texture works on a desktop GPU and fails on a weak one. Design to the guaranteed column
or test on the weakest target device.

## Bevy tooling facts (0.19)

- `App::run()` on wasm calls winit `spawn_app` and returns `AppExit::Success` at once: code after
  `run()` in `main` executes at startup, not at exit.
- `DefaultPlugins` installs `console_error_panic_hook` on wasm: panics print to the browser console.
- `bevy::platform::time::Instant` is `web-time` on the web.
- `Window`: `canvas` (CSS selector; else Bevy appends its own canvas), `fit_canvas_to_parent`
  (breaks if the parent is sized by its children), `prevent_default_event_handling` (default
  `true`: blocks F5, Tab, Ctrl+R… while focused).
- `AssetPlugin::meta_check` defaults to `AssetMetaCheck::Always`: one extra `.meta` request per
  asset, a 404 each on a static host. Set `AssetMetaCheck::Never` for web builds that ship no
  `.meta` files.
- `Time<Virtual>` clamps a frame gap to 250 ms (`max_delta`); `Time<Real>` does not.
- bevy CLI (`bevy build --release --no-default-features web --bundle`; cargo flags go before `web`): bundle in `target/bevy_web/<web|web-release>/<crate>/` (`index.html`, `assets/`,
  `build/<crate>.js`, `build/<crate>_bg.wasm`). A custom `web/index.html` is copied as-is in
  0.1.0-alpha.2 (the `{% entrypoint %}` placeholder is filled only in the default page), so it
  imports `./build/<crate>.js` itself; profiles `web` / `web-release` (used when defined in `Cargo.toml`, else `dev` /
  `release`), wasm-opt in release only when Binaryen is installed, wasm-bindgen version matched automatically, adds the getrandom `wasm_js` cfg.
  Manual wasm-bindgen: the `wasm-bindgen-cli` version must equal the locked `wasm-bindgen` crate.
