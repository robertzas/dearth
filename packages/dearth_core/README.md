# dearth_core

What the Hub and every device share, in pure Dart with no Flutter imports:

- **`src/db/`**: the drift schema (`tables.dart`), migrations, `SyncStore`, which
  applies replicated changes, and `Mutator`, the only way to write synced data.
- **`src/sync/`**: the clock (HLC), changes (ops), merge rules, wire messages, and
  which tables each device role receives.
- **The domain**: `calendar/` (repeating events, quick add, reminders, holidays),
  `recipes/`, `kids/`, `toybox/` (each game's rules and the voice lines),
  `weather/`, `display/`, `home/`, `time/`.

After changing `tables.dart`, run `tool/codegen.sh` and follow the migration
rules in `AGENTS.md`. The contract is SPEC §8. Tests: `dart test`.
