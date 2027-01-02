import { expect, test } from '@playwright/test';
import { enterPin, expectText, goTo, hold, isPhone, openDemo, scrollTo, tap, tid, typeInto } from './helpers';

test.describe('Settings', () => {
  test('FR-SET-03: switching to the evening theme and 24 h clock', async ({ page }, info) => {
    await openDemo(page);
    await goTo(page, 'settings');
    if (isPhone(info)) await tap(tid(page, 'settings.nav.household'));
    await tap(tid(page, 'household.clock.24-h'));
    if (isPhone(info)) {
      await tap(tid(page, 'settings.back'));
      await tap(tid(page, 'settings.nav.device'));
    } else {
      await tap(tid(page, 'settings.nav.device'));
    }
    await tap(tid(page, 'device.theme.evening'));
    await goTo(page, 'home');
    await expectText(tid(page, 'home.clock'), '8:30');
  });

  test('FR-SET-03: searching Settings finds a setting inside a section, and says when nothing matches', async ({ page }) => {
    await openDemo(page);
    await goTo(page, 'settings');
    await typeInto(page, 'settings.search', 'underground');
    // Only the section holding it is left, naming what matched.
    await expectText(tid(page, 'settings.nav.weather'), 'Weather: Weather Underground');
    await expect(tid(page, 'settings.nav.household')).toHaveCount(0);
    await tap(tid(page, 'settings.nav.weather'));
    await expect(tid(page, 'household.weather.5-min')).toBeVisible();
    await goTo(page, 'settings');
    if ((await tid(page, 'settings.search.clear').count()) > 0) await tap(tid(page, 'settings.search.clear'));
    await typeInto(page, 'settings.search', 'zzzz');
    await expectText(tid(page, 'settings.search.none'), 'Nothing in Settings matches');
  });

  test('FR-CMP-01: the web app says how to install it as an app', async ({ page }) => {
    await openDemo(page);
    await goTo(page, 'settings');
    await typeInto(page, 'settings.search', 'install');
    await expectText(tid(page, 'settings.nav.device'), 'Install as an app');
    await tap(tid(page, 'settings.nav.device'));
    // Chromium's own prompt (an Install button) or the steps for this browser.
    await scrollTo(page, 'device.install');
  });

  test('§9.3 grown-up PIN gates adult actions once a PIN is set', async ({ page }) => {
    await openDemo(page);
    await goTo(page, 'settings');
    await tap(tid(page, 'settings.nav.people'));
    await tap(tid(page, 'people.p-mom'));
    await tap(tid(page, 'profile.pin.set'));
    await expect(tid(page, 'pin.dots')).toBeVisible();
    await enterPin(page, '2468');
    await expectText(tid(page, 'pin.dots'), 'at least 4');
    await enterPin(page, '2468', { expectVisible: tid(page, 'profile.save') });
    await tap(tid(page, 'profile.save'));
    // The lock state shows in the Home header (and the rail on landscape).
    await goTo(page, 'home');
    await expectText(tid(page, 'home.lock'), 'Locked');
    // An adult action now asks for the PIN; the right one unlocks.
    await tap(tid(page, 'home.lock'));
    await expect(tid(page, 'pin.dots')).toBeVisible();
    await enterPin(page, '2468');
    await expectText(tid(page, 'home.lock'), 'Grown-up');
  });
});

test.describe('Kiosk', () => {
  test('a display whose clock lost the time says so instead of showing 1970', async ({ page }) => {
    // Frames have no clock battery: after a power cut they start in 1970.
    await page.goto('/?demo=1&e2e=1&now=1970-01-02T12:00:00');
    await expectText(tid(page, 'clock.setting'), 'Setting the time', 90_000);
  });

  test('§9.3 holding the clock for 3 s opens the kiosk menu', async ({ page }, info) => {
    test.skip(isPhone(info), "the phone's Today has no big clock");
    await openDemo(page);
    const clock = tid(page, 'kiosk.clock');
    const box = (await clock.boundingBox())!;
    await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
    await page.mouse.down();
    await page.waitForTimeout(3300);
    await page.mouse.up();
    await expect(tid(page, 'kiosk.sheet')).toBeVisible();
    await tap(tid(page, 'kiosk.frame'));
    await expect(tid(page, 'screensaver')).toBeVisible();
  });

  test('§9.3 / UX-3: toddler lock pins the display to the Toybox and only the grown-up corner exits', async ({ page }) => {
    await openDemo(page, '/settings/screensaver');
    await scrollTo(page, 'device.toddlerlock');
    await tap(tid(page, 'device.toddlerlock'));
    await expect(tid(page, 'screen.toybox')).toBeVisible({ timeout: 20_000 });
    await expect(tid(page, 'nav.more')).toHaveCount(0);
    await hold(page, tid(page, 'toybox.grownups'));
    await expect(tid(page, 'screen.home')).toBeVisible({ timeout: 20_000 });
  });

});
