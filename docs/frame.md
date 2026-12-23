# The kitchen frame

Facts about the wall display Dearth was built on, a Joyhong JT215M-H01
(Allwinner A133-class, board `ceres`). It is the T1 reference: what runs well
here runs well anywhere. SPEC §6.1 has the measured profile, SPEC §15 the
provisioning, and the wiki's *Wall display* page the steps for a family.

> **Where it is now.** The frame left the desk for good on 2026-12-13: no ADB,
> `deploy_frame.sh` or perf gate from here. Changes are checked in the web app
> and by CI. Since 2026-12-12 the device runs the owner's own LineageOS
> (Android 17, 64-bit, no FreeKiosk, Dearth as the Home app). Everything below
> describes the **stock ROM**, which other families' frames still run.

## Hardware and ROM

- **32-bit only** (`armeabi-v7a`, zygote32): every native dependency must ship
  armeabi-v7a, and CI builds `android-arm` for it.
- **Android 10 (API 29), test-keys, rooted adbd** on LAN port 5555 with no
  authorization. `deploy_frame.sh` and the app's own silent updater
  (`LocalAdb`) reach it that way.
- **No Google Play Services**, so no `google_sign_in` and no FCM: OAuth happens
  on the Hub. **No text-to-speech engine**: the Toybox's clips are bundled.
- **2 GB of RAM, `ro.config.low_ram=true`** → tier T1. 4× Cortex-A53 @ 1.5 GHz.
- **PowerVR GE8300**: its Vulkan driver is denylisted, so the engine picks
  Impeller on OpenGL ES. Bound by fill rate, with no clock headroom
  (`docs/performance.md`).
- **1080p at 56 Hz** (17.9 ms a frame); density override 173, about 1777×1000 dp
  in landscape.
- **No battery-backed clock**: it boots at its ROM's build date. `ClockCheck`
  and `ClockLayer` cover the app with "Setting the time…" and hold sync until
  the clock is plausible (FR-DSP-05).
- **Sensors**: ambient light (pt3r850) drives brightness and night-when-dark
  (FR-DSP-02); the accelerometer orients wall displays (`fullSensor`).
- **Emoji**: the system font stops at Emoji 12. `DearthEmoji.ttf`
  (`tool/fonts/make_emoji_font.sh`) holds the 136 single-code-point emoji it
  lacks, loads before the first frame (not on the web or Apple) and comes last in
  every fallback list.

## Kiosk

- **FreeKiosk** (pinned) is Device Owner and HOME in External App mode, locked to
  `app.dearth`.
- Dearth owns the way out: hold Home's clock for 3 s → Dearth's PIN → the kiosk
  menu. FreeKiosk's own is an invisible 48 dp button in the corner (five quick
  taps, then its PIN), and Dearth keeps that corner clear
  (`kKioskCornerClearance`).
- Its REST bridge on 127.0.0.1 does screen off and on, status and reboot
  (SPEC §13.9).
- Its boot screen can stick when the time jumps; `KioskWatch` unsticks it two
  minutes after boot.
- `deploy_frame.sh --no-kiosk` makes Dearth itself the Home app instead.

## Keyboard

- **HeliBoard 4.2** (pinned, no network) is the only keyboard enabled.
- The ROM's **AWBMS** background manager silently refuses to start services of
  apps off its list, so Dearth puts the keyboard back on it at every launch,
  over root adbd (`keyboard_allow.dart`). Any other service app will hit this.
- Dearth's fields ask for no auto-correct and close on a tap elsewhere.

## Traps

- **Never disable `com.waophoto.fota`**: every app crash-loops without it.
  `deploy_frame.sh` keeps the list of vendor apps.
- **`adb screencap` returns nothing** (FreeKiosk sets `disable-screen-capture`).
  Read the screen with `uiautomator dump`, where Flutter's semantics appear as
  content descriptions with bounds, or with the app's own remote screenshot
  (FR-ADM-02).
