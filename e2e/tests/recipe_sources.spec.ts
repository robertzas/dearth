import { expect, test } from '@playwright/test';
import { expectText, goTo, pairedPage, scrollTo, tap, textOf, tid, typeInto } from './helpers';

// Settings → Recipes (SPEC FR-RCP-01, FR-RCP-13) against the test Hub: the
// free recipe sources it searches, switched on and off, and a key for one
// that needs it. The Hub keeps these for every display, so one viewport is
// enough (the test Hub runs with fake providers, so searches don't change).

test.describe('Recipe sources', () => {
  test('FR-RCP-13: a grown-up switches a recipe source off and on, and adds a free key', async ({ browser, baseURL }, info) => {
    test.skip(info.project.name !== 'wall-l', 'the Hub keeps these settings; one display is enough');
    const page = await pairedPage(browser, baseURL!);
    await goTo(page, 'settings');
    await tap(await scrollTo(page, 'settings.nav.recipes'));
    // Walls keep `screen.settings` and show `settings.section.recipes`; narrow
    // layouts replace it with `screen.settings.recipes`.
    await expect(tid(page, 'settings.section.recipes').or(tid(page, 'screen.settings.recipes')).first()).toBeVisible({ timeout: 30_000 });
    // _load() runs on section build: wait for the loaded rows (or a transient
    // load error's Try again) instead of racing the async fetch right after
    // navigation.
    const wikibooks = tid(page, 'recipes.source.wikibooks');
    const error = tid(page, 'recipes.error');
    for (let attempt = 0; attempt < 2; attempt++) {
      await expect(wikibooks.or(error)).toBeVisible({ timeout: 30_000 });
      if (await wikibooks.isVisible()) break;
      await tap(tid(page, 'recipes.retry'));
    }
    await expect(wikibooks).toBeVisible({ timeout: 30_000 });
    await scrollTo(page, 'recipes.source.wikibooks');
    if ((await textOf(tid(page, 'recipes.source.wikibooks'))).includes(', Off')) {
      // A retry can start after an interrupted attempt switched it off.
      await tap(tid(page, 'recipes.source.wikibooks'));
    }
    await expectText(tid(page, 'recipes.source.wikibooks'), 'Wikibooks Cookbook, On');
    await expectText(tid(page, 'recipes.source.recipeapi'), 'Needs a free key');

    await tap(tid(page, 'recipes.source.wikibooks'));
    await expectText(tid(page, 'recipes.source.wikibooks'), 'Wikibooks Cookbook, Off');

    await tap(await scrollTo(page, 'recipes.key.recipeapi'));
    await typeInto(page, 'recipes.key.input', 'sk_live_e2e_key');
    await tap(tid(page, 'recipes.key.save'));
    await expectText(tid(page, 'recipes.key.recipeapi'), 'Change the RecipeAPI.io key');
    await expectText(tid(page, 'recipes.source.recipeapi'), /0 of 500 used this month/);

    // Back on, for the rest of the suite.
    await scrollTo(page, 'recipes.source.wikibooks');
    await tap(tid(page, 'recipes.source.wikibooks'));
    await expectText(tid(page, 'recipes.source.wikibooks'), 'Wikibooks Cookbook, On');
  });
});
