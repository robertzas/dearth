import { Browser, expect, Page, test, type WebSocketRoute } from '@playwright/test';
import { expectText, goTo, listItem, pairPage, pairedPage, replaceText, scrollTo, tap, textOf, tid, tids, typeInto, wallPage } from './helpers';

test.describe('Sync', () => {
  test('§8.4 FR-LIST-01: a change on one display appears on another within seconds', async ({ browser, baseURL }, info) => {
    test.skip(info.project.name !== 'wall-l', 'multi-device sync runs once');
    const a = await pairedPage(browser, baseURL!);
    const b = await pairedPage(browser, baseURL!);
    await goTo(a, 'lists');
    await goTo(b, 'lists');
    const name = `Sync check ${Date.now() % 100000}`;
    await typeInto(a, 'list.add', name);
    await a.keyboard.press('Enter');
    await expect(listItem(a, name)).toBeVisible();
    await expect(listItem(b, name)).toBeVisible({ timeout: 10_000 });
    // And back: B checks it off, A sees it move to the checked fold.
    await tap(listItem(b, name));
    await expect(listItem(a, name)).toHaveCount(0, { timeout: 10_000 });
  });

  test('FR-ADM-01 / SPEC §9.2: a grown-up removes another display; it says so at once and pairs again', async ({ browser, baseURL }, info) => {
    test.skip(info.project.name !== 'wall-l', 'multi-device journeys run once');
    const a = await pairedPage(browser, baseURL!);
    const name = `Spare ${Date.now() % 100000}`;
    const b = await pairedPage(browser, baseURL!, name);
    await goTo(a, 'settings');
    // The section list is lazy and Hub & devices is past its fold on a wall: search for it.
    await typeInto(a, 'settings.search', 'pairing');
    await tap(tid(a, 'settings.nav.hub'));
    // The Hub lists every display paired in this run, two to a screen, and
    // only the rows near the fold are built: scroll down until the spare one is.
    let rowId = '';
    const { width, height } = a.viewportSize()!;
    await a.mouse.move(width * 0.6, height * 0.55);
    await expect
      .poll(async () => {
        for (const row of await tids(a, 'hub.device.').all()) {
          const id = (await row.getAttribute('flt-semantics-identifier')) ?? '';
          if (!id.endsWith('.remove') && (await textOf(row)).includes(name)) rowId = id;
        }
        if (rowId === '') await a.mouse.wheel(0, height * 0.4);
        return rowId;
      }, { timeout: 30_000 })
      .not.toBe('');
    await tap(await scrollTo(a, `${rowId}.remove`));
    await tap(tid(a, 'dialog.confirm.ok'));
    await expect(tid(a, rowId)).toHaveCount(0, { timeout: 15_000 });
    // The removed display stops acting paired: one screen, one way forward.
    await expect(tid(b, 'screen.unpaired')).toBeVisible({ timeout: 15_000 });
    await tap(tid(b, 'unpaired.pair'));
    // Straight to the connect form, the Hub filled in; the test Hub approves.
    await tap(tid(b, 'onboarding.connect'));
    await expect(tid(b, 'screen.home')).toBeVisible({ timeout: 60_000 });
  });

  test('FR-ADM-04: Settings → Updates shows the Hub’s version; a Hub without its updater only tells', async ({ browser, baseURL }, info) => {
    test.skip(info.project.name !== 'wall-l', 'Hub journeys run once');
    const a = await pairedPage(browser, baseURL!);
    await goTo(a, 'settings');
    // The section list is lazy and Updates is near its end: search for it.
    await typeInto(a, 'settings.search', 'updates');
    await tap(tid(a, 'settings.nav.updates'));
    await expectText(tid(a, 'updates.hub.status'), /Dearth Hub \S+/);
    await expect(tid(a, 'updates.hub.check')).toBeVisible();
    // The test Hub runs without the Watchtower beside it (compose.yml).
    await expect(tid(a, 'updates.hub.install')).toHaveCount(0);
    await expect(tid(a, 'updates.hub.mode.nightly')).toHaveCount(0);
  });

  test('OPS-1 / FR-CMP-01: a change made offline is queued and reaches the other display after reconnect', async ({ browser, baseURL }, info) => {
    test.skip(info.project.name !== 'wall-l', 'multi-device sync runs once');
    // Cut the sync WebSocket deterministically (context.setOffline leaves an
    // existing WebSocket open and can defer frames): route /api/sync, forward
    // to the real Hub while online, and close both live and new sockets while
    // offline. Restoring the route makes the app's reconnect real.
    const a = await wallPage(browser, baseURL!);
    let offline = false;
    const live: WebSocketRoute[] = [];
    await a.routeWebSocket(/\/api\/sync$/, (ws) => {
      if (offline) {
        void ws.close({ code: 1013, reason: 'offline-e2e' });
        return;
      }
      ws.connectToServer();
      live.push(ws);
    });
    await pairPage(a, baseURL!);
    const b = await pairedPage(browser, baseURL!);
    await goTo(a, 'lists');
    await goTo(b, 'lists');
    // Wait for the initial snapshot (seeded shopping list) and live socket
    // before cutting it, so the offline op is queued on a fully synced display.
    await expect(tid(a, 'lists.item.list-shopping')).toBeVisible({ timeout: 15_000 });
    await expect(tid(b, 'lists.item.list-shopping')).toBeVisible({ timeout: 15_000 });
    await expect.poll(() => live.length, { timeout: 15_000 }).toBeGreaterThan(0);
    offline = true;
    for (const ws of live.splice(0)) await ws.close({ code: 1013, reason: 'offline-e2e' });
    const name = `Offline note ${Date.now() % 100000}`;
    await typeInto(a, 'list.add', name);
    await a.keyboard.press('Enter');
    await expect(listItem(a, name)).toBeVisible();
    // The display reports offline/queued while the op stays in its outbox.
    await expectText(tid(a, 'nav.sync'), /Offline/, 15_000);
    await goTo(a, 'home');
    await expectText(tid(a, 'home.sync'), /Offline · 1 waiting/, 15_000);
    await goTo(a, 'lists');
    await expect(listItem(a, name)).toBeVisible();
    // B must not receive it while offline, held for a bounded interval.
    await b.waitForTimeout(1_500);
    await expect(listItem(b, name)).toHaveCount(0);
    offline = false;
    await expect(listItem(b, name)).toBeVisible({ timeout: 30_000 });
  });
});
