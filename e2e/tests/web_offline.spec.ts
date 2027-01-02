import { expect, test } from '@playwright/test';
import { expectText, openDemo, tid } from './helpers';

// Chrome itself finds no host but the test Hub: `page.route` would let a
// redirect through.
test.use({
  launchOptions: [
    async ({ launchOptions }, use) => {
      await use({ ...launchOptions, args: [...(launchOptions.args ?? []), '--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1'] });
    },
    { scope: 'worker' },
  ],
});

test('SPEC §12.10: the web app starts and draws its emoji with no internet, and arrives compressed', async ({ page, baseURL }, info) => {
  test.skip(info.project.name !== 'wall-l', 'the same files on every display');
  const outside: string[] = [];
  const fonts: string[] = [];
  const encodings = new Map<string, string | undefined>();
  page.on('request', (r) => {
    if (/^https?:/.test(r.url()) && !r.url().startsWith(baseURL!)) outside.push(r.url());
  });
  page.on('response', (r) => {
    const path = new URL(r.url()).pathname;
    if (path.startsWith('/fonts/') && r.ok()) fonts.push(path);
    encodings.set(path, r.headers()['content-encoding']);
  });

  await openDemo(page);
  await expect(tid(page, 'screen.home').first()).toBeVisible();
  await expect.poll(() => fonts.some((f) => f.includes('/notocoloremoji/'))).toBe(true);
  // Google's servers above all: the renderer and the fonts came from there.
  expect(outside).toEqual([]);

  // Chrome takes Brotli from 127.0.0.1, as over HTTPS.
  expect(encodings.get('/main.dart.wasm')).toBe('br');
  expect(encodings.get('/canvaskit/skwasm.wasm')).toBe('br');
  expect(encodings.has('/main.dart.js')).toBe(false);
});

test('OPS-1/SEC-9: the installed shell and pinned fonts reload offline and show Home', async ({ page, context, baseURL }, info) => {
  test.skip(info.project.name !== 'wall-l', 'the same files on every display');
  const outside: string[] = [];
  page.on('request', (r) => {
    if (/^https?:/.test(r.url()) && !r.url().startsWith(baseURL!)) outside.push(r.url());
  });

  // Online first visit: the app paints, then registers sw.js after the first
  // frame; wait for its install/activation to claim this page.
  await openDemo(page);
  await expect(tid(page, 'screen.home').first()).toBeVisible();
  await page.evaluate(async () => {
    await navigator.serviceWorker.ready;
  });
  await expect.poll(() => page.evaluate(() => Boolean(navigator.serviceWorker.controller)), { timeout: 30_000 }).toBe(true);

  const cached = await page.evaluate(async () => {
    const name = (await caches.keys()).find((k) => k.startsWith('dearth-'));
    if (!name) return [];
    const cache = await caches.open(name);
    return (await cache.keys()).map((r) => new URL(r.url).pathname);
  });
  expect(cached).toContain('/main.dart.wasm');
  const emojiFont = cached.find((p) => p.startsWith('/fonts/notocoloremoji/') && p.endsWith('.woff2'));
  expect(emojiFont, 'an emoji fallback font is precached').toBeTruthy();
  const appFonts = cached.filter((p) => p.startsWith('/assets/') && /\.(?:ttf|otf)$/.test(p));
  expect(appFonts.length, 'app font assets are precached').toBeGreaterThan(0);
  expect(cached).toContain('/assets/fonts/MaterialIcons-Regular.otf');
  expect(cached).toContain('/assets/fonts/fallback/Roboto-Regular.ttf');

  // Really offline, with Hub API calls aborted too: reload the same demo URL.
  await context.setOffline(true);
  await context.route('**/api/**', (route) => route.abort());
  await page.reload({ waitUntil: 'domcontentloaded' });
  await expect(tid(page, 'screen.home').first()).toBeVisible({ timeout: 90_000 });
  await expectText(tid(page, 'home.date'), 'Saturday, October 3');
  await expect.poll(() => page.evaluate(() => Boolean(navigator.serviceWorker.controller))).toBe(true);
  expect(outside).toEqual([]);

  // The page can still fetch its precached emoji/app fonts from the worker:
  // the woff2 magic proves a real glyph font, not a stale error response.
  const fonts = await page.evaluate(async (paths) => {
    const out = [];
    for (const path of paths) {
      try {
        const res = await fetch(path);
        const buf = new Uint8Array(await res.arrayBuffer());
        out.push({ path, ok: res.ok, bytes: buf.byteLength, magic: String.fromCharCode(...buf.slice(0, 4)) });
      } catch (e) {
        out.push({ path, ok: false, bytes: 0, magic: String(e) });
      }
    }
    return out;
  }, [emojiFont!, appFonts[0]]);
  for (const font of fonts) expect(font.ok && font.bytes > 1000, `${font.path}: ${JSON.stringify(font)}`).toBe(true);
  expect(fonts.find((f) => f.path === emojiFont)!.magic).toBe('wOF2');
});

test('SPEC §12.10: a browser without WebAssembly GC gets the JavaScript build on CanvasKit', async ({ page }, info) => {
  test.skip(info.project.name !== 'wall-l', 'the same files on every display');
  const loaded = new Set<string>();
  page.on('response', (r) => loaded.add(new URL(r.url()).pathname));
  // How Flutter's loader asks what the browser can do.
  await page.addInitScript(() => { WebAssembly.validate = () => false; });
  await openDemo(page);
  await expect(tid(page, 'screen.home').first()).toBeVisible();
  expect(loaded.has('/main.dart.js')).toBe(true);
  expect([...loaded].some((path) => path.endsWith('canvaskit.wasm'))).toBe(true);
  expect(loaded.has('/main.dart.wasm')).toBe(false);
});
