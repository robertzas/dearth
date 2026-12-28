import { expect, test } from '@playwright/test';
import { enterPin, expectText, goTo, openDemo, tap, tid } from './helpers';

test.describe('Grown-up PIN pad', () => {
  // A rejected PIN clears its dots too: enterPin must not report success then
  // (settings_kiosk.spec.ts relies on it for the set-PIN/confirm flow).
  test('§9.3 enterPin detects a rejected PIN and accepts the right one', async ({ page }) => {
    await openDemo(page);
    await goTo(page, 'settings');
    await tap(tid(page, 'settings.nav.people'));
    await tap(tid(page, 'people.p-mom'));
    await tap(tid(page, 'profile.pin.set'));
    await expect(tid(page, 'pin.dots')).toBeVisible();
    await enterPin(page, '246810');
    await expect(tid(page, 'pin.dots')).toBeVisible();
    await enterPin(page, '246810');
    await expect(tid(page, 'pin.dots')).toHaveCount(0);
    await tap(tid(page, 'profile.save'));
    await goTo(page, 'home');
    await expectText(tid(page, 'home.lock'), 'Locked');

    await tap(tid(page, 'home.lock'));
    await expect(tid(page, 'pin.dots')).toBeVisible();
    await enterPin(page, '1111', { expectRejected: true });
    await expect(tid(page, 'pin.dots')).toBeVisible();
    await expect(enterPin(page, '2222')).rejects.toThrow(/rejected/i);
    await enterPin(page, '246810');
    await expect(tid(page, 'pin.dots')).toHaveCount(0);
    await expectText(tid(page, 'home.lock'), 'Grown-up');
  });
});
