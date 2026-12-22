#!/usr/bin/env node
// Runs one scripted session of a Bevy web build in several browser engines (Playwright:
// Chromium, Firefox, WebKit) and device pixel ratios, then compares what each run saw.
//
//   node cross-browser-check.mjs <bundle-dir | url> [options]
//
//   --browsers chromium,firefox,webkit   engines to run (default: all three)
//   --dpr 1,2                            device pixel ratios (default: 1)
//   --viewport 1280x720                  page size in CSS px (default: 1280x720)
//   --steps steps.json                   the scripted session (default: load, click to play, screenshot)
//   --out dir                            screenshots + report.json (default: ./cross-browser-out)
//   --headed                             visible windows (real GPU; headless Chromium uses software WebGL)
//   --reduced-motion                     emulate prefers-reduced-motion: reduce (steadier screenshots)
//   --timeout 120                        seconds to wait for the shell to report "ready"
//
// Needs `npm i -D playwright` and `npx playwright install chromium firefox webkit` next to the
// project (or anywhere on NODE_PATH). A bundle dir is served by a built-in static server that
// sends .wasm as application/wasm.
//
// Steps (coordinates are CSS px relative to the canvas' top-left corner):
//   {"key": "KeyZ"}  {"key": "Control+KeyZ"}            press a key (Playwright key names = Bevy KeyCode names)
//   {"click": [x, y], "button": "left|right|middle"}    click on the canvas
//   {"move": [x, y]}                                    move the mouse
//   {"wheel": [dx, dy], "at": [x, y]}                   wheel (synthetic pixel deltas, same in every engine)
//   {"wait": 500}  {"frames": 10}                       wait ms / animation frames
//   {"until": "<js expression>", "timeout": 30000}      wait until the expression is truthy
//   {"shot": "name"}                                    screenshot -> <out>/<run>/<name>.png
//   {"probe": "name", "eval": "<js expression>"}        record a value; values must match across runs
//   {"expectLog": "<regex>"}                            fails the run unless a console message (any level) matches
//   {"reload": true}                                    reload, wait for ready, click to play again
//   {"loseContext": true}                               force WebGL context loss; expects the shell's "lost" state
//
// Exit code 1 when any run fails to start, logs an error, gets an HTTP error, or a probe differs.

import { createServer } from "node:http";
import { createRequire } from "node:module";
import { readFile, mkdir, writeFile, stat } from "node:fs/promises";
import { extname, join, resolve, normalize } from "node:path";

const args = process.argv.slice(2);
const opt = (name, def) => {
  const i = args.indexOf(`--${name}`);
  return i >= 0 ? args[i + 1] : def;
};
const flag = (name) => args.includes(`--${name}`);
const VALUED = ["--browsers", "--dpr", "--viewport", "--steps", "--out", "--timeout"];
const target = args.find((a, i) => !a.startsWith("--") && !VALUED.includes(args[i - 1]));
if (!target) {
  console.error("usage: node cross-browser-check.mjs <bundle-dir | url> [--browsers ..] [--dpr ..] [--steps ..] [--out ..]");
  process.exit(2);
}

// Resolve playwright from the working directory (the project), not from this script's folder.
let playwright;
try {
  playwright = createRequire(join(process.cwd(), "package.json"))("playwright");
} catch {
  console.error("playwright not found: run `npm i -D playwright && npx playwright install chromium firefox webkit`");
  process.exit(2);
}

const browsers = opt("browsers", "chromium,firefox,webkit").split(",");
const dprs = opt("dpr", "1").split(",").map(Number);
const [vw, vh] = opt("viewport", "1280x720").split("x").map(Number);
const outDir = resolve(opt("out", "cross-browser-out"));
const timeoutMs = Number(opt("timeout", "120")) * 1000;
const steps = opt("steps") ? JSON.parse(await readFile(opt("steps"), "utf8")) : [{ shot: "start" }];

// --- static server for a bundle directory ---------------------------------------------------
const MIME = {
  ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".mjs": "text/javascript",
  ".wasm": "application/wasm", ".json": "application/json", ".css": "text/css",
  ".png": "image/png", ".jpg": "image/jpeg", ".ktx2": "image/ktx2", ".ogg": "audio/ogg",
  ".wav": "audio/wav", ".mp3": "audio/mpeg", ".ttf": "font/ttf", ".otf": "font/otf",
  ".glb": "model/gltf-binary", ".gltf": "model/gltf+json", ".txt": "text/plain",
};
let url = target;
let server;
if (!/^https?:\/\//.test(target)) {
  const root = resolve(target);
  server = createServer(async (req, res) => {
    const path = normalize(decodeURIComponent(new URL(req.url, "http://x").pathname));
    let file = join(root, path);
    if (!file.startsWith(root)) { res.writeHead(403).end(); return; }
    try {
      if ((await stat(file)).isDirectory()) file = join(file, "index.html");
      const body = await readFile(file);
      res.writeHead(200, { "content-type": MIME[extname(file)] ?? "application/octet-stream", "cache-control": "no-store" });
      res.end(body);
    } catch {
      res.writeHead(404).end();
    }
  });
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  url = `http://127.0.0.1:${server.address().port}/`;
}

// --- one run -----------------------------------------------------------------------------------
const PROBE_BACKEND = `(() => {
  const c = document.querySelector("canvas");
  const gl = c && c.getContext("webgl2");  // returns Bevy's context if it is WebGL2, else null
  let renderer = null;
  if (gl) {
    const ext = gl.getExtension("WEBGL_debug_renderer_info");
    renderer = ext ? gl.getParameter(ext.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER);
  }
  return { canvases: document.querySelectorAll("canvas").length, webgl2: !!gl, renderer,
           webgpuApi: "gpu" in navigator, webAudioApi: typeof (window.AudioContext ?? window.webkitAudioContext) === "function",
           userAgent: navigator.userAgent };
})()`;
const AUDIO = `(window.__bevyWeb?.audioContexts ?? []).map((c) => c.state)`;
const STATE = `document.documentElement.dataset.state ?? null`;
// 120 animation-frame intervals: median and 95th percentile in ms (headless numbers are software
// rendering; compare engines against each other, use --headed for real GPU timings).
const FRAME_TIMES = `new Promise((res) => {
  const t = []; let last = performance.now();
  const f = (now) => { t.push(now - last); last = now; t.length < 120 ? requestAnimationFrame(f) : done(); };
  const done = () => { t.sort((a, b) => a - b); res({ median: +t[60].toFixed(1), p95: +t[113].toFixed(1) }); };
  requestAnimationFrame(f);
})`;

// Waits for the shell's ready/error state; an uncaught page error ends the wait at once.
async function waitReady(page) {
  const t0 = Date.now();
  let onError;
  const crashed = new Promise((_, reject) => { onError = (e) => reject(new Error(`page error while loading: ${e.message}`)); });
  crashed.catch(() => {});
  page.on("pageerror", onError);
  try {
    await Promise.race([
      page.waitForFunction(`["ready", "error"].includes(${STATE})`, null, { timeout: timeoutMs }),
      crashed,
    ]);
  } finally {
    page.off("pageerror", onError);
  }
  return { state: await page.evaluate(STATE), ms: Date.now() - t0 };
}

async function clickPlay(page) {
  const button = page.locator("#play button");
  if (await button.isVisible().catch(() => false)) await button.click();
}

// On a display-less Linux box package-web.ps1 runs this under xvfb-run, because headless Firefox
// gets no WebGL2 without a display. Chromium and WebKit get WebGL2 without one, so
// only Firefox keeps the display; the others launch exactly as they would with no X server. Elsewhere every engine sees the normal environment.
function engineEnv(engine) {
  if (process.platform !== "linux" || flag("headed") || engine === "firefox") return process.env;
  const env = { ...process.env };
  delete env.DISPLAY;
  return env;
}

// Playwright's emulated deviceScaleFactor leaves devicePixelContentBox at CSS px in Chromium and
// Firefox, and winit sizes the canvas from that box: a fixed-size game would render at 1/dpr of its
// resolution, which no real screen does. So give those two a real device scale. WebKit has no
// devicePixelContentBox, so emulation is faithful there.
function scaleOptions(engine, dpr) {
  if (engine === "chromium") {
    return { launch: { args: [`--force-device-scale-factor=${dpr}`, `--window-size=${vw},${vh}`] }, page: { viewport: null } };
  }
  if (engine === "firefox") {
    return { launch: { firefoxUserPrefs: { "layout.css.devPixelsPerPx": String(dpr) } }, page: { viewport: null } };
  }
  return { launch: {}, page: { viewport: { width: vw, height: vh }, deviceScaleFactor: dpr } };
}

// Firefox rejects the audio backend's pending promises when a page with sound is reloaded; the second
// message is its answer to a start of the audio that is still waiting (no sound device, as on CI).
// Only a reload excuses them: in the middle of a session they mean that the game's audio died.
const UNLOAD_NOISE = /InvalidStateError: (Navigated away from page|Closed before resume completed)/;

async function run(engine, dpr) {
  const name = `${engine}-dpr${dpr}`;
  const dir = join(outDir, name);
  await mkdir(dir, { recursive: true });
  const r = { run: name, errors: [], warnings: [], logs: [], http: [], probes: {}, shots: [] };
  const scale = scaleOptions(engine, dpr);
  let reloading = false;
  let browser;
  try {
    browser = await playwright[engine].launch({ headless: !flag("headed"), env: engineEnv(engine), ...scale.launch });
  } catch (e) {
    r.errors.push(`launch failed: ${e.message.split("\n")[0]}`);
    return r;
  }
  const page = await browser.newPage({ ...scale.page, reducedMotion: flag("reduced-motion") ? "reduce" : "no-preference" });
  if (engine === "firefox") await page.setViewportSize({ width: vw, height: vh });
  page.on("console", (m) => {
    r.logs.push(m.text());
    const noise = reloading && UNLOAD_NOISE.test(m.text());
    if (m.type() === "error" && !noise) r.errors.push(`console: ${m.text()}`);
    else if (m.type() === "warning") r.warnings.push(m.text());
  });
  page.on("pageerror", (e) => r.errors.push(`page: ${e.message}`));
  page.on("response", (res) => {
    if (res.status() >= 400) r.http.push(`${res.status()} ${res.url()}`);
    if (res.url().endsWith(".wasm") && !(res.headers()["content-type"] ?? "").includes("application/wasm")) {
      r.errors.push(`wasm served as ${res.headers()["content-type"]}`);
    }
  });

  try {
    await page.goto(url);
    const ready = await waitReady(page);
    r.startup = ready;
    if (ready.state !== "ready") throw new Error(`shell state ${ready.state}`);
    r.page = await page.evaluate("({ width: innerWidth, height: innerHeight, dpr: devicePixelRatio })");
    if (r.page.dpr !== dpr) r.errors.push(`page has devicePixelRatio ${r.page.dpr}, wanted ${dpr}`);
    r.backend = await page.evaluate(PROBE_BACKEND);
    r.audioBeforeGesture = await page.evaluate(AUDIO);
    await clickPlay(page);
    await page.waitForTimeout(300);
    r.audioAfterGesture = await page.evaluate(AUDIO);
    r.frameMs = await page.evaluate(FRAME_TIMES);
    const box = await page.locator("canvas").first().boundingBox();
    const at = ([x, y]) => [box.x + x, box.y + y];

    for (const s of steps) {
      if ("key" in s) await page.keyboard.press(s.key);
      else if ("click" in s) { const [x, y] = at(s.click); await page.mouse.click(x, y, { button: s.button ?? "left" }); }
      else if ("move" in s) { const [x, y] = at(s.move); await page.mouse.move(x, y); }
      else if ("wheel" in s) { if (s.at) { const [x, y] = at(s.at); await page.mouse.move(x, y); } await page.mouse.wheel(s.wheel[0], s.wheel[1]); }
      else if ("wait" in s) await page.waitForTimeout(s.wait);
      else if ("until" in s) await page.waitForFunction(s.until, null, { timeout: s.timeout ?? 30000 });
      else if ("frames" in s) await page.evaluate((n) => new Promise((res) => { let i = 0; const f = () => (++i >= n ? res() : requestAnimationFrame(f)); requestAnimationFrame(f); }), s.frames);
      else if ("shot" in s) { const p = join(dir, `${s.shot}.png`); await page.screenshot({ path: p }); r.shots.push(p); }
      else if ("probe" in s) r.probes[s.probe] = await page.evaluate(s.eval);
      else if ("expectLog" in s) {
        const re = new RegExp(s.expectLog);
        if (!r.logs.some((l) => re.test(l))) r.errors.push(`expectLog: no console message matches /${s.expectLog}/`);
      }
      else if ("reload" in s) { if (s.reload) { reloading = true; await page.reload(); await waitReady(page); reloading = false; await clickPlay(page); } }
      else if ("loseContext" in s) {
        if (s.loseContext) {
        const lost = await page.evaluate(`(() => { const gl = document.querySelector("canvas").getContext("webgl2");
          const ext = gl && gl.getExtension("WEBGL_lose_context"); if (!ext) return "no WEBGL_lose_context"; ext.loseContext(); return "lost"; })()`);
        await page.waitForTimeout(500);
        r.probes.contextLoss = lost === "lost" ? await page.evaluate(STATE) : lost;
        }
      }
      else throw new Error(`unknown step ${JSON.stringify(s)}`);
    }
  } catch (e) {
    r.errors.push(`run: ${e.message.split("\n")[0]}`);
    await page.screenshot({ path: join(dir, "failure.png") }).catch(() => {});
  }
  await browser.close();
  return r;
}

// --- all runs + comparison ---------------------------------------------------------------------
const results = [];
for (const engine of browsers) for (const dpr of dprs) results.push(await run(engine, dpr));
server?.close();

const probeNames = [...new Set(results.flatMap((r) => Object.keys(r.probes)))];
const diffs = {};
for (const p of probeNames) {
  const seen = new Map(results.map((r) => [r.run, JSON.stringify(r.probes[p])]));
  if (new Set(seen.values()).size > 1) diffs[p] = Object.fromEntries(seen);
}

await mkdir(outDir, { recursive: true });
await writeFile(join(outDir, "report.json"), JSON.stringify({ url, steps, results, diffs }, null, 2));

let failed = Object.keys(diffs).length > 0;
for (const r of results) {
  const bad = r.errors.length > 0 || r.http.length > 0;
  failed ||= bad;
  console.log(`\n## ${r.run}: ${bad ? "FAIL" : "ok"}`);
  if (r.startup) console.log(`startup: ${r.startup.state} after ${r.startup.ms} ms`);
  if (r.backend) console.log(`backend: webgl2=${r.backend.webgl2} renderer=${r.backend.renderer} canvases=${r.backend.canvases} webgpuApi=${r.backend.webgpuApi} webAudioApi=${r.backend.webAudioApi}`);
  if (r.frameMs) console.log(`frame ms: median ${r.frameMs.median}, p95 ${r.frameMs.p95}`);
  // Automated browsers skip the autoplay rule, so "running" before the gesture is expected here;
  // the unlock itself is a by-hand check. An empty list means no AudioContext was created.
  if (r.audioBeforeGesture) console.log(`audio contexts: before gesture ${JSON.stringify(r.audioBeforeGesture)}, after ${JSON.stringify(r.audioAfterGesture)} (autoplay rule not enforced under automation)`);
  for (const e of r.errors) console.log(`ERROR ${e}`);
  for (const h of r.http) console.log(`HTTP  ${h}`);
  if (r.warnings.length) console.log(`warnings: ${r.warnings.length} (see report.json)`);
  if (Object.keys(r.probes).length) console.log(`probes: ${JSON.stringify(r.probes)}`);
  if (r.shots.length) console.log(`shots: ${r.shots.join(", ")}`);
}
console.log(Object.keys(diffs).length ? `\nPROBES DIFFER:\n${JSON.stringify(diffs, null, 2)}` : "\nprobes: identical across runs");
console.log(`report: ${join(outDir, "report.json")}`);
process.exit(failed ? 1 : 0);
