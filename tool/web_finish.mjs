// Finishes a web build (tool/build_web.sh runs it):
//   1. checks that the fallback fonts beside the app are the ones this Flutter
//      engine asks for;
//   2. removes what no browser loads (a quarter of the web app in the Hub image was that);
//   3. writes a .br and a .gz beside every file that shrinks, for the Hub to
//      serve (hub/dearth_hub/lib/src/api/web_app.dart).
//
//   node tool/web_finish.mjs apps/dearth_app/build/web
import { existsSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { extname, join } from 'node:path';
import { promisify } from 'node:util';
import { brotliCompress, constants, gzip } from 'node:zlib';

const dir = process.argv[2];
if (!dir || !existsSync(join(dir, 'main.dart.js'))) {
  console.error('usage: node tool/web_finish.mjs <web build>');
  process.exit(2);
}

// The engine ships a large fallback table for many scripts; the build
// downloads and bundles only the fonts listed in web_fallback.sha256 (emoji,
// symbols and the few script glyphs this app uses). Every pinned path must
// still be requested by the engine and present in the build, and the engine
// must still ask for the emoji family; a Flutter upgrade that moves a pinned
// path fails here and says what to do.
const list = join(import.meta.dirname, 'fonts/web_fallback.sha256');
const pinned = readFileSync(list, 'utf8').trim().split('\n').map((l) => l.split(/\s+/)[1]);
const js = readFileSync(join(dir, 'main.dart.js'), 'utf8');
const needed = [...new Set(js.match(/\bnotocoloremoji\/v\d+\/[\w.-]+\.woff2/g) ?? [])];
const problems = [
  ...(needed.length ? [] : ['no emoji fallback font paths found in main.dart.js']),
  ...needed.filter((f) => !pinned.includes(f)).map((f) => `not in the list: ${f}`),
  ...pinned.filter((f) => !js.includes(f)).map((f) => `not asked for any more: ${f}`),
  ...pinned.filter((f) => !existsSync(join(dir, 'fonts', f))).map((f) => `not in the build: ${f}`),
];
if (problems.length) {
  console.error(`The web build's fallback fonts don't match this Flutter engine:\n  ${problems.join('\n  ')}`);
  console.error('Take the new paths from bin/cache/flutter_web_sdk/lib/_engine/engine/font_fallback_data.dart in the Flutter SDK,');
  console.error(`download each from https://fonts.gstatic.com/s/<path> and write its SHA-256 and path to ${list}.`);
  process.exit(1);
}

// What Flutter puts into every build and this app never asks for:
// - flutter_soloud's web files: sound on the web is WebAudio (lib/core/sound.dart);
// - two renderers that are opt-in (`enableWimp` and `preferWebParagraph` in the
//   config of web/flutter_bootstrap.js, which sets neither);
// - debug symbols and source maps.
const unused = [/^assets\/packages\/flutter_soloud\//, /^canvaskit\/(wimp\.|webparagraph\/)/, /\.(symbols|map)$/];
let dropped = 0;
for (const f of readdirSync(dir, { recursive: true }).map(String)) {
  const path = join(dir, f);
  if (!unused.some((u) => u.test(f.replaceAll('\\', '/'))) || !statSync(path).isFile()) continue;
  dropped += statSync(path).size;
  rmSync(path);
}

// Fonts in woff2, pictures and sound are compressed already.
const text = new Set(['.js', '.mjs', '.wasm', '.json', '.bin', '.ttf', '.otf', '.frag', '.svg', '.css', '']);
const br = promisify(brotliCompress);
const gz = promisify(gzip);
// Remove the previous build's worker and sidecars before compressing: a
// rebuild (`flutter build web` does not clear old files) would otherwise
// compress the *old* sw.js into sw.js.br/.gz and leave the Hub serving the
// stale compressed worker after the new one is written.
rmSync(join(dir, 'sw.js'), { force: true });
const files = readdirSync(dir, { recursive: true }).map((f) => join(dir, String(f))).filter((f) => statSync(f).isFile());
for (const f of files) if (/\.(br|gz)$/.test(f)) rmSync(f);
let count = 0, before = 0, after = 0;
await Promise.all(
  files.filter((f) => text.has(extname(f)) && statSync(f).size >= 1024).map(async (f) => {
    const raw = readFileSync(f);
    // Quality 11 saves another 12 % and takes 20 s for main.dart.js alone.
    const params = { [constants.BROTLI_PARAM_QUALITY]: 9, [constants.BROTLI_PARAM_SIZE_HINT]: raw.length };
    const [b, g] = await Promise.all([br(raw, { params }), gz(raw, { level: 9 })]);
    if (g.length > raw.length * 0.9) return;
    writeFileSync(`${f}.br`, b);
    writeFileSync(`${f}.gz`, g);
    count++, (before += raw.length), (after += b.length);
  }),
);
const mb = (n) => (n / 1e6).toFixed(1);
console.log(`left out ${mb(dropped)} MB that no browser loads`);
console.log(`compressed ${count} files: ${mb(before)} MB → ${mb(after)} MB (Brotli)`);

// 4. A small offline-first service worker (OPS-1): precache only the
// critical app shell and its pinned font files (never every asset or lazy
// file), serve navigations and mutable entry files network-first, precached
// static shell files cache-first, and cache other static assets lazily on
// first use. Generated with a hash of the template and every build file's
// content so even equal-size rebuilds invalidate the previous cache.
const swTemplate = readFileSync(join(import.meta.dirname, 'web_sw.template.js'), 'utf8');
const buildFiles = readdirSync(dir, { recursive: true })
  .map((f) => String(f).replaceAll('\\', '/'))
  .filter((f) => !/\.(br|gz|map|symbols)$/.test(f) && f !== 'sw.js' && f !== 'flutter_service_worker.js' && statSync(join(dir, f)).isFile())
  .sort();
// What is needed to boot the app and paint its first frame: a few dozen files
// at most. Everything else (sounds, images, lazy assets) is cached on first
// use by the worker's runtime cache in tool/web_sw.template.js.
const shellPatterns = [
  /^index\.html$/,
  /^dearth_boot\.js$/,
  /^flutter_bootstrap\.js$/,
  /^manifest\.json$/,
  /^favicon\.png$/,
  /^main\.dart(?:\.[0-9a-f]+)?\.(?:js|mjs|wasm)$/,
  /^main\.dart_module\d+.*\.(?:wasm|mjs)$/,
  /^canvaskit\/(?:chromium\/)?canvaskit\.(?:js|wasm)$/,
  /^canvaskit\/skwasm(?:_heavy)?\.(?:js|wasm)$/,
  /^sqlite3\.wasm$/,
  /^drift_worker\.js$/,
  /^assets\/FontManifest\.json$/,
  /^assets\/AssetManifest\.(?:bin(?:\.json)?|json)$/,
];
// The pinned fallback fonts (emoji and the symbols the app draws) and the
// app's own font assets load at or right after the first frame, before a
// worker registered on flutter-first-frame can control the page. Include
// them in the bounded shell precache so the first offline reload still has
// every glyph; the pinned set is bounded by tool/fonts/web_fallback.sha256
// and the app font pattern only matches bundled dearth_ui/app fonts.
// Everything else (sounds, pictures, lazy assets) stays runtime-cached.
const pinnedFonts = new Set(pinned.map((f) => `fonts/${f}`));
const appFontPattern = /^assets\/(?:assets|packages\/dearth_ui\/assets)\/fonts\/[\w.-]+\.(?:ttf|otf)$/;
// Bundled Flutter engine fonts (MaterialIcons, Roboto) are named in
// FontManifest.json and load before a worker can control the page too.
const bundledFonts = new Set();
const manifestPath = join(dir, 'assets/FontManifest.json');
if (existsSync(manifestPath)) {
  try {
    for (const family of JSON.parse(readFileSync(manifestPath, 'utf8'))) {
      for (const font of family.fonts ?? []) {
        if (typeof font.asset === 'string') bundledFonts.add(`assets/${font.asset.replace(/^assets\//, '')}`);
      }
    }
  } catch {
    // The build's own validation will fail elsewhere if the manifest is broken.
  }
}
const precache = buildFiles.filter(
  (f) => shellPatterns.some((re) => re.test(f)) || pinnedFonts.has(f) || appFontPattern.test(f) || bundledFonts.has(f),
);
const hash = createHash('sha256');
hash.update(swTemplate);
hash.update('\0');
for (const f of buildFiles) {
  hash.update(f);
  hash.update('\0');
  hash.update(readFileSync(join(dir, f)));
  hash.update('\0');
}
const swVersion = hash.digest('hex').slice(0, 16);
const sw = swTemplate.replace('__DEARTH_SW_VERSION__', swVersion).replace('__DEARTH_SW_PRECACHE__', JSON.stringify(precache));
writeFileSync(join(dir, 'sw.js'), sw);
console.log(`service worker sw.js v${swVersion}: ${precache.length} of ${buildFiles.length} files precached`);
