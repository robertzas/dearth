// Behavioural tests for the generated PWA service worker and boot hooks:
//
//   node tool/test_web_sw.mjs
//
// Stubs Cache Storage and fetch so the generated sw.js runs unmodified in a
// VM: API/auth/token bypass, precache-only cache-first, lazy runtime caching,
// navigation fallback, cache-clear message, bounded/content-hashed precache,
// and deferred service-worker registration after Flutter's first frame.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const finish = join(root, 'tool', 'web_finish.mjs');
const bootPath = join(root, 'apps', 'dearth_app', 'web', 'dearth_boot.js');
const SCOPE = 'https://dearth.test/';

function makeBuild(dir) {
  const pinned = readFileSync(join(root, 'tool/fonts/web_fallback.sha256'), 'utf8')
    .trim()
    .split('\n')
    .map((l) => l.split(/\s+/)[1]);
  const files = {
    'index.html': '<html><body>a</body></html>',
    'dearth_boot.js': '/* boot */',
    'flutter_bootstrap.js': '/* bootstrap */',
    'manifest.json': '{"name":"Dearth"}',
    'favicon.png': 'icon',
    'main.dart.js': `/* app */\n${pinned.join('\n')}`,
    'main.dart.mjs': 'export default 1;',
    'main.dart.wasm': 'wasm',
    'main.dart_module0.wasm': 'module',
    'canvaskit/skwasm.js': '/* skwasm */',
    'canvaskit/skwasm.wasm': 'skwasm',
    'canvaskit/canvaskit.js': '/* ck */',
    'canvaskit/canvaskit.wasm': 'ck',
    'sqlite3.wasm': 'sqlite',
    'drift_worker.js': '/* worker */',
    'assets/FontManifest.json': JSON.stringify([
      { family: 'MaterialIcons', fonts: [{ asset: 'fonts/MaterialIcons-Regular.otf' }] },
      { family: 'Roboto', fonts: [{ asset: 'fonts/fallback/Roboto-Regular.ttf' }] },
      { family: 'packages/dearth_ui/PlusJakartaSans', fonts: [{ asset: 'packages/dearth_ui/assets/fonts/PlusJakartaSans.ttf' }] },
    ]),
    'assets/fonts/MaterialIcons-Regular.otf': 'icon font',
    'assets/fonts/fallback/Roboto-Regular.ttf': 'engine font',
    'assets/AssetManifest.bin.json': '{}',
    'assets/packages/dearth_ui/assets/fonts/PlusJakartaSans.ttf': 'app font',
    'assets/packages/dearth_ui/assets/fonts/Fredoka.ttf': 'app font',
    'assets/lazy.bin': 'lazy',
    'assets/sounds/voice.mp3': 'mp3',
    'icons/Icon-192.png': 'png',
  };
  for (const path of pinned) files[`fonts/${path}`] = 'font';
  for (const [rel, content] of Object.entries(files)) {
    const file = join(dir, rel);
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(file, content);
  }
  return files;
}

function runFinish(dir) {
  const result = spawnSync(process.execPath, [finish, dir], { encoding: 'utf8' });
  assert.equal(result.status, 0, `web_finish failed:\n${result.stdout}\n${result.stderr}`);
  return readFileSync(join(dir, 'sw.js'), 'utf8');
}

function parseSw(code) {
  const version = /const VERSION = '([^']+)';/.exec(code)?.[1];
  const raw = /const PRECACHE = (\[[^\n]*\]);/.exec(code)?.[1];
  assert.ok(version, 'sw.js has a version');
  assert.ok(raw, 'sw.js has a precache list');
  const precache = JSON.parse(raw);
  assert.ok(Array.isArray(precache));
  return { version, precache };
}

function loadWorker(code) {
  const listeners = new Map();
  const cacheMap = new Map();
  const flags = { skipped: false, claimed: false };
  const keyFor = (req) => new URL(typeof req === 'string' ? req : req.url, SCOPE).toString();
  const makeCache = () => {
    const entries = new Map();
    return {
      async match(req) {
        const hit = entries.get(keyFor(req));
        return hit ? hit.clone() : undefined;
      },
      async put(req, res) {
        entries.set(keyFor(req), res.clone());
      },
      async delete(req) {
        return entries.delete(keyFor(req));
      },
    };
  };
  const caches = {
    async open(name) {
      let cache = cacheMap.get(name);
      if (!cache) {
        cache = makeCache();
        cacheMap.set(name, cache);
      }
      return cache;
    },
    async keys() {
      return [...cacheMap.keys()];
    },
    async delete(name) {
      return cacheMap.delete(name);
    },
  };
  const fetchCalls = [];
  let fetchHandler = async (input) => {
    const url = typeof input === 'string' ? input : input.url;
    return new Response(`network:${new URL(url).pathname}`, { status: 200 });
  };
  const self = {
    registration: { scope: SCOPE },
    location: new URL(`${SCOPE}sw.js`),
    addEventListener(type, fn) {
      listeners.set(type, fn);
    },
    async skipWaiting() {
      flags.skipped = true;
    },
    clients: {
      async claim() {
        flags.claimed = true;
      },
    },
  };
  const sandbox = {
    self,
    caches,
    fetch: async (input, init) => {
      const url = typeof input === 'string' ? input : input.url;
      fetchCalls.push({ url, init });
      return fetchHandler(input, init);
    },
    URL,
    Request,
    Response,
    Headers,
    console,
    setTimeout,
    clearTimeout,
    Promise,
  };
  vm.createContext(sandbox);
  vm.runInContext(code, sandbox);

  const worker = {
    listeners,
    caches,
    cacheMap,
    fetchCalls,
    flags,
    setFetch(fn) {
      fetchHandler = fn;
    },
    async install() {
      let wait;
      listeners.get('install')({ waitUntil(p) { wait = p; } });
      assert.ok(wait, 'install calls waitUntil');
      await wait;
    },
    async activate() {
      let wait;
      listeners.get('activate')({ waitUntil(p) { wait = p; } });
      assert.ok(wait, 'activate calls waitUntil');
      await wait;
    },
    async message(data) {
      let wait;
      let reply;
      const port = { postMessage(m) { reply = m; } };
      listeners.get('message')({ data, ports: [port], waitUntil(p) { wait = p; } });
      if (wait) await wait;
      return reply;
    },
    dispatch(target, { method = 'GET', mode = 'cors', headers = {} } = {}) {
      const request = { url: new URL(target, SCOPE).toString(), method, mode, headers: new Headers(headers) };
      let response;
      const waits = [];
      listeners.get('fetch')({
        request,
        respondWith(p) { response = p; },
        waitUntil(p) { waits.push(p); },
      });
      return { responded: response !== undefined, response, waits };
    },
  };
  return worker;
}

test('web_finish precaches only the app shell and pinned fonts and hashes all build content', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'dearth-web-sw-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const files = makeBuild(dir);
  const sw = runFinish(dir);
  const { version, precache } = parseSw(sw);
  const fallbackFonts = Object.keys(files).filter((f) => f.startsWith('fonts/'));
  const appFonts = Object.keys(files).filter((f) => f.endsWith('.ttf'));

  // Critical shell files and pinned/app fonts are precached; lazy assets and
  // sounds are not.
  for (const required of [
    'index.html',
    'dearth_boot.js',
    'flutter_bootstrap.js',
    'main.dart.js',
    'main.dart.mjs',
    'main.dart.wasm',
    'main.dart_module0.wasm',
    'sqlite3.wasm',
    'drift_worker.js',
    'assets/fonts/MaterialIcons-Regular.otf',
    'assets/fonts/fallback/Roboto-Regular.ttf',
    ...fallbackFonts,
    ...appFonts,
  ]) {
    assert.ok(precache.includes(required), `precache includes ${required}`);
  }
  assert.ok(fallbackFonts.some((f) => f.includes('/notocoloremoji/')), 'fixture has emoji fallback fonts');
  assert.ok(!precache.includes('assets/lazy.bin'), 'lazy asset not precached');
  assert.ok(!precache.includes('assets/sounds/voice.mp3'), 'sound not precached');
  assert.ok(!precache.includes('icons/Icon-192.png'), 'manifest icon not in the precache');
  assert.ok(precache.length <= 48, `precache is bounded (got ${precache.length})`);
  assert.ok(!precache.includes('sw.js'));
  assert.ok(!precache.some((f) => /\.(br|gz|map|symbols)$/.test(f)));
  // A rebuild must not leave old compressed sw.js sidecars that the Hub
  // could serve ahead of the freshly written worker.
  runFinish(dir);
  assert.equal(existsSync(join(dir, 'sw.js.br')), false);
  assert.equal(existsSync(join(dir, 'sw.js.gz')), false);

  // An equal-size content change still changes the version (content hash).
  const index = join(dir, 'index.html');
  writeFileSync(index, '<html><body>b</body></html>');
  const changed = parseSw(runFinish(dir));
  assert.equal(changed.precache.length, precache.length);
  assert.notEqual(changed.version, version);

  // A same-size change in a lazily cached asset also invalidates the cache.
  const lazy = join(dir, 'assets/lazy.bin');
  writeFileSync(lazy, 'LAZY');
  assert.equal(readFileSync(lazy).length, 'lazy'.length);
  const changedLazy = parseSw(runFinish(dir));
  assert.notEqual(changedLazy.version, changed.version);
});

test('web_finish rejects a pinned non-emoji fallback font the engine no longer asks for', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'dearth-web-sw-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  makeBuild(dir);
  const pinned = readFileSync(join(root, 'tool/fonts/web_fallback.sha256'), 'utf8')
    .trim()
    .split('\n')
    .map((l) => l.split(/\s+/)[1]);
  const dropped = pinned.find((f) => !f.startsWith('notocoloremoji/'));
  assert.ok(dropped, 'pinned list has a non-emoji font');
  const mainJs = join(dir, 'main.dart.js');
  writeFileSync(mainJs, readFileSync(mainJs, 'utf8').replace(dropped, ''));
  const result = spawnSync(process.execPath, [finish, dir], { encoding: 'utf8' });
  assert.notEqual(result.status, 0, 'web_finish fails when a pinned fallback font is no longer requested');
  assert.match(result.stderr, new RegExp(`not asked for any more: ${dropped.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&')}`));
});

test('sw.js: API, auth, token, worker and cross-origin requests bypass the worker', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'dearth-web-sw-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  makeBuild(dir);
  const { version } = parseSw(runFinish(dir));
  const worker = loadWorker(readFileSync(join(dir, 'sw.js'), 'utf8'));
  void version;
  for (const target of [
    '/api/health',
    '/api/blobs/abc?t=secret',
    '/main.dart.js?t=secret',
    '/main.dart.js?v=2',
    '/sw.js',
    'https://other.test/main.dart.js',
  ]) {
    const res = worker.dispatch(target);
    assert.equal(res.responded, false, `bypass ${target}`);
  }
  for (const target of ['/main.dart.js', '/dearth_boot.js', '/index.html']) {
    const res = worker.dispatch(target, { headers: { Authorization: 'Bearer secret' } });
    assert.equal(res.responded, false, `auth bypass ${target}`);
  }
  assert.equal(worker.dispatch('/api/health', { method: 'POST' }).responded, false);
  assert.equal(worker.fetchCalls.length, 0);
});

test('sw.js: install precaches only the shell, without cache:reload duplicates', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'dearth-web-sw-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  makeBuild(dir);
  const code = runFinish(dir);
  const { version, precache } = parseSw(code);
  const worker = loadWorker(code);
  await worker.install();
  assert.ok(worker.flags.skipped);
  assert.deepEqual(
    worker.fetchCalls.map((c) => new URL(c.url).pathname.slice(1)).sort(),
    [...precache].sort(),
  );
  assert.ok(worker.fetchCalls.every((c) => c.init?.cache !== 'reload'), 'no forced reload fetches');
  const cache = await worker.caches.open(`dearth-${version}`);
  for (const rel of precache) {
    const hit = await cache.match(new URL(rel, SCOPE).toString());
    assert.ok(hit, `cached ${rel}`);
  }
  // Reinstalling the same version reuses the cached shell: no new fetches.
  const before = worker.fetchCalls.length;
  await worker.install();
  assert.equal(worker.fetchCalls.length, before);
});

test('sw.js: only precached static files are cache-first; other assets cache lazily', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'dearth-web-sw-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  makeBuild(dir);
  const code = runFinish(dir);
  const { version, precache } = parseSw(code);
  assert.ok(precache.includes('main.dart.js'));
  assert.ok(!precache.includes('assets/lazy.bin'));
  const worker = loadWorker(code);
  await worker.install();
  await worker.activate();
  assert.ok(worker.flags.claimed);

  // Immutable precached shell file: served from cache, no network call.
  worker.fetchCalls.length = 0;
  let res = worker.dispatch('/favicon.png');
  assert.equal(res.responded, true);
  assert.equal(await (await res.response).text(), 'network:/favicon.png');
  assert.equal(worker.fetchCalls.length, 0);

  // Pinned fallback fonts and app font assets render offline from the cache.
  const font = precache.find((f) => f.startsWith('fonts/'));
  const appFont = precache.find((f) => f.endsWith('.ttf'));
  assert.ok(font && appFont, 'fonts are precached');
  for (const path of [`/${font}`, `/${appFont}`]) {
    res = worker.dispatch(path);
    assert.equal(res.responded, true);
    assert.ok((await (await res.response).text()).includes('font'), `${path} served from cache`);
    assert.equal(worker.fetchCalls.length, 0, `${path} did not hit the network`);
  }

  // Non-precached static asset: network first, then cached for offline.
  worker.fetchCalls.length = 0;
  res = worker.dispatch('/assets/lazy.bin');
  assert.equal(res.responded, true);
  assert.equal(await (await res.response).text(), 'network:/assets/lazy.bin');
  assert.equal(worker.fetchCalls.length, 1);
  worker.setFetch(async () => {
    throw new TypeError('offline');
  });
  res = worker.dispatch('/assets/lazy.bin');
  assert.equal(await (await res.response).text(), 'network:/assets/lazy.bin');

  // A cache-first entry for a strict subset: unknown files still hit network.
  worker.fetchCalls.length = 0;
  worker.setFetch(async () => new Response('fresh', { status: 200 }));
  res = worker.dispatch('/assets/other.bin');
  assert.equal(await (await res.response).text(), 'fresh');
  assert.equal(worker.fetchCalls.length, 1);
});

test('sw.js: stale boot files revalidate network-first and refresh the cache', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'dearth-web-sw-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  makeBuild(dir);
  const code = runFinish(dir);
  const { version } = parseSw(code);
  const worker = loadWorker(code);
  await worker.install();
  await worker.activate();
  const cache = await worker.caches.open(`dearth-${version}`);
  const bootFiles = ['dearth_boot.js', 'flutter_bootstrap.js', 'manifest.json'];
  for (const rel of bootFiles) {
    await cache.put(new URL(rel, SCOPE).toString(), new Response(`stale:${rel}`, { status: 200 }));
  }
  worker.setFetch(async (input) => {
    const path = new URL(typeof input === 'string' ? input : input.url).pathname;
    return new Response(`fresh:${path}`, { status: 200 });
  });
  worker.fetchCalls.length = 0;
  for (const rel of bootFiles) {
    const before = worker.fetchCalls.length;
    const res = worker.dispatch(`/${rel}`);
    assert.equal(res.responded, true, `${rel} handled`);
    assert.equal(await (await res.response).text(), `fresh:/${rel}`, `${rel} is network-first`);
    assert.equal(worker.fetchCalls.length, before + 1, `${rel} went to network`);
  }
  worker.setFetch(async () => {
    throw new TypeError('offline');
  });
  for (const rel of bootFiles) {
    const res = worker.dispatch(`/${rel}`);
    assert.equal(await (await res.response).text(), `fresh:/${rel}`, `${rel} falls back to the refreshed cache`);
  }
});

test('sw.js: unversioned main entry points revalidate network-first after a release', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'dearth-web-sw-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  makeBuild(dir);
  const code = runFinish(dir);
  const { version, precache } = parseSw(code);
  const worker = loadWorker(code);
  await worker.install();
  await worker.activate();
  const cache = await worker.caches.open(`dearth-${version}`);
  const entries = ['main.dart.js', 'main.dart.mjs', 'main.dart.wasm', 'main.dart_module0.wasm'];
  for (const rel of entries) {
    assert.ok(precache.includes(rel), `${rel} stays precached for offline boot`);
    await cache.put(new URL(rel, SCOPE).toString(), new Response(`stale:${rel}`, { status: 200 }));
  }
  worker.setFetch(async (input) => {
    const path = new URL(typeof input === 'string' ? input : input.url).pathname;
    return new Response(`fresh:${path}`, { status: 200 });
  });
  // A navigation gets the new index.html from the server...
  let res = worker.dispatch('/calendar', { mode: 'navigate' });
  assert.equal(await (await res.response).text(), 'fresh:/calendar');
  // ...and every main entry must come from the network, not the old cache.
  for (const rel of entries) {
    worker.fetchCalls.length = 0;
    res = worker.dispatch(`/${rel}`);
    assert.equal(res.responded, true, `${rel} handled`);
    assert.equal(await (await res.response).text(), `fresh:/${rel}`, `${rel} is network-first`);
    assert.equal(worker.fetchCalls.length, 1, `${rel} hit the network`);
  }
  // Offline, the updated cache still boots the app.
  worker.setFetch(async () => {
    throw new TypeError('offline');
  });
  for (const rel of entries) {
    res = worker.dispatch(`/${rel}`);
    assert.equal(await (await res.response).text(), `fresh:/${rel}`, `${rel} falls back to updated cache`);
  }
});

test('sw.js: activate removes old dearth caches and keeps unrelated caches', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'dearth-web-sw-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  makeBuild(dir);
  const code = runFinish(dir);
  const { version } = parseSw(code);
  const worker = loadWorker(code);
  await worker.caches.open('dearth-old');
  await worker.caches.open('other-app-cache');
  await worker.caches.open(`dearth-${version}`);
  await worker.activate();
  assert.ok(worker.flags.claimed);
  const keys = await worker.caches.keys();
  assert.ok(!keys.includes('dearth-old'), 'old dearth cache deleted');
  assert.ok(keys.includes('other-app-cache'), 'unrelated cache kept');
  assert.ok(keys.includes(`dearth-${version}`), 'current cache kept');
});

test('sw.js: navigation is network-first and falls back to the cached shell offline', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'dearth-web-sw-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  makeBuild(dir);
  const code = runFinish(dir);
  const worker = loadWorker(code);
  await worker.install();

  worker.setFetch(async () => {
    throw new TypeError('offline');
  });
  // Offline before any controlled navigation: the precached index.html is
  // the shell fallback.
  let res = worker.dispatch('/calendar', { mode: 'navigate' });
  assert.equal(res.responded, true);
  assert.equal(await (await res.response).text(), 'network:/index.html');

  // Online navigation refreshes the fallback to what the server sent now.
  worker.setFetch(async (input) => new Response(`page:${new URL(typeof input === 'string' ? input : input.url).pathname}`, { status: 200 }));
  res = worker.dispatch('/calendar', { mode: 'navigate' });
  assert.equal(await (await res.response).text(), 'page:/calendar');
  worker.setFetch(async () => {
    throw new TypeError('offline');
  });
  res = worker.dispatch('/calendar', { mode: 'navigate' });
  assert.equal(await (await res.response).text(), 'page:/calendar');
});

test('sw.js: dearth-clear-caches message clears only dearth caches and replies', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'dearth-web-sw-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  makeBuild(dir);
  const code = runFinish(dir);
  const worker = loadWorker(code);
  await worker.caches.open('dearth-old');
  await worker.caches.open('dearth-current');
  await worker.caches.open('other-app-cache');

  assert.equal(await worker.message({ type: 'ignored' }), undefined);
  const reply = await worker.message({ type: 'dearth-clear-caches' });
  assert.equal(reply.ok, true);
  assert.deepEqual(await worker.caches.keys(), ['other-app-cache']);
});

test('dearth_boot.js: registers the worker only after flutter-first-frame and idle', async () => {
  const listeners = new Map();
  const registered = [];
  const idleCalls = [];
  const timeouts = [];
  let seq = 0;
  const consoleStub = { warn() {} };
  const window = {
    addEventListener(type, fn) {
      const list = listeners.get(type) ?? [];
      list.push(fn);
      listeners.set(type, list);
    },
    dispatchEvent() {},
    requestIdleCallback(fn, opts) {
      idleCalls.push({ fn, opts });
      return ++seq;
    },
    setTimeout(fn, ms) {
      timeouts.push({ fn, ms });
      return ++seq;
    },
    console: consoleStub,
  };
  const sandbox = {
    window,
    document: { getElementById: () => null },
    navigator: {
      serviceWorker: {
        register(url) {
          registered.push(url);
          return Promise.resolve();
        },
      },
      storage: { persist: () => Promise.resolve(true) },
    },
    setTimeout(fn, ms) {
      timeouts.push({ fn, ms });
      return ++seq;
    },
    clearTimeout() {},
    console: consoleStub,
    Promise,
  };
  vm.createContext(sandbox);
  vm.runInContext(readFileSync(bootPath, 'utf8'), sandbox);

  // Nothing on load, and no load listener at all.
  assert.equal(listeners.get('load')?.length ?? 0, 0);
  for (const fn of listeners.get('load') ?? []) fn();
  assert.deepEqual(registered, []);
  assert.equal(idleCalls.length, 0);

  // First frame schedules an idle callback rather than registering directly.
  for (const fn of listeners.get('flutter-first-frame') ?? []) fn();
  for (const fn of listeners.get('flutter-first-frame') ?? []) fn();
  assert.deepEqual(registered, []);
  assert.equal(idleCalls.length, 1);
  assert.equal(idleCalls[0].opts.timeout, 4000);
  idleCalls[0].fn();
  await Promise.resolve();
  assert.deepEqual(registered, ['sw.js']);
});

test('dearth_boot.js: falls back to a timer when requestIdleCallback is unavailable', async () => {
  const listeners = new Map();
  const registered = [];
  const timeouts = [];
  let seq = 0;
  const consoleStub = { warn() {} };
  const window = {
    addEventListener(type, fn) {
      const list = listeners.get(type) ?? [];
      list.push(fn);
      listeners.set(type, list);
    },
    dispatchEvent() {},
    setTimeout(fn, ms) {
      timeouts.push({ fn, ms });
      return ++seq;
    },
    console: consoleStub,
  };
  const sandbox = {
    window,
    document: { getElementById: () => null },
    navigator: {
      serviceWorker: {
        register(url) {
          registered.push(url);
          return Promise.resolve();
        },
      },
      storage: { persist: () => Promise.resolve(true) },
    },
    setTimeout(fn, ms) {
      timeouts.push({ fn, ms });
      return ++seq;
    },
    clearTimeout() {},
    console: consoleStub,
    Promise,
  };
  vm.createContext(sandbox);
  vm.runInContext(readFileSync(bootPath, 'utf8'), sandbox);
  for (const fn of listeners.get('flutter-first-frame') ?? []) fn();
  assert.deepEqual(registered, []);
  assert.equal(timeouts.length, 1);
  assert.ok(timeouts[0].ms > 0);
  timeouts[0].fn();
  await Promise.resolve();
  assert.deepEqual(registered, ['sw.js']);
});
