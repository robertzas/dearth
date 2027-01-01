// The web perf check (SPEC §12.9): measures the web build against the
// previous release in one frame-like, limited environment and fails when it
// got slower. tool/web_perf.sh starts the two test Hubs and runs this under
// `taskset` (two cores); CI runs it on every push.
//
// The environment resembles the kitchen frame without copying it: the frame's
// wall layout (1777×1000 at 1.08×, so 1920×1080 pixels), no GPU (SwiftShader,
// like a fill-rate-bound one), two cores, and the page's main thread slowed
// 4× (CDP CPU throttling). Absolute numbers depend on the runner, so the check
// is A/B: both builds run in the same process, rounds alternate which goes
// first, and medians are compared. A metric that comes out worse is measured
// again (two more rounds of both) and fails only if it's still worse.
//
//   BASE_URL, NEW_URL   the two Hubs serving the builds
//   ROUNDS (3), THROTTLE (4), OUT (report dir), CHROME_PATH,
//   SHOTS=1 (screenshots of the first run of each build, after each step)
import { chromium } from '@playwright/test';
import { mkdirSync, writeFileSync, appendFileSync } from 'node:fs';
import { join } from 'node:path';

const NOW = '2026-10-03T08:30:00';
const BASE_URL = process.env.BASE_URL;
const NEW_URL = process.env.NEW_URL;
const ROUNDS = Number(process.env.ROUNDS ?? 3);
const THROTTLE = Number(process.env.THROTTLE ?? 4);
const OUT = process.env.OUT ?? 'web-perf';
const VIEWPORT = { width: 1777, height: 1000 };
const DPR = 1.08;
const FRAME_MS = 1000 / 60;
if (!BASE_URL || !NEW_URL) throw new Error('BASE_URL and NEW_URL are required');
mkdirSync(OUT, { recursive: true });

// Worse than the baseline: [ratio, slack] — fails when new > base × ratio + slack.
// The slack keeps near-zero metrics (jank on a smooth screen) from failing on noise.
const RULES = {
  bootMs: [1.25, 500],
  navMs: [1.25, 400],
  homeIdleLostMs: [1.3, 250],
  calendarOpenLostMs: [1.3, 250],
  weekPageLostMs: [1.3, 250],
  monthOpenLostMs: [1.3, 250],
  calendarScrollLostMs: [1.3, 250],
  mealsScrollLostMs: [1.3, 250],
  toyboxScrollLostMs: [1.3, 250],
  bubblesLostMs: [1.3, 250],
  heapMb: [1.25, 10],
};
// Warning-only absolute ceilings (CI-16), generous until the owner sets hard
// budgets; going over them is reported in the summary but does not fail.
const WARN_CEILINGS = { bootMs: 45000, navMs: 30000, homeIdleLostMs: 8000, calendarOpenLostMs: 8000, weekPageLostMs: 8000, monthOpenLostMs: 8000, calendarScrollLostMs: 8000, mealsScrollLostMs: 8000, toyboxScrollLostMs: 8000, bubblesLostMs: 8000, heapMb: 300 };
const LABELS = {
  bootMs: 'Start to Home (ms)',
  navMs: 'Five screen switches (ms)',
  homeIdleLostMs: 'Home idle, 4 s: time lost to slow frames (ms)',
  calendarOpenLostMs: 'Opening Calendar: lost (ms)',
  weekPageLostMs: 'Paging three weeks: lost (ms)',
  monthOpenLostMs: 'Opening Month twice: lost (ms)',
  calendarScrollLostMs: 'Calendar scroll: lost (ms)',
  mealsScrollLostMs: 'Meals scroll: lost (ms)',
  toyboxScrollLostMs: 'Toybox launcher scroll: lost (ms)',
  bubblesLostMs: 'Bubble Pop, 5 s: lost (ms)',
  heapMb: 'JS heap at the end (MB)',
};

const tid = (page, id) => page.locator('[flt-semantics-identifier="' + id + '"]');
const median = (a) => { const s = [...a].sort((x, y) => x - y); const m = s.length >> 1; return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2; };

// Time lost to slow frames while [fn] runs, from requestAnimationFrame
// intervals: every interval past one 60 Hz frame counts what it went over.
async function lostMs(page, fn, ms) {
  await page.evaluate(() => {
    window.__f = []; window.__on = true; let last = performance.now();
    const tick = (t) => { window.__f.push(t - last); last = t; if (window.__on) requestAnimationFrame(tick); };
    requestAnimationFrame(tick);
  });
  const t0 = Date.now();
  await fn();
  const left = ms - (Date.now() - t0);
  if (left > 0) await page.waitForTimeout(left);
  const f = await page.evaluate(() => { window.__on = false; return window.__f.slice(1); });
  return Math.round(f.reduce((a, d) => a + Math.max(0, d - FRAME_MS * 1.5), 0));
}
async function wheel(page, dy, steps) {
  await page.mouse.move(VIEWPORT.width * 0.6, VIEWPORT.height * 0.55);
  for (let i = 0; i < steps; i++) { await page.mouse.wheel(0, dy); await page.waitForTimeout(150); }
}
async function nav(page, dest) {
  const t0 = Date.now();
  await tid(page, 'nav.' + dest).first().click({ force: true });
  await page.locator('[flt-semantics-identifier^="screen.' + dest + '"]').first().waitFor({ state: 'visible', timeout: 60_000 });
  return Date.now() - t0;
}

const shots = new Set();
async function measure(browser, url) {
  const ctx = await browser.newContext({ viewport: VIEWPORT, deviceScaleFactor: DPR, timezoneId: 'America/Denver', locale: 'en-US' });
  const page = await ctx.newPage();
  const errors = [];
  page.on('pageerror', (e) => errors.push(String(e).slice(0, 300)));
  page.on('console', (m) => { if (m.type() === 'error') errors.push(m.text().slice(0, 300)); });
  const cdp = await ctx.newCDPSession(page);
  await cdp.send('Emulation.setCPUThrottlingRate', { rate: THROTTLE });
  const r = {};
  const shot = async (name) => {
    if (process.env.SHOTS !== '1' || shots.has(url + name)) return;
    shots.add(url + name);
    await page.screenshot({ path: join(OUT, (url === BASE_URL ? 'base' : 'new') + '-' + name + '.png') });
  };
  try {
    const t0 = Date.now();
    // No e2e=1: it turns on reduced motion, and motion is what's measured.
    // Semantics come on the way a screen reader turns them on.
    await page.goto(url + '/?demo=1&now=' + NOW + '#/');
    await page.locator('flt-semantics-placeholder').waitFor({ state: 'attached', timeout: 120_000 });
    await page.evaluate(() => document.querySelector('flt-semantics-placeholder')?.click());
    await page.locator('[flt-semantics-identifier^="screen.home"]').first().waitFor({ state: 'visible', timeout: 120_000 });
    r.bootMs = Date.now() - t0;
    await page.waitForTimeout(2000);
    let navMs = await nav(page, 'calendar');
    await page.waitForTimeout(1000);
    r.calendarScrollLostMs = await lostMs(page, () => wheel(page, 300, 10), 3500);
    await shot('calendar');
    navMs += await nav(page, 'meals');
    // Discover: the recipe cards' feeds (Meals opens on the week plan, which doesn't scroll).
    await tid(page, 'meals.tab.discover').first().click({ force: true });
    await page.waitForTimeout(2500);
    await shot('meals-before');
    r.mealsScrollLostMs = await lostMs(page, () => wheel(page, 400, 10), 3500);
    await shot('meals-after');
    navMs += await nav(page, 'kids');
    navMs += await nav(page, 'home');
    // Home idle comes late: work after the first frame (fonts, images, the
    // emoji font the web fetches) lands at random in the first seconds, and
    // an idle window soon after boot lost 0–1440 ms with one build.
    await page.waitForTimeout(3000);
    r.homeIdleLostMs = await lostMs(page, async () => {}, 4000);
    // Calendar again, built from scratch (only the last screen is kept): the
    // first visit above also waits for the emoji font.
    r.calendarOpenLostMs = await lostMs(page, () => nav(page, 'calendar'), 2000);
    // What people do there (docs/performance.md). One unmeasured Month first: the
    // web fetches its emoji font in parts, and a week with a new emoji in it
    // lost 2 s or 6 s with one build.
    const press = async (id, ms) => { await tid(page, id).first().click({ force: true }); await page.waitForTimeout(ms); };
    await press('cal.view.month', 2000);
    await shot('month');
    await press('cal.view.week', 800);
    r.monthOpenLostMs = 0;
    for (let i = 0; i < 2; i++) {
      r.monthOpenLostMs += await lostMs(page, () => press('cal.view.month', 800), 800);
      await press('cal.view.week', 800);
    }
    r.weekPageLostMs = await lostMs(page, async () => { for (let i = 0; i < 3; i++) await press('cal.next', 600); }, 1800);
    await nav(page, 'home');
    await page.waitForTimeout(500);
    navMs += await nav(page, 'toybox');
    r.navMs = navMs;
    await page.waitForTimeout(1500);
    r.toyboxScrollLostMs = await lostMs(page, () => wheel(page, 400, 10), 3500);
    await shot('toybox');
    // Back to the top, then to Bubble Pop's tile: an animated game.
    await wheel(page, -800, 8);
    const tile = tid(page, 'toybox.game.bubbles').first();
    for (let i = 0; i < 20 && !(await tile.isVisible().catch(() => false)); i++) await wheel(page, 300, 1);
    await tile.click({ force: true });
    await tid(page, 'game.bubbles').first().waitFor({ state: 'visible', timeout: 60_000 });
    await page.waitForTimeout(1500);
    r.bubblesLostMs = await lostMs(page, async () => {}, 5000);
    // What stays after a collection: without one it swung 50–81 MB with one build.
    await cdp.send('HeapProfiler.collectGarbage');
    r.heapMb = Math.round((await page.evaluate(() => performance.memory?.usedJSHeapSize ?? 0)) / 1048576);
  } catch (e) {
    await page.screenshot({ path: join(OUT, 'failed-' + Date.now() + '.png') }).catch(() => {});
    throw new Error(String(e).slice(0, 500));
  } finally {
    r.errors = errors;
    await ctx.close();
  }
  return r;
}

async function rounds(browser, n, results) {
  for (let i = 0; i < n; i++) {
    const order = results.base.length % 2 ? ['new', 'base'] : ['base', 'new'];
    for (const which of order) {
      const r = await measure(browser, which === 'base' ? BASE_URL : NEW_URL);
      results[which].push(r);
      console.log(which.padEnd(4), JSON.stringify(r));
    }
  }
}

function compare(results) {
  const rows = [];
  for (const [key, [ratio, slack]] of Object.entries(RULES)) {
    const base = median(results.base.map((r) => r[key]));
    const now = median(results.new.map((r) => r[key]));
    const limit = base * ratio + slack;
    const warn = WARN_CEILINGS[key] != null && now > WARN_CEILINGS[key];
    rows.push({ key, base, now, limit, warn, worse: now > limit });
  }
  return rows;
}

const browser = await chromium.launch({
  executablePath: process.env.CHROME_PATH || undefined,
  args: ['--enable-unsafe-swiftshader', '--use-angle=swiftshader', '--enable-precise-memory-info'],
});
const results = { base: [], new: [] };
let code = 0;
let rows = [];
let remeasured = false;
try {
  await rounds(browser, ROUNDS, results);
  rows = compare(results);
  if (rows.some((r) => r.worse)) {
    console.log('Slower than the baseline: measuring two more rounds of both');
    remeasured = true;
    await rounds(browser, 2, results);
    rows = compare(results);
  }
  code = rows.some((r) => r.worse) ? 1 : 0;
} catch (e) {
  console.error('web perf run failed: ' + e.message);
  code = 2;
} finally {
  await browser.close();
}

const errors = [...new Set(results.new.flatMap((r) => r.errors))];
const fmt = (x) => (x == null || Number.isNaN(x) ? '–' : String(Math.round(x)));
const md = [
  '## Web perf check ' + (code === 0 ? 'passed' : code === 1 ? 'failed: slower than the baseline' : 'did not finish'),
  '',
  'Frame-like and limited: the wall layout at 1777×1000 (1.08×), SwiftShader, two cores, main thread throttled ' + THROTTLE + '×. ' +
    'Medians of ' + results.new.length + ' runs of each build' + (remeasured ? ' (measured again after a slower first pass)' : '') + '; fails past baseline × ratio + slack.',
  '',
  '| Metric | Baseline | This build | Limit | |',
  '|---|---:|---:|---:|---|',
  ...rows.map((r) => '| ' + LABELS[r.key] + ' | ' + fmt(r.base) + ' | ' + fmt(r.now) + ' | ' + fmt(r.limit) + ' | ' + (r.worse ? '✘ slower' : r.warn ? '⚠ over warning ceiling' : '✓') + ' |'),
  '',
  errors.length ? '**Errors in this build:**\n\n' + errors.map((e) => '- `' + e.replace(/`/g, "'") + '`').join('\n') : 'No errors in this build.',
  '',
].join('\n');
writeFileSync(join(OUT, 'report.md'), md);
writeFileSync(join(OUT, 'results.json'), JSON.stringify({ throttle: THROTTLE, viewport: VIEWPORT, dpr: DPR, results, rows }, null, 2));
if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, md);
console.log('\n' + md);
// Errors the baseline didn't have fail the check too.
const baseErrors = new Set(results.base.flatMap((r) => r.errors));
if (code === 0 && errors.some((e) => !baseErrors.has(e))) {
  console.error('This build logged errors the baseline didn\'t.');
  code = 1;
}
process.exit(code);
