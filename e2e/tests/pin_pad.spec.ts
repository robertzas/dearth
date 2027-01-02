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
    await enterPin(page, '246810', { expectVisible: tid(page, 'profile.save') });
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

test.describe('PIN pad helper', () => {
  // A custom failureMessage (the Hub-unreachable path in grown_up.dart) must
  // count as a rejection, not fall through to the dots-reset acceptance path.
  test('§9.3 enterPin detects a custom live-region rejection and waits for the next state', async ({ page }, info) => {
    test.skip(info.project.name !== 'wall-l', 'helper contract runs once');
    await page.setContent(`<!doctype html>
<html><head><style>
  [flt-semantics-identifier] { display: inline-block; min-width: 40px; min-height: 30px; background: #ddd; margin: 2px; padding: 4px; }
  [flt-semantics-identifier="pin.dots"], [flt-semantics-identifier="pin.live"], [flt-semantics-identifier="pin.error"] { display: block; width: 260px; }
</style></head><body>
<div id="pad">
  <div flt-semantics-identifier="pin.dots" aria-label="PIN: 0 of 4 digits entered">PIN: 0 of 4 digits entered</div>
  <div flt-semantics-identifier="pin.live" aria-label=""></div>
  <div id="next" flt-semantics-identifier="mock.next" style="display: none; width: 80px;">Next</div>
</div>
<script>
  const pad = document.getElementById('pad');
  const dots = document.querySelector('[flt-semantics-identifier="pin.dots"]');
  const live = document.querySelector('[flt-semantics-identifier="pin.live"]');
  const next = document.getElementById('next');
  let pin = '';
  const failure = 'Couldn\\u2019t reach the Hub to check your PIN. Check that the Hub is running and try again.';
  const setDots = (text) => { dots.setAttribute('aria-label', text); dots.textContent = text; };
  const clearError = () => {
    live.setAttribute('flt-semantics-identifier', 'pin.live');
    live.setAttribute('aria-label', '');
    live.textContent = '';
  };
  const finish = (submitted) => {
    pin = '';
    setDots('PIN: 0 of 4 digits entered');
    if (submitted === '2468') {
      clearError();
      next.style.display = 'block';
      return;
    }
    if (submitted === '2580') {
      // Accepted while the pad stays open for a second step.
      clearError();
      return;
    }
    if (submitted === '1357') {
      pad.remove();
      return;
    }
    live.setAttribute('flt-semantics-identifier', 'pin.error');
    live.setAttribute('aria-label', failure);
    live.textContent = failure;
  };
  for (let d = 0; d <= 9; d++) {
    const b = document.createElement('div');
    b.setAttribute('flt-semantics-identifier', 'pin.key.' + d);
    b.textContent = String(d);
    b.addEventListener('click', () => {
      if (pin.length >= 4) return;
      clearError();
      pin += String(d);
      setDots('PIN: ' + pin.length + ' of 4 digits entered');
      if (pin.length === 4) {
        const submitted = pin;
        setTimeout(() => finish(submitted), 80);
      }
    });
    pad.appendChild(b);
  }
</script>
</body></html>`);
    await enterPin(page, '1111', { expectRejected: true, expectedFailure: /Couldn’t reach the Hub/ });
    await expect(enterPin(page, '1111')).rejects.toThrow(/rejected.*Couldn’t reach the Hub/);
    await expect(enterPin(page, '1111', { expectedFailure: 'Wrong message' })).rejects.toThrow(/did not match/);
    // Accepted with a next screen, accepted while the pad stays for a second
    // step, and accepted by closing the pad.
    await enterPin(page, '2468', { expectVisible: tid(page, 'mock.next') });
    await enterPin(page, '2580');
    await enterPin(page, '1357');
  });
});
