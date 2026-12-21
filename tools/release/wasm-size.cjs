#!/usr/bin/env node
// Size report for a .wasm file: largest sections, then raw / gzip / Brotli sizes as built and
// with custom sections (debug names, producers) removed, i.e. what `strip = true` or wasm-opt
// would save. Usage: node wasm-size.cjs <file.wasm> [--json]
// --json prints only {"rawBytes","gzipBytes","brotliBytes","strippedBrotliBytes"} (as built; stripped = custom sections removed).
const fs = require("fs");
const zlib = require("zlib");

const file = process.argv.slice(2).find((a) => !a.startsWith("--"));
const b = fs.readFileSync(file);
const NAMES = { 1: "type", 2: "import", 3: "function", 5: "memory", 6: "global", 7: "export", 9: "elem", 10: "code", 11: "data" };
let i = 8;
const leb = () => { let r = 0, s = 0, x; do { x = b[i++]; r |= (x & 0x7f) << s; s += 7; } while (x & 0x80); return r >>> 0; };
const sections = {};
const kept = [b.subarray(0, 8)];
while (i < b.length) {
  const start = i;
  const id = b[i++];
  const len = leb();
  const end = i + len;
  let name = NAMES[id] ?? `id${id}`;
  if (id === 0) { const n = leb(); name = `custom:${b.subarray(i, i + n).toString()}`; }
  else kept.push(b.subarray(start, end));
  sections[name] = (sections[name] ?? 0) + len;
  i = end;
}

const brotli = (buf) => zlib.brotliCompressSync(buf, { params: { [zlib.constants.BROTLI_PARAM_QUALITY]: 9 } }).length;
if (process.argv.includes("--json")) {
  console.log(JSON.stringify({
    rawBytes: b.length,
    gzipBytes: zlib.gzipSync(b, { level: 9 }).length,
    brotliBytes: brotli(b),
    strippedBrotliBytes: brotli(Buffer.concat(kept)),
  }));
  process.exit(0);
}

const mb = (n) => `${(n / 1048576).toFixed(1)} MB`;
const sizes = (buf) => `raw ${mb(buf.length)}, gzip ${mb(zlib.gzipSync(buf, { level: 9 }).length)}, brotli ${mb(brotli(buf))}`;

for (const [k, v] of Object.entries(sections).sort((x, y) => y[1] - x[1]).slice(0, 8)) console.log(`${k.padEnd(24)} ${mb(v)}`);
console.log(`as built:               ${sizes(b)}`);
console.log(`custom sections removed: ${sizes(Buffer.concat(kept))}`);
