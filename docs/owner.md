# Waiting on the owner

What only the owner can do, try or unblock. Open **decisions** (`OWN-1`…) are in
`ROADMAP.md` → Decisions for the owner. Delete a line when it is done.

## To do or to try

- **Listen to the voice in the games**, above all the letter sounds (`letter_*`,
  `sound_*`), Color Mixer (`mixer_*`) and the boards (`board_*`). The newest are the batch of
  2026-12-23: `letters_hear`, `trace_lines`, `breathe_tap`, `music_*`, `toybox_*`,
  `stories_6`, `stories_14` to `stories_21`, `farm_ask_*`, `who_thats_*`,
  `balance_ask_fewer`, `balance_build`, `balance_even`, `sizes_biggest*`,
  `sudoku_*_any`, the numbers past ten in `hop_to_*`, `tally_*` and `counting_yes_*`,
  and five foods (`word_kiwi`, `word_pepper`, `word_cherries`, `word_donut`,
  `word_cupcake`). Machines checked
  every clip; nobody has heard them all. `python3 tool/sounds/voice.py <id>`
  makes new takes of one.
- **Bring the Hub's compose file up to date** (wiki → Updating → The Hub): the new
  `compose.yml`, and `dearth_update_token` once. Until then the Hub only reports
  new releases. While there, mount a NAS folder and set
  `DEARTH_BACKUP_COPY_DIR` (wiki → Backups), and keep `dearth_key` in a password
  manager: backups don't hold it.
- **Restoring a Hub backup**: stop the Hub (`docker compose stop dearth` or the
  service), then run `dearth_hub restore <backup.db> [--blobs-dir DIR]` in the
  Hub's environment/data directory (inside the container: `/app/bin/dearth_hub`).
  Restore refuses while a Hub is listening and verifies referenced blobs before
  swapping the database; the previous database is kept as
  `dearth.db.before-restore`. Set `DEARTH_SECRET_KEY` / `DEARTH_SECRET_KEY_FILE`
  to the same key that was used when the backup was made (the existing
  `<data>/secret.key` counts): the key is deliberately not in backups, and
  without it restored integration credentials and the admin password hash are
  undecryptable. Restore fails closed on a key that cannot decrypt the backup's
  secrets; `--allow-unreadable-vault` restores anyway for diagnosis, but the Hub
  will not overwrite or use the unreadable secrets. Keep a copy of `dearth_key`
  outside the Hub and backups; see wiki → Backups for the drill.
- **Connect Google Calendar** (wiki → Google Calendar; nothing opens to the
  internet). The live Hub still had the placeholder `DEARTH_PUBLIC_URL` on
  2026-11-30: delete it from `.env` and restart. Then try Settings → Photos → Add
  photos from Google Photos.
- **Pick the display's update policy**: Settings → Updates is still "When I tap".
- **Add the RecipeAPI.io and RapidAPI (Tasty) keys** in Settings → Recipes. Then
  record those two fixtures again from real answers
  (`packages/dearth_integrations/test/fixtures/recipeapi_search.json` and
  `tasty_list.json` follow the documented shapes).
- **Try the photo sources on the live Hub**: Amazon albums and folders are tested
  only against fixtures.

## Waiting on a date or on others

- **Git LFS is out of budget until 2027-01-01**: a push that adds LFS objects
  (fonts, images, sound effects) fails until then (AGENTS rule 13).
- **macOS and iOS builds are off** since 2026-12-22, when GitHub had no runners:
  the variable `SKIP_APPLE=1` leaves them out of CI and releases.
  `gh variable delete SKIP_APPLE` turns them back on. A one-off check without
  changing the variable: run the workflow manually with `force_apple=true`
  (`gh workflow run build.yml -f force_apple=true`; use sparingly, macOS runners cost more).
  Before re-enabling: add iOS `NSLocalNetworkUsageDescription` and the local-network ATS exception (OPS-14) and check a LAN Hub on a device.
