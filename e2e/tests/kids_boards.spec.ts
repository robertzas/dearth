import { expect, test } from '@playwright/test';
import { expectText, hold, openDemo, scrollTo, tap, tid } from './helpers';

// Boards a parent puts up on the spot. The demo's kid is Ava; none is up.

test.describe('Kids’ boards', () => {
  test('FR-KID-09: First–Then: brush teeth, then a story', async ({ page }) => {
    await openDemo(page, '/kids');
    await tap(await scrollTo(page, 'kids.board.new.first_then'));
    await expect(tid(page, 'board.editor')).toBeVisible();
    await tap(await scrollTo(page, 'board.picture.brush_teeth'));
    await tap(await scrollTo(page, 'board.picture.story'));
    await tap(await scrollTo(page, 'board.show'));
    await expect(tid(page, 'screen.board')).toBeVisible();
    await expectText(tid(page, 'board.card.0'), 'First: Brush teeth, now');
    await tap(tid(page, 'board.card.0'));
    await expectText(tid(page, 'board.card.1'), 'Then: Story, now');
    await hold(page, tid(page, 'board.close'));
    await expectText(await scrollTo(page, 'kids.board'), 'First: Brush teeth, done');
  });

  test('FR-KID-10: a choice board shows what she picked', async ({ page }) => {
    await openDemo(page, '/kids');
    await tap(await scrollTo(page, 'kids.board.new.choice'));
    await tap(tid(page, 'board.question.snack'));
    await tap(await scrollTo(page, 'board.picture.apple'));
    await tap(await scrollTo(page, 'board.picture.banana'));
    await tap(await scrollTo(page, 'board.show'));
    await expectText(tid(page, 'board.title'), 'Which snack?');
    await tap(tid(page, 'board.card.1'));
    await expectText(tid(page, 'board.card.1'), 'Banana, picked');
    await hold(page, tid(page, 'board.close'));
    await expectText(await scrollTo(page, 'kids.board'), 'Picked: Banana');
  });
});
