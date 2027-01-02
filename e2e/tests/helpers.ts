import { Browser, expect, Locator, Page, TestInfo } from '@playwright/test';

/** The UI clock for demo-mode tests: a Saturday morning (SPEC §16.3). */
export const NOW = '2026-10-03T08:30:00';

/** Semantics-identifier selector (the `tid()` contract, AGENTS.md rule 10). */
export const tid = (page: Page, id: string): Locator => page.locator(`[flt-semantics-identifier="${id}"]`);

/** Elements whose identifier starts with [prefix]. */
export const tids = (page: Page, prefix: string): Locator => page.locator(`[flt-semantics-identifier^="${prefix}"]`);

export const isPhone = (info: TestInfo): boolean => info.project.name === 'phone';
export const isWall = (info: TestInfo): boolean => info.project.name.startsWith('wall');

const screenFor = (route: string): string => {
  const first = route.replace(/^\//, '').split('/')[0];
  return first === '' ? 'screen.home' : `screen.${first}`;
};

/** Starts the app in local demo mode at [NOW] and waits for [route]. */
export async function openDemo(page: Page, route = '/', flags = ''): Promise<void> {
  await page.goto(`/?demo=1&e2e=1&now=${NOW}${flags ? `&${flags}` : ''}#${route}`);
  // Prefix: phones show a settings section as its own screen.settings.<id>.
  await expect(tids(page, screenFor(route)).first()).toBeVisible({ timeout: 90_000 });
}

/** A fresh desktop wall context at Home's usual 1920×1080 size. */
export async function wallPage(browser: Browser, baseURL: string): Promise<Page> {
  const ctx = await browser.newContext({ baseURL, viewport: { width: 1920, height: 1080 }, timezoneId: 'America/Denver' });
  return ctx.newPage();
}

/**
 * Pairs [page] as an admin display through a one-time enrollment code.
 * `DEARTH_AUTO_APPROVE` deliberately never mints admin devices (SEC-4), so
 * journeys that open admin-only settings (Hub & devices, Photos, Recipes) need
 * an admin pairing; this mirrors the first-display admin-password path.
 */
export async function pairPage(page: Page, baseURL: string, name?: string): Promise<void> {
  const label = name ?? `Display ${Date.now() % 100000}`;
  const password = process.env.DEARTH_E2E_ADMIN_PASSWORD ?? 'e2e-admin';
  const base = baseURL.replace(/\/+$/, '');
  const res = await fetch(`${base}/api/admin/enroll`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-dearth-admin': password },
    body: JSON.stringify({ name: label, role: 'kitchen', admin: true }),
  });
  if (!res.ok) throw new Error(`admin enrollment failed (${res.status}): ${await res.text()}`);
  const body = (await res.json()) as { code?: string };
  if (!body.code) throw new Error('admin enrollment returned no code');
  await page.goto('/?e2e=1&reset=1');
  await tap(tid(page, 'onboarding.hub'));
  if (name) await replaceText(page, 'onboarding.name', name);
  await typeInto(page, 'onboarding.code', body.code);
  await tap(tid(page, 'onboarding.code.use'));
  await expect(tid(page, 'screen.home')).toBeVisible({ timeout: 60_000 });
}

/** A wall display of its own, paired as an admin with the test Hub, at Home. */
export async function pairedPage(browser: Browser, baseURL: string, name?: string): Promise<Page> {
  const page = await wallPage(browser, baseURL);
  await pairPage(page, baseURL, name);
  return page;
}

/**
 * Taps like a finger would. Flutter hit-tests the pointer position itself, so
 * once the target is visible the click is dispatched at its centre even if an
 * empty semantics container overlaps it in the DOM.
 */
export async function tap(target: Locator): Promise<void> {
  const el = target.first();
  await el.waitFor({ state: 'visible' });
  // A previous tap can rebuild/reflow the sheet (e.g. a row disappears) or
  // scroll it; force:true skips Playwright's stability check, so wait until
  // the node's box stops moving before sending the pointer at its centre.
  const frame = () => el.page().evaluate(() => new Promise<void>((resolve) => requestAnimationFrame(() => resolve())));
  let last = await el.boundingBox();
  if (last) {
    let stable = 0;
    for (let i = 0; i < 20; i++) {
      await frame();
      const next = await el.boundingBox();
      if (!next) break;
      const same = Math.abs(next.x - last.x) < 0.5 && Math.abs(next.y - last.y) < 0.5 && Math.abs(next.width - last.width) < 0.5 && Math.abs(next.height - last.height) < 0.5;
      stable = same ? stable + 1 : 0;
      last = next;
      if (stable >= 2) break;
    }
  }
  await el.click({ force: true });
}

/** Taps [target] at (fx, fy) of its box, for when a finger aims at a part
 *  of it — its centre can be covered by something tappable of its own. */
export async function tapAt(target: Locator, fx: number, fy: number): Promise<void> {
  const el = target.first();
  await el.waitFor({ state: 'visible' });
  const box = (await el.boundingBox())!;
  await el.click({ force: true, position: { x: fx * box.width, y: fy * box.height } });
}

/** The text a semantics node exposes (aria-label and/or text content). */
export async function textOf(target: Locator): Promise<string> {
  return target.first().evaluate((e) => [e.getAttribute('aria-label'), e.textContent].filter(Boolean).join(' '));
}

/** Waits until [target]'s exposed text matches [expected]. */
export async function expectText(target: Locator, expected: string | RegExp, timeout = 20_000): Promise<void> {
  const re = typeof expected === 'string' ? new RegExp(expected.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')) : expected;
  await expect.poll(() => textOf(target).catch(() => ''), { timeout }).toMatch(re);
}

/** Waits until any mounted toast shows [expected]. Toasts stack oldest first
 *  and share the same semantics id, so match the text across all mounted
 *  toasts rather than reading only the oldest one (rewards.spec.ts). */
export async function expectToast(page: Page, expected: string | RegExp, timeout = 20_000): Promise<void> {
  const re = typeof expected === 'string' ? new RegExp(escapeRegExp(expected)) : expected;
  await expect
    .poll(
      () =>
        tid(page, 'toast').evaluateAll((els) =>
          els.map((e) => [e.getAttribute('aria-label'), e.textContent].filter(Boolean).join(' ')).join('\n'),
        ),
      { timeout },
    )
    .toMatch(re);
}

/** Waits until the newest (last mounted) toast shows [expected]. A long-lived
 *  earlier toast (e.g. a 30 s Undo) can still match a fresh action's pattern;
 *  check only the newest one when a journey expects a second toast. */
export async function expectNewestToast(page: Page, expected: string | RegExp, timeout = 20_000): Promise<void> {
  const re = typeof expected === 'string' ? new RegExp(escapeRegExp(expected)) : expected;
  await expect
    .poll(
      () =>
        tid(page, 'toast').evaluateAll((els) => {
          const e = els[els.length - 1];
          return e ? [e.getAttribute('aria-label'), e.textContent].filter(Boolean).join(' ') : '';
        }),
      { timeout },
    )
    .toMatch(re);
}

/** Taps the newest toast's action (Undo…). When [expected] is given, waits for
 *  the newest toast to show it first so an older stacked toast is never used. */
export async function tapToastAction(page: Page, expected?: string | RegExp): Promise<void> {
  if (expected !== undefined) await expectNewestToast(page, expected);
  await tap(tid(page, 'toast.action').last());
}

/** Dismisses mounted toasts; they sit above the Navigator (including the phone
 *  bottom bar), where a lingering toast can swallow a tap on navigation chrome. */
export async function dismissToasts(page: Page): Promise<void> {
  const deadline = Date.now() + 10_000;
  while (Date.now() < deadline) {
    if ((await tid(page, 'toast').count()) === 0) return;
    const dismiss = page.locator('[flt-semantics-identifier="toast.dismiss"]').last();
    if ((await dismiss.count()) > 0) await dismiss.click({ force: true }).catch(() => {});
    await page.waitForTimeout(100);
  }
}

export interface EnterPinOptions {
  /** Expect the PIN to be rejected; resolves once the pad shows its error. */
  expectRejected?: boolean;
  /** Expected rejection text (substring or RegExp) for a rejected PIN;
   *  implies [expectRejected]. */
  expectedFailure?: string | RegExp;
  /** After acceptance, an extra locator that must become visible (e.g. the
   *  next screen or the confirmation step's title). */
  expectVisible?: Locator;
  timeoutMs?: number;
}

interface PinPadState {
  dotsFound: boolean;
  dotsText: string;
  errorFound: boolean;
  errorText: string;
  liveFound: boolean;
}

/** Enters a 4–6 digit PIN on the visible DPinPad and submits it. DPinPad
 *  auto-submits at maxLength (4 for a fixed pad, 6 for a 4–6 digit one), so
 *  only tap ✓ when the entered PIN is shorter than the pad's maxLength.
 *
 *  Acceptance is verified, not assumed: DPinPad's live region carries the
 *  generic failure message (custom text when the Hub is unreachable, not just
 *  "That PIN didn’t match") and both acceptance and rejection clear the dots.
 *  The helper polls the pad's `pin.error` / `pin.live` semantics state until it
 *  sees any error or a real acceptance (pad closed, next step visible, or the
 *  live region back to non-error after the dots reset); a fixed settle wait
 *  would race slow runners. Throws on rejection unless [expectRejected] (or
 *  [expectedFailure]) is set. */
export async function enterPin(page: Page, pin: string, options: EnterPinOptions = {}): Promise<void> {
  const timeout = options.timeoutMs ?? 20_000;
  const dots = tid(page, 'pin.dots');
  await dots.first().waitFor({ state: 'visible' });
  // Read through evaluateAll so an unmounting pad can never hang a locator call.
  const dotsText = async (): Promise<string> => {
    const texts = await tid(page, 'pin.dots')
      .evaluateAll((els) => els.slice(0, 1).map((e) => [e.getAttribute('aria-label'), e.textContent].filter(Boolean).join(' ')))
      .catch(() => [] as string[]);
    return texts[0] ?? '';
  };
  // Snapshot the dots and the identified live-region state together: a
  // rejection updates both in one Flutter state change, and querying them in
  // one evaluate keeps a slow live-region update from being missed.
  const pinState = async (): Promise<PinPadState | null> =>
    page
      .evaluate(() => {
        const shown = (e: Element): boolean => {
          const style = window.getComputedStyle(e);
          if (style.display === 'none' || style.visibility === 'hidden' || e.getAttribute('aria-hidden') === 'true') return false;
          const r = e.getBoundingClientRect();
          return r.width > 0 || r.height > 0;
        };
        const expose = (e: Element | null): string => {
          if (!e || !shown(e)) return '';
          return [e.getAttribute('aria-label'), e.textContent].filter(Boolean).join(' ').trim();
        };
        const dots = document.querySelector('[flt-semantics-identifier="pin.dots"]');
        const error = document.querySelector('[flt-semantics-identifier="pin.error"]');
        const live = document.querySelector('[flt-semantics-identifier="pin.live"]');
        return {
          dotsFound: dots !== null && shown(dots),
          dotsText: expose(dots),
          errorFound: error !== null && shown(error),
          errorText: expose(error),
          liveFound: live !== null && shown(live),
        };
      })
      .catch(() => null);
  const label = await dotsText();
  const maxMatch = /of (\d+) digits entered/.exec(label);
  const maxLength = maxMatch ? Number(maxMatch[1]) : pin.length;
  if (pin.length > maxLength) throw new Error(`enterPin: PIN has ${pin.length} digits, the pad accepts ${maxLength}`);
  for (const digit of pin) await tap(tid(page, `pin.key.${digit}`));
  if (pin.length < maxLength) await tap(tid(page, 'pin.key.ok'));

  const deadline = Date.now() + timeout;
  let rejected = false;
  let accepted = false;
  let failureText = '';
  while (Date.now() < deadline) {
    const state = await pinState();
    if (state) {
      if (state.errorFound) {
        rejected = true;
        failureText = state.errorText;
        break;
      }
      if (!state.dotsFound) {
        accepted = true;
        break;
      }
      if (/^PIN: 0 of /.test(state.dotsText)) {
        if (options.expectVisible) {
          if (await options.expectVisible.isVisible().catch(() => false)) {
            accepted = true;
            break;
          }
          // Keep polling so a slow rejection still beats the next state.
        } else {
          // Both acceptance (the next step) and rejection clear the dots;
          // give the live-region update a frame to land before treating the
          // reset as accepted (empty live regions are omitted on the web).
          await page.waitForTimeout(150);
          const again = await pinState();
          if (again?.errorFound) {
            rejected = true;
            failureText = again.errorText;
            break;
          }
          accepted = true;
          break;
        }
      }
    }
    await page.waitForTimeout(50);
  }
  const expectingRejection = options.expectRejected === true || options.expectedFailure !== undefined;
  if (expectingRejection) {
    if (!rejected) throw new Error(`enterPin: expected ${pin.length}-digit PIN to be rejected`);
    if (options.expectedFailure !== undefined) {
      const matches =
        typeof options.expectedFailure === 'string'
          ? failureText.includes(options.expectedFailure)
          : options.expectedFailure.test(failureText);
      if (!matches) throw new Error(`enterPin: PIN rejection message did not match (got: ${failureText || 'no error text'})`);
    }
    return;
  }
  if (rejected) throw new Error(`enterPin: PIN was rejected (${failureText || 'no error message'})`);
  if (!accepted) throw new Error(`enterPin: PIN was not accepted within ${timeout} ms`);
  if (options.expectVisible) await expect(options.expectVisible).toBeVisible({ timeout });
}

/** Navigates with the visible chrome (rail, bottom bar or "More"). */
export async function goTo(page: Page, dest: string): Promise<void> {
  await dismissToasts(page);
  // Phones expose Kids through the Approvals shortcut, which opens the
  // Grown-ups tab; journeys asking for "kids" want the first child's chart.
  if (dest === 'kids' && (await tid(page, 'nav.approvals').count()) > 0) {
    const screen = tid(page, 'screen.kids').first();
    let onKids = false;
    for (let attempt = 0; attempt < 3 && !onKids; attempt++) {
      await dismissToasts(page);
      await tap(tid(page, 'nav.approvals'));
      onKids = await screen
        .waitFor({ state: 'visible', timeout: 6_000 })
        .then(() => true)
        .catch(() => false);
    }
    await expect(screen).toBeVisible();
    const kidTab = page.locator('[flt-semantics-identifier^="kids.tab."]:not([flt-semantics-identifier="kids.tab.grown-ups"])').first();
    await expect(kidTab).toBeVisible({ timeout: 10_000 });
    await tap(kidTab);
    await expect(screen).toBeVisible();
    return;
  }
  const direct = tid(page, `nav.${dest}`);
  if (await direct.count()) {
    await tap(direct);
  } else {
    await tap(tid(page, 'nav.more'));
    await tap(tid(page, `more.${dest}`));
  }
  await expect(tid(page, `screen.${dest}`).first()).toBeVisible();
}

/**
 * Scrolls the page content (mouse wheel over the middle of the viewport)
 * until [id] is built and inside the viewport — lists build lazily, so
 * off-screen widgets may have no semantics node yet, and a node in the cache
 * extent can't be tapped. Waits briefly first (the node may be about to
 * appear after a write), then scrolls down, then back up.
 *
 * Every step is bounded: boxes are read atomically with evaluateAll (never an
 * unbounded boundingBox wait on a node Flutter's lazy semantics tree may
 * unmount between count() and boundingBox()), the loop stops at [timeoutMs],
 * and a target that never renders throws a clear error naming it.
 */
export async function scrollTo(page: Page, id: string, maxSteps = 12, timeoutMs = 30_000): Promise<Locator> {
  const target = tid(page, id).first();
  const size = page.viewportSize() ?? { width: 1280, height: 800 };
  const deadline = Date.now() + timeoutMs;
  type Box = { x: number; y: number; width: number; height: number };
  const boxOf = async (): Promise<Box | null> =>
    tid(page, id)
      .evaluateAll((els) => {
        const e = els[0];
        if (!e) return null;
        const r = e.getBoundingClientRect();
        return r.width > 0 && r.height > 0 ? { x: r.x, y: r.y, width: r.width, height: r.height } : null;
      })
      .catch(() => null);
  const inView = async (): Promise<boolean> => {
    const box = await boxOf();
    if (!box) return false;
    // Its middle must clear the top chrome and the phone's bottom bar.
    const middle = box.y + Math.min(box.height, size.height) / 2;
    return middle >= 40 && middle <= size.height - 110;
  };
  try {
    await target.waitFor({ state: 'attached', timeout: Math.min(2_000, timeoutMs) });
  } catch {
    // not built yet: scroll for it
  }
  for (const direction of [1, -1]) {
    const steps = maxSteps * (direction === 1 ? 1 : 2);
    for (let i = 0; i < steps && !(await inView()) && Date.now() < deadline; i++) {
      const box = await boxOf();
      // Built but out of view: scroll toward it; otherwise keep searching.
      const dir = box ? (box.y < 0 ? -1 : 1) : direction;
      const step = box ? Math.min(size.height * 0.6, Math.abs(box.y - size.height * 0.3) + 1) : size.height * 0.6;
      // Over the target's own column when it's built: a side sheet on a
      // wall starts near the middle, and a wheel over the backdrop would
      // scroll the page behind it.
      const x = box ? Math.min(Math.max(box.x + box.width / 2, 10), size.width - 10) : size.width * 0.6;
      await page.mouse.move(x, size.height * 0.55);
      await page.mouse.wheel(0, dir * step);
      await page.waitForTimeout(Math.min(250, Math.max(0, deadline - Date.now())));
    }
    if (await inView()) break;
    if (Date.now() >= deadline) break;
  }
  if (!(await boxOf())) {
    // One last bounded wait for a lazy build or route still settling, then a
    // clear failure instead of hanging inside the next locator call.
    await target
      .waitFor({ state: 'attached', timeout: Math.min(3_000, Math.max(1, deadline - Date.now())) })
      .catch(() => {});
    if (!(await boxOf())) throw new Error(`scrollTo: ${id} was not rendered within ${timeoutMs} ms`);
  }
  return target;
}

/** Focuses the text field inside [id] and types. */
export async function typeInto(page: Page, id: string, text: string): Promise<void> {
  await tap(tid(page, id).locator('input, textarea'));
  // Focusing can scroll a sheet to the field; keys typed before the editor
  // settles are lost (seen on a wall's side sheet).
  await page.waitForTimeout(300);
  await page.keyboard.type(text);
}

/** Replaces the text in the field inside [id]. */
export async function replaceText(page: Page, id: string, text: string): Promise<void> {
  await tap(tid(page, id).locator('input, textarea'));
  await page.waitForTimeout(300);
  await page.keyboard.press('ControlOrMeta+A');
  await page.keyboard.type(text);
}

/** A button-like semantics node by its accessible name. */
export const button = (page: Page, name: string | RegExp): Locator => page.getByRole('button', { name });

/** Escapes regex metacharacters in a literal label. */
export const escapeRegExp = (text: string): string => text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

/**
 * A list item button by exact text, excluding the adjacent "Remove <text>"
 * button whose accessible name also contains the item text.
 */
export const listItem = (page: Page, name: string): Locator =>
  page.getByRole('button', { name: new RegExp(`^${escapeRegExp(name)}(?:, done)?$`) });

/**
 * Holds [target] until [lifted] shows (what the app draws under the finger),
 * then drags it by (dx, dy). Not for a fixed time: the web holds a press back
 * 200 ms to tell it from a click, then comes the app's 600 ms, and a busy
 * runner took 870 to 1300 ms in all.
 */
export async function longPressDrag(page: Page, target: Locator, lifted: Locator, dx: number, dy: number, from: 'center' | 'bottom' = 'center'): Promise<void> {
  const el = target.first();
  await el.waitFor({ state: 'visible' });
  const box = (await el.boundingBox())!;
  const x = box.x + box.width / 2;
  const y = from === 'center' ? box.y + box.height / 2 : box.y + box.height - 4;
  await page.mouse.move(x, y);
  await page.mouse.down();
  await lifted.first().waitFor({ state: 'visible', timeout: 10_000 });
  await page.mouse.move(x + dx, y + dy, { steps: 12 });
  await page.waitForTimeout(150);
  await page.mouse.up();
}

/** Drags the centre of [from] to the centre of [to] (or a point), as a finger would. */
export async function drag(page: Page, from: Locator, to: Locator | { x: number; y: number }): Promise<void> {
  const el = from.first();
  await el.waitFor({ state: 'visible' });
  const a = (await el.boundingBox())!;
  const b = 'x' in to ? to : await (async () => {
    const box = (await to.first().boundingBox())!;
    return { x: box.x + box.width / 2, y: box.y + box.height / 2 };
  })();
  await page.mouse.move(a.x + a.width / 2, a.y + a.height / 2);
  await page.mouse.down();
  await page.mouse.move(b.x, b.y, { steps: 14 });
  await page.waitForTimeout(80);
  await page.mouse.up();
}

/** Holds a finger on [target] for [ms] (hold-to-activate controls). */
export async function hold(page: Page, target: Locator, ms = 3300): Promise<void> {
  const box = (await target.first().boundingBox())!;
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
  await page.mouse.down();
  await page.waitForTimeout(ms);
  await page.mouse.up();
}


/** Opens [game] from Ava's Toybox (every game is on by default). */
export async function openToyboxGame(page: Page, game: string, flags = ''): Promise<void> {
  await openDemo(page, '/toybox', flags);
  await tap(await scrollTo(page, `toybox.game.${game}`));
  await expect(tid(page, `game.${game}`)).toBeVisible();
}

/** Every element's id that starts with [prefix], in index order when they end in a number. */
export async function idsUnder(page: Page, prefix: string): Promise<string[]> {
  const all = await tids(page, prefix).evaluateAll((els) => els.map((e) => e.getAttribute('flt-semantics-identifier')!));
  const index = (id: string) => Number(id.split('.').pop());
  return all.sort((a, b) => (isNaN(index(a)) || isNaN(index(b)) ? a.localeCompare(b) : index(a) - index(b)));
}

/**
 * A Toybox round was cheered. Reads the game's lasting cheer count rather
 * than the celebration, which is gone in two seconds: a slow runner can
 * miss it.
 */
export async function expectCheered(page: Page, timeout = 20_000): Promise<void> {
  await expectText(tid(page, 'game.cheers'), /^[1-9]\d* rounds? cheered$/, timeout);
}

/**
 * A Toybox round ended, cheered or not (a round with many slips isn't). The
 * host's lasting count: a game's own "found it" is gone in seconds.
 */
export async function expectRoundFinished(page: Page, timeout = 20_000): Promise<void> {
  await expectText(tid(page, 'game.rounds'), /^[1-9]\d* rounds? finished$/, timeout);
}

/** Whether the open Toybox game has cheered a round yet. */
export async function cheered(page: Page): Promise<boolean> {
  return /^[1-9]/.test(await textOf(tid(page, 'game.cheers')).catch(() => ''));
}
