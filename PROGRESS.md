# PROGRESS: where the build is

State only. Rules are in `AGENTS.md`, what to do next in `ROADMAP.md`, what waits on
the owner in `docs/owner.md`, history in the git log. Keep this under 40 lines.

## Resume after an interruption

1. Check the latest `build.yml` run on `main` (`python3 tool/start.py` shows it). If
   it failed, fix or revert that change and wait for green before anything new.
2. If **In progress** names unfinished work, resume or revert it.
3. Otherwise take the first package under **Next up** in `ROADMAP.md`, or the
   owner's request. Name it under **In progress**; clear that when it's done.

## In progress

Nothing.

## State (2026-12-27)

- M1 to M3 are built and shipping (SPEC §17), except what `ROADMAP.md` lists.
  README → What it does has the features; the Toybox has 62 games, all on.
- No known bugs. The 62 games were reviewed on 2026-12-23; nobody has watched a child
  play the reworked ones or listened to the new clips.
- **Not checked on a real weak display:** everything since 2026-12-07. CI's web
  check stands in for it (`docs/performance.md`).
- macOS and iOS builds are off in CI (`SKIP_APPLE=1`, `docs/owner.md`).

## Last sessions (newest first, at most 5)
- 2026-12-27: AUDIT: implemented the deepseek review fixes across security/trust boundaries,
  backups/Solo export, Hub concurrency/integrations, T1 performance, accessibility/toddler
  safety, honest states and CI/release guards; 260 sync seeds; note writing is now shipped;
  PR #1 review-wave fixes addressed (proof/PIN policy, restore safety, CSP/PWA, CI guards).
- 2026-12-25: SHIP-1: the Hub image is 233 MB unpacked (was 398). Toybox tests deal from
  a fixed seed; what fails in CI, and why: `docs/development.md` → Testing. Wiki updated.
- 2026-12-25: TEST-A: journeys for photos (folder, favorite, hide, remove), notes, the
  reward jar and asking for a reward; tests for toasts, PIN lockout and stepper. The PIN
  pad's "wait a moment" now goes when the wait ends. Nothing can write a note (FEAT-19).
- 2026-12-25: HUB-A: the Hub logs and applies ops in bulk (10,000 rows imported in 0.5 s,
  was 2.1 s, on a desktop), and the right admin password is stretched once, not per request.
- 2026-12-25: DRAW-1: backdrops, weather chart and launcher icons from images, no layer in
  a celebration, memory pressure clears every image cache, a new forecast redraws the chart.
