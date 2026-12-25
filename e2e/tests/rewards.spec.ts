import { expect, test } from '@playwright/test';
import { button, expectText, goTo, openDemo, scrollTo, tap, tid, tids } from './helpers';

// Demo: Ava has 4 jar tokens (a jar holds 10) and 3 stars; the star store has
// "Extra bedtime story" for 5, the jar two surprises. No PINs, so grown-up
// mode is open.

test.describe('Rewards', () => {
  test('FR-KID-13: a chore fills the reward jar, and the full jar opens a surprise', async ({ page }) => {
    await openDemo(page, '/settings/kids');
    // A smaller jar: one more pom-pom fills it.
    await scrollTo(page, 'kids.jarsize.minus');
    for (let size = 10; size > 5; size--) {
      await expectText(tid(page, 'kids.jarsize.value'), `${size}`);
      await tap(tid(page, 'kids.jarsize.minus'));
    }
    await expectText(tid(page, 'kids.jarsize.value'), '5');

    await goTo(page, 'kids');
    await expectText(await scrollTo(page, 'kids.jar.status'), 'Almost full!');
    await expect(tid(page, 'kids.jar.open')).toHaveCount(0);
    await tap(await scrollTo(page, 'kids.chore.ch-shoes'));
    await expectText(tid(page, 'kids.chore.ch-shoes'), 'Done');
    await expect(tid(page, 'celebration')).toHaveCount(0);

    await tap(await scrollTo(page, 'kids.jar.open'));
    // The box wobbles, then opens to one of the two surprises.
    await expectText(tid(page, 'kids.surprise'), /Park trip|Pancake breakfast/);
    await expect(tid(page, 'celebration')).toHaveCount(0);
    // By name: the web loses a button's id when it goes from off ("Opening…") to on.
    await tap(button(page, 'Yay!'));
    await expect(tid(page, 'kids.surprise')).toHaveCount(0);
    await expect(tid(page, 'kids.jar.open')).toHaveCount(0);
    await expectText(await scrollTo(page, 'kids.jar.status'), 'Keep going!');
  });

  test('FR-KID-14: a kid asks for a reward, and a grown-up says yes', async ({ page }) => {
    // Stars are for preschoolers and up; the demo's Ava is a toddler.
    await openDemo(page, '/settings/people');
    await tap(await scrollTo(page, 'people.p-ava'));
    await tap(await scrollTo(page, 'profile.stage.preschool'));
    await tap(await scrollTo(page, 'profile.save'));
    await expect(tid(page, 'profile.editor')).toHaveCount(0);

    await goTo(page, 'kids');
    // Two chores, a star each: 3 + 2 is what the story costs.
    for (const chore of ['kids.chore.ch-shoes', 'kids.chore.ch-books']) {
      await tap(await scrollTo(page, chore));
      await expectText(tid(page, chore), 'Done');
      await expect(tid(page, 'celebration')).toHaveCount(0);
    }
    await expectText(await scrollTo(page, 'kids.stars.count'), '5 stars');
    await tap(await scrollTo(page, 'kids.stars.redeem'));
    await expectText(tid(page, 'kids.stars.asked'), 'Asked a grown-up for Extra bedtime story');
    await expect(tid(page, 'celebration')).toHaveCount(0);

    await tap(await scrollTo(page, 'kids.tab.grown-ups'));
    await expectText(tids(page, 'grownups.request.'), 'Ava asks · 5 ⭐');
    await tap(page.locator('[flt-semantics-identifier^="grownups.request."][flt-semantics-identifier$=".yes"]'));
    await expect(tids(page, 'grownups.request.')).toHaveCount(0);
    await expectText(tids(page, 'toast').last(), 'Enjoy Extra bedtime story!');

    // The stars are spent, and the goal starts over.
    await tap(tid(page, 'kids.tab.ava'));
    await expectText(await scrollTo(page, 'kids.stars.count'), '0 stars');
    await expect(tid(page, 'kids.stars.asked')).toHaveCount(0);
  });
});
