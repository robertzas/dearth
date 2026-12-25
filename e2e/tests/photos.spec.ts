import { expect, test } from '@playwright/test';
import { mkdirSync, utimesSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { crc32, deflateSync } from 'node:zlib';
import { expectText, goTo, idsUnder, pairedPage, scrollTo, tap, tid, tids, typeInto } from './helpers';

/** A [size]-pixel square PNG of one color. */
function png(rgb: [number, number, number], size = 64): Buffer {
  const chunk = (type: string, data: Buffer): Buffer => {
    const body = Buffer.concat([Buffer.from(type), data]);
    const out = Buffer.alloc(body.length + 8);
    out.writeUInt32BE(data.length, 0);
    body.copy(out, 4);
    out.writeUInt32BE(crc32(body), body.length + 4);
    return out;
  };
  const header = Buffer.alloc(13);
  header.writeUInt32BE(size, 0);
  header.writeUInt32BE(size, 4);
  header.set([8, 2, 0, 0, 0], 8); // 8 bits, RGB
  const row = Buffer.concat([Buffer.from([0]), ...Array.from({ length: size }, () => Buffer.from(rgb))]);
  const pixels = Buffer.concat(Array.from({ length: size }, () => row));
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk('IHDR', header), chunk('IDAT', deflateSync(pixels)), chunk('IEND', Buffer.alloc(0))]);
}

test.describe('Photos', () => {
  test('FR-PHO-07: add a folder, favorite one photo, hide another, and remove the folder', async ({ browser, baseURL }, info) => {
    test.skip(info.project.name !== 'wall-l', 'the Hub keeps the sources; one display is enough');
    // A folder per try, with colors of its own: a photo the Hub has already is the same photo.
    const run = Date.now();
    const folder = join(process.env.DEARTH_E2E_PHOTOS!, `trip-${run}`);
    mkdirSync(folder);
    for (let i = 0; i < 3; i++) {
      const file = join(folder, `${i}.png`);
      writeFileSync(file, png([60 + i * 80, run & 255, (run >> 8) & 255]));
      const taken = new Date(`2026-06-0${i + 1}T18:00:00Z`);
      utimesSync(file, taken, taken);
    }

    const page = await pairedPage(browser, baseURL!);
    await goTo(page, 'photos');
    const before = new Set(await idsUnder(page, 'photos.item.'));
    await goTo(page, 'settings');
    await tap(await scrollTo(page, 'settings.nav.photos'));
    await tap(await scrollTo(page, 'photos.add.folder'));
    await typeInto(page, 'photos.source.input', folder);
    await tap(tid(page, 'photos.source.save'));
    await expectText(tids(page, 'photos.source.').last(), '3 photos · ok', 60_000);

    // Newest first: June 3, 2, 1.
    await goTo(page, 'photos');
    const fresh = async (): Promise<string[]> => (await tids(page, 'photos.item.').evaluateAll((els) => els.map((e) => e.getAttribute('flt-semantics-identifier')!))).filter((id) => !before.has(id));
    await expect.poll(async () => (await fresh()).length).toBe(3);
    const [newest, middle, oldest] = await fresh();

    await tap(tid(page, newest));
    await expectText(tid(page, 'photos.viewer'), 'June 3, 2026');
    await tap(tid(page, 'photos.viewer.favorite'));
    await expect(tid(page, 'photos.viewer')).toHaveCount(0);
    await tap(tid(page, middle));
    await tap(tid(page, 'photos.viewer.hide'));
    await expect(tid(page, middle)).toHaveCount(0);

    await tap(tid(page, 'photos.filter.favorites'));
    await expect.poll(fresh).toEqual([newest]);
    await tap(tid(page, 'photos.filter.hidden'));
    await expect.poll(fresh).toEqual([middle]);
    await tap(tid(page, 'photos.filter.all'));
    await expect.poll(fresh).toEqual([newest, oldest]);

    // Removing the folder takes its photos off every display.
    await goTo(page, 'settings');
    await tap(await scrollTo(page, 'settings.nav.photos'));
    await tap(tids(page, 'photos.source.').last());
    await expectText(tid(page, 'photos.source.sheet'), folder);
    await tap(tid(page, 'photos.source.remove'));
    await tap(tid(page, 'dialog.confirm.ok'));
    await expectText(tid(page, 'toast'), 'Removed Photo folder');
    await goTo(page, 'photos');
    await expect.poll(fresh).toEqual([]);
  });
});
