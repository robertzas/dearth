import { expect, test } from '@playwright/test';
import { openDemo, tid } from './helpers';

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

  // The Hub's headers isolate the page: the renderer gets its own thread and
  // the database Chrome's file storage.
  const { isolated, databases } = await page.evaluate(async () => ({
    isolated: crossOriginIsolated,
    databases: (await indexedDB.databases()).map((d) => d.name),
  }));
  expect(isolated).toBe(true);
  expect(databases).toEqual([]);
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

test('SPEC §12.10: a browser that already keeps the database in IndexedDB goes on with it', async ({ page }, info) => {
  test.skip(info.project.name !== 'wall-l', 'the same storage on every display');
  const storage: string[] = [];
  page.on('console', (m) => {
    const used = /WasmStorageImplementation\.(\w+)/.exec(m.text());
    if (used) storage.push(used[1]);
  });
  // The Hub as it was before it isolated the page.
  await page.route('**/*', async (route) => {
    const res = await route.fetch();
    const headers = res.headers();
    delete headers['cross-origin-opener-policy'];
    delete headers['cross-origin-embedder-policy'];
    await route.fulfill({ response: res, headers });
  });
  await openDemo(page);
  await expect(tid(page, 'screen.home').first()).toBeVisible();
  await expect.poll(() => storage).toEqual(['sharedIndexedDb']);

  await page.unrouteAll();
  await page.reload();
  await expect(tid(page, 'screen.home').first()).toBeVisible();
  expect(await page.evaluate(() => crossOriginIsolated)).toBe(true);
  await expect.poll(() => storage).toEqual(['sharedIndexedDb', 'sharedIndexedDb']);
});
