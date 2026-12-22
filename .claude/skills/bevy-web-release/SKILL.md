---
name: bevy-web-release
description: Use when shipping a Bevy game to the browser (wasm32 web build, itch.io / CrazyGames / Poki upload), choosing WebGL2 or WebGPU for a project, porting native-only code (std::fs saves, threads, Instant, env vars, OS calls) to the web, or checking a web build behaves like native and the same in Chrome, Firefox and Safari.
---

# Bevy 0.19 — web release

The web build is a **port** and the native build is its **oracle**: in every browser of the
**support matrix**, the web build must behave like native, and so like every other browser in
it. A difference that isn't written down with a decision, in the port inventory or the
per-browser table, is a bug.

Build mechanics (manifest, wasm-bindgen, WebGL2/WebGPU features) live in
skill `bevy-wasm-webgpu` (if installed); browser saves in
`bevy-save-load` (if installed); audio unlock detail in
`bevy-audio` (if installed). Browser and portal rules with sources and numbers:
[references/platform-standards.md](references/platform-standards.md); read it before step 4.

Native behaviour must not change: every web change sits behind `cfg(target_arch = "wasm32")` or
is proven equal on native by the native gate.

## 1. Audit → port inventory

Run `bash tools/release/web-audit.sh .`. It lists candidate hazards tagged
`[runtime?]`, `[test?]` or `[dev?]`. Confirm each tag by reading the code, then also read
`main.rs` and every `Startup` system: grep cannot see code after `app.run()`, heavy startup work
or window-size assumptions.

**Done when** the inventory has a row for every runtime hazard:

| Hazard | Location | Web behaviour | Decision (port / cfg-out / accept) and why |
|---|---|---|---|

Then fix the **support matrix**: the browsers, OSes and devices the release promises to work on,
from the target portal (CrazyGames: Chrome and Edge, Safari disabled when it runs badly) and the
game's input (touch → mobile Safari and Chrome Android). The floor is the three engines:
**Chromium** (Chrome, Edge), **Gecko** (Firefox), **WebKit** (Safari; every iOS browser is
WebKit). Each entry gets the same verification in step 5; dropping one is a written decision
shown to players ("best in Chrome and Firefox"), never a silent gap.

## 2. Choose the backend from the audit

| Audit finds | Backend |
|---|---|
| sprites, UI, 2D, forward `StandardMaterial`, no compute | **WebGL2** (Bevy default, widest reach) |
| `@compute`, `var<storage`, `texture_storage_` in WGSL; `ComputePipeline`, storage buffers; `bevy_hanabi`; Bevy features built on compute or storage buffers (check the pinned version's docs: SSAO, auto exposure, atmosphere, meshlets, Solari, GPU occlusion culling) | **WebGPU** |
| WebGPU needed and reach matters | two artifacts; the page loads the WebGPU one only when `navigator.gpu?.requestAdapter()` returns an adapter |
| textures larger than 2048 | WebGL2 guarantees only 2048 and Bevy uses the adapter's real limits: shrink them, or test on the weakest target |

Threads stay off: Bevy runs single-threaded on the web, and wasm threads need nightly Rust plus
COOP/COEP headers that portals cannot serve. Write the choice and the audit lines behind it into
the release report.

## 3. Port each hazard

| Hazard | Web behaviour | Port |
|---|---|---|
| `std::time::Instant`, `SystemTime::now` | panics at runtime | `bevy::platform::time::Instant` (web-time) |
| `std::thread`, `available_parallelism`, rayon | no OS threads | sequential path under `cfg(target_arch = "wasm32")`; `AsyncComputeTaskPool` runs on the main thread, so long jobs still need chunking across frames |
| blocking: `block_on`, sleep, spin-wait, channel `recv` | freezes the tab, can deadlock | async task polled each frame |
| `std::fs` saves, `dirs`, save paths | no filesystem | localStorage (≈ 5 MiB, sync) or IndexedDB (async), via `web-sys`; keep native error/backup paths working the same way; save when state changes, never on exit |
| `std::env::var`, args | always empty | compile-time config or URL query; make sure an empty env doesn't trigger a native fallback ("no save location") by accident |
| code after `app.run()`, `AppExit`, Quit button, `process::exit` | `run()` returns at once on wasm, so post-run code runs at startup; exit just freezes the page | move post-run work into systems; hide Quit |
| `#[cfg(windows)]`, FFI, OS queries | the "other OS" fallback runs silently | a real browser branch (`matchMedia("(prefers-reduced-motion: reduce)")`, `navigator.language`, …) |
| `getrandom` (via `rand`, `uuid`, …) | compile error | 0.2: feature `js`; 0.3: feature `wasm_js` + `--cfg getrandom_backend="wasm_js"` (bevy CLI adds the cfg); newer: read its docs |
| `std::net`, blocking HTTP, tokio | unsupported | `fetch` / WebSocket, async |
| dev tooling: BRP/`bevy_remote`, `dynamic_linking`, `file_watcher`, asset processor | doesn't build or doesn't work | build with `--no-default-features`; add `#[cfg(all(target_arch = "wasm32", feature = "dev"))] compile_error!("web builds use --no-default-features");` |
| heavy `Startup` work (procedural art, level generation, audio synthesis) | one thread: blank canvas, "page unresponsive" | measure click-to-first-frame; spread over frames behind a loading state |
| window: `resolution`, `scale_factor_override`, `resizable`, `WindowMode`, cursor grab | CSS sizes the canvas; devicePixelRatio varies; fullscreen and pointer lock need a gesture; position/title ignored | fixed canvas (no CSS scaling) or `fit_canvas_to_parent: true` with a layout that reflows; fullscreen/grab only from an input system |
| mouse wheel | browsers send `Pixel` units at different sizes (Chrome ≈ 100 px a notch; Firefox can send `Line`) | one notch must do what one notch does natively |
| right/middle click, browser keys | context menu, autoscroll; Ctrl+W/T/N and Esc-leaves-fullscreen can't be blocked | the shell blocks the first two; rebind any action on unblockable keys |
| audio | suspended until a gesture, again after iOS backgrounding; keeps playing in hidden tabs | the shell resumes on gestures and suspends while hidden |
| assets | one `.meta` 404 per asset; case-sensitive hosts; portal file caps | `AssetPlugin { meta_check: AssetMetaCheck::Never, .. }` on wasm; relative, exact-case paths; embed or pack small files |
| logic counted in frames, not time | frames follow the display (60, 120, 144 Hz): the game runs at different speeds per device and browser | time-based (`Time::delta`) or `FixedUpdate` |
| time across a hidden tab | no frames while hidden; `Time<Virtual>` clamps the gap to 250 ms, `Time<Real>` and wall clocks jump | gameplay on virtual time; pause real-time play when hidden |

Split at the smallest seam: one module with a native and a web implementation behind the same
functions, so native code paths stay untouched.

## 4. Build and package

The skeleton already carries the profile (`[profile.web-release]` in `Cargo.toml`: `opt-level = "z"`,
fat LTO, `codegen-units = 1`, `strip = true`), the shell (`web/index.html`: audio unlock and
suspend, click-to-play overlay, no context menu / wheel scroll / middle-click autoscroll, loading,
error and context-lost messages) and the wasm lines in `main.rs`. One command builds, measures
and packs:

```
pwsh tools/release/package-web.ps1 [-SkipCrossBrowser]
```

It runs the native gate plus the wasm check/clippy, builds, runs `wasm-bindgen` at the version of
`Cargo.lock`, runs `wasm-opt -Oz` when Binaryen is on PATH (optional locally: WARN; CI installs
it), stages `web/index.html` + glue + wasm + `assets/` + `licenses/THIRD_PARTY_LICENSES.html` (cargo-about, wasm target; the page links it in its footer), checks the size budget
(`web.budgetMB`, `web.maxFiles` in `release.json`), runs the cross-browser session of step 5 and
zips `dist/<archiveName>-<version>-web.zip`. A fat-LTO build of a full-feature Bevy app takes over
ten minutes: run it in the background. Read
[references/platform-standards.md](references/platform-standards.md) before judging the budget.

**Done when** the script exits 0 and prints a `zip:` line. On `FAIL`, fix the cause and rerun.

Too big: `node tools/release/wasm-size.cjs <wasm>` prints the biggest sections and raw/gzip/Brotli
sizes, also with debug names removed. Strip names, run wasm-opt, then turn off Bevy default
features the game doesn't use (`3d`, `gltf`, `animation`, … via `default-features = false`),
then re-run the native gate since features change native too. Ship licence files for bundled
fonts and audio. Edit `web/index.html` (title colours, wording) for the game; `ENTRY` stays
`./build/app.js`.

## 5. Verify

Gates, all green:

```
<the project's native quality gate, unchanged>
cargo check  --target wasm32-unknown-unknown --release --no-default-features
cargo clippy --target wasm32-unknown-unknown --no-default-features -- -D warnings
<pwsh tools/release/package-web.ps1>
```

Confirm `AGENTS.md` lists the two wasm lines (it carries them for when `tracks.web` is `true`).

Then run the build in every browser of the support matrix. Serve the build over HTTP (the
checker below serves a folder itself, with `.wasm` as `application/wasm`). Native runs keep
using BRP.

### Automated: one script, every engine

Write `web/cross-browser-steps.json` once per game and keep it in the repo, so every later
release reruns it (`package-web.ps1` does, in all three engines at DPR 1 and 2). It plays a fixed, deterministic session through the main screens: keys and
clicks for each core action, a `shot` on each screen, `probe`s that read state the browser can
see (the save in `localStorage`, values after a `reload`), and a `loseContext` step. The format
is at the top of `tools/release/cross-browser-check.mjs`. The file holds placeholders
`@@VERSION@@`, `@@COMMIT@@`, `@@DISPLAY_NAME@@` that `package-web.ps1` fills in; run the checker
directly only on an expanded copy (placeholders replaced by hand). Then:

```
npm i -D playwright && npx playwright install chromium firefox webkit   # once; package-web.ps1 installs on demand
node tools/release/cross-browser-check.mjs <unzipped-web-folder> --browsers chromium,firefox,webkit --dpr 1,2 --steps <expanded-steps.json> --out <dir>
```

It runs the same session in each engine and DPR and records startup time, backend and renderer,
canvas count, audio state before and after the first gesture, and frame-time median/p95. It
saves screenshots and `report.json`. It **fails** on a console error, a panic, an HTTP error, a
mis-typed `.wasm`, or a probe whose value differs between runs. Then put each screen's shots
side by side: engines against each other and against the native capture of the same screen.
Bevy draws its own text and shapes, so any difference in text, layout or colour between engines
is a sizing, scale or colour-space bug, not "browser font rendering". Animated parts (idle
creatures, particles) sit at different phases per run; compare the static parts, or add `--reduced-motion`
when the game honours `prefers-reduced-motion`.

Reading the run:
- headless Chromium renders WebGL on SwiftShader (software): its frame times mean nothing, use
  `--headed` for performance; headless Firefox and WebKit use the GPU locally. On CI runners
  (no GPU) every headless engine renders in software, so frame times there are not real either;
- on Linux without a display, headless Firefox gets no WebGL2 at all (`canvas.getContext()
  returned null`); `package-web.ps1` runs the checker under `xvfb-run` there, so do the same
  when you call the checker by hand on a Linux box or container. The checker hands that display
  to Firefox only; Chromium and WebKit get WebGL2 headless without one;
- a random startup crash in one engine only (out-of-bounds trap, allocator assertion) can be the
  engine's wasm compiler: Playwright 1.56's WebKit 26.0 did it on Linux, about 1 run in 17.
  Before blaming the game, loop the start 40 times on that engine, again with its compiler off
  (`JSC_useOMGJIT=false`), and on the newest Playwright;
- `--dpr` is a real device scale in Chromium and Firefox (launch flag / pref). Playwright's own
  `deviceScaleFactor` emulation is not: a fixed-size Bevy window renders at 1/dpr there;
- automated browsers skip the autoplay rule, so audio contexts read `running` before the
  gesture: the unlock itself is a by-hand check;
- Playwright's WebKit build on Windows has no Web Audio (`webAudioApi=false`, no contexts):
  audio on WebKit needs real Safari, but the run still proves the game survives without audio.

### By hand, per browser

The script can't fake these. Check each one in each support-matrix browser:

- real wheel and trackpad: one notch or swipe does what it does natively;
- audio actually heard after the first click, silent while the tab is hidden, back after;
- hidden tab mid-animation, then back;
- the uploaded build inside the portal's iframe: focus, scroll leakage, audio, saves;
- headed, on a real GPU (`--headed`, or the Chrome tools): frame time against the budget.

Playwright's WebKit on Windows or Linux is only close to Safari (different GPU and audio
paths). A matrix that promises Safari or iOS needs one pass on a real Mac or iPhone, or
cloud-device time; otherwise the report says Safari is **not tested**.

### Known engine differences: check each by name

| Area | Where engines differ |
|---|---|
| wheel | delta units and size (pixel vs line; Chrome ≈ 100 px a notch; Safari trackpad momentum) |
| audio | when a gesture unlocks it; iOS re-suspends after backgrounding and the ringer switch can silence Web Audio |
| fullscreen / pointer lock | iPhone Safari has no element fullscreen and no pointer lock; Esc leaves both everywhere |
| keys | browser shortcuts that survive `preventDefault` (Ctrl/Cmd+W, T, N; Cmd shortcuts on Mac); Firefox quick-find (`/`, `'`) when the canvas isn't focused |
| storage | private-mode quotas and behaviour; Safari's 7-day eviction; partitioned storage in portal iframes |
| GPU | WebGL2 limits and extensions per browser and GPU; Safari runs WebGL on Metal; WebGPU availability (platform-standards.md) |
| refresh rate | requestAnimationFrame follows the display (60/120/144 Hz) |
| colour | colour management (Safari) — compare screenshots |

### Matrix

Rows are checks, columns are the support-matrix browsers. Every cell gets pass, fail (issue) or
not tested (why):

| Check | Pass when |
|---|---|
| startup | one canvas, no console errors or panics, no 404s, time to "Click to play" recorded |
| backend | renderer shows the chosen backend; on WebGPU, an unsupported browser gets the fallback or a message |
| input parity | every native binding does the same thing; one wheel notch = one native step; right/middle click with no menu or autoscroll; arrows/space don't scroll the host page; keys still work after clicking outside the iframe and back |
| cursor mapping | hover or click the four corners of the play area at devicePixelRatio 1, 1.25 and 2 |
| gameplay parity | the scripted session ends in the same state natively and in every browser (score, progress, RNG-dependent outcomes): probes identical |
| saves | progress survives a reload; corrupt or blocked storage (private mode) behaves like native corrupt or unwritable saves, with no panic |
| audio | silent and error-free before the first gesture; plays after; stops while hidden; returns after |
| hidden tab | no jump, no burst of catch-up, audio in step |
| context loss | the shell shows its reload message (`loseContext` step) |
| performance | frame time within budget headed on the weakest target device; no browser more than ~1.5× slower than the fastest without a note |
| visuals | each main screen matches native and the other browsers side by side |
| embed | the uploaded build on the portal's page behaves like the local one |
| native regression | the native gate plus one native run after the port (once, not per browser) |

**Done when** the release report exists with every slot filled:

```
Web release report — <game> <version>
Support matrix: <browser + OS/device list, and what is promised to players>
Backend: <WebGL2 | WebGPU | both> — because <audit evidence>
Port inventory: <table from step 1, each row with its decision>
Size: wasm <raw> / <gzip> / <br>; bundle <total>, <n> files; budget <portal: limit> → <fits?>
Gates: <each command → pass/fail>
Cross-browser run: <command, exit code, probe diffs or "identical", report.json path>
Matrix: <check × browser table: pass / fail (issue) / not tested (why)>
Per-browser differences: <difference, browser, decision> or "none"
Browsers tested: <browser version, OS, headless/headed/real device>
Verification level: <highest level reached with evidence>
```

## 6. Turn the track on

`package-web.ps1` refuses while the track is off: set it to `true` locally for steps 4–5, and commit
it only once the matrix passes and the report is filled. Set `"web": true` under `tracks` in `release.json`.
Setup leaves it `false` in a new game, so no game gets a web release before it is ported. From
then on `ci.yml` runs the wasm check/clippy and a `web-vX.Y.Z` tag is accepted. Shipping it is the
`release` skill's job.
