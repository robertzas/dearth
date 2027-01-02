# Dearth — Product & Engineering Specification

> **Dearth** is a family command center for wall-mounted touchscreens: shared
> calendar, meals and recipes, chores and rewards, a toddler toybox, music,
> photos, and weather. It runs fast on a cheap Android frame, looks good
> enough to leave on the wall, and keeps the family's data on its own
> hardware.

| | |
|---|---|
| **Status** | Living contract: change it in the same commit as the behavior. Build status lives in `PROGRESS.md`, open work in `ROADMAP.md`. Text marked *planned* isn't built yet. |
| **Owner** | Robert Z |
| **Edition** | Native Flutter app + optional self-hosted Hub (supersedes `../dearth_webapp` and `../dearth_flutter`) |

**How to read this document.** Requirements carry stable IDs (`FR-CAL-07`)
for use in code comments, tests, issues and PRs. Every requirement carries a
milestone tag (`[M1]` … `[M5]`, defined in §17). **MUST / SHOULD / MAY**
follow RFC 2119. ★ marks a suggestion that goes beyond the original brief
and is open for debate. Measured facts about the target hardware are dated;
re-measure before relying on them for new decisions.

---

## Table of contents

1. [Vision & product pillars](#1-vision--product-pillars)
2. [Reference household & devices](#2-reference-household--devices)
3. [Goals, non-goals & success metrics](#3-goals-non-goals--success-metrics)
5. [Competitive parity (Skylight, Hearth)](#5-competitive-parity-skylight-hearth)
6. [Target hardware & performance envelope](#6-target-hardware--performance-envelope)
7. [System architecture](#7-system-architecture)
8. [Data model & sync](#8-data-model--sync)
9. [Identity, roles, security & privacy](#9-identity-roles-security--privacy)
10. [Feature specifications](#10-feature-specifications)
11. [UX & design system](#11-ux--design-system)
12. [Performance engineering](#12-performance-engineering)
13. [Integrations](#13-integrations)
14. [The Hub server](#14-the-hub-server)
15. [Kiosk deployment & device management](#15-kiosk-deployment--device-management)
16. [Quality & engineering practices](#16-quality--engineering-practices)
17. [Roadmap & milestones](#17-roadmap--milestones)
18. [Risks & mitigations](#18-risks--mitigations)
19. [Open questions](#19-open-questions)
20. [Appendices](#20-appendices)

---

## 1. Vision & product pillars

Dearth gives a family two things:

- **The five-second glance.** Anyone, from across the kitchen, knows what's
  happening today, what's for dinner, and whether to grab an umbrella.
- **The five-minute delight.** A two-and-a-half-year-old can spend five happy
  minutes in the Toybox, run her bedtime routine by herself, or put a
  sticker in her book, and nothing she taps can break the family's data.

It does this without a subscription, without sending the family's life to a
vendor cloud, and on hardware that costs a fraction of a Skylight or Hearth.

### Product pillars

| # | Pillar | What it means in practice |
|---|---|---|
| P1 | **Glanceable** | Today, the next event, weather and dinner are readable at 3 m. One screen answers "what's happening today?" |
| P2 | **Delightful & professional** | One coherent design system, purposeful motion, celebration moments, no rough edges, empty states that invite action. |
| P3 | **Fast on weak hardware** | Smooth at the target's 56 Hz on a 4× Cortex-A53, 2 GB, PowerVR GE8300 frame. Performance budgets are enforced, not hoped for (§12). |
| P4 | **Local-first & private** | Every screen renders from on-device data and keeps working offline. Credentials live on the Hub only. No telemetry. |
| P5 | **Toddler-proof, toddler-joyful** | Nothing destructive is reachable by small hands. Games and charts grow with her from 2 to 5. |
| P6 | **Open & portable** | One codebase for Android, iOS, web and desktop. The Hub runs anywhere Docker does: SQLite by default, Postgres *planned*. Every integration is pluggable, so other families can run Dearth with a different setup. |

---

## 2. Reference household & devices

We design for this household first and generalize second. Everything below
is optional or pluggable for other families.

| Aspect | Reference household |
|---|---|
| People | 2 adults (one Android phone, one iPhone); daughter aged 2.5. Design for ages 2–5. Profiles also cover caregivers, grandparents, guests and pets. |
| Home infrastructure | Home server running Docker with Postgres available; **Home Assistant**; an **HTTPS domain** reaching the server (reverse proxy). |
| Displays | **Kitchen hub:** 27" 1080p Android frame (Joyhong JT215M-class, portrait or landscape). **Toddler's room** and **entryway/office** tablets (future). **Phones and laptops** as companions. |
| Calendars | Google Calendar (two-way). |
| Photos | **Amazon Photos** (primary library), Google Photos, Immich, and a NAS folder. |
| Weather | Owns a **Weather Underground PWS with an API key**. Dearth must also work fully without a key. |
| Music | YouTube / YouTube Music, Spotify, Amazon Music, own song files. |
| AI | Not in v1. Specified as a pluggable provider, decision deferred (§10.16). |

**Generalization test.** A family with one Android tablet, a Google account
and no server MUST be able to install Dearth and get calendar, weather,
photos (local or shared-link), recipes, chores and the toybox (§7.2).

---

## 3. Goals, non-goals & success metrics

### 3.1 Goals

- **G1:** Match or beat Skylight and Hearth on the core family experience (§5).
- **G2:** Two-way Google Calendar sync with near-real-time updates.
- **G3:** Recipe discovery with serving scaling, a meal plan, and a
  consolidated shopping list. Plan-aware recipe recommendations reuse
  ingredients already being bought.
- **G4:** A toddler-first chores, routines and rewards system that scales to
  age 5 and to adult household chores.
- **G5:** A Toybox of creative and thinking games for ages 2–5, plus a
  curated music page.
- **G6:** A photo screensaver fed by Amazon shared albums, Google Photos,
  Immich and NAS folders, with in-app browse-and-select.
- **G7:** A weather dashboard built on the family's own WU station when
  available. It covers a week or more of daily forecast, the next 24 h
  hourly, rain chance and amount, and sunshine through the day.
- **G8:** Multiple displays and phones share one family state that stays in
  sync, with per-device roles.
- **G9:** Performance and polish that feel professional on the weakest
  target device.
- **G10:** Distributable: no hard dependency on this household's setup.

### 3.2 Non-goals (v1)

- Multi-household SaaS or any Dearth-operated cloud.
- General photo management (editing, uploading to Amazon or Google).
- Video calling and voice assistants. Voice is considered post-v1 via Home
  Assistant Assist.
- Replacing Home Assistant. Dearth integrates; it doesn't duplicate HA.
- Ads, paywalls, or engagement-maximizing dark patterns (especially in kid
  areas).
- Running on Android below 10 (API 29) on display devices. The phone
  companion follows Flutter's minimum.

### 3.3 Success metrics (measured on the JT215M unless noted)

Frame-time, jank, cold-start, memory and CPU budgets live in §12.1; the
whole-product metrics are:

| Metric | Target |
|---|---|
| Screensaver crossfade between 1080p photos | 0 dropped frames, p99 ≤ 17.9 ms |
| Resume from background | ≤ 300 ms |
| Change on phone → visible on LAN displays | p95 ≤ 1 s |
| Google Calendar change → visible on display | ≤ 15 s with push channels; ≤ 10 min fallback |
| Unattended kiosk uptime without app restart | ≥ 30 days |
| Toddler safety | 0 destructive actions reachable in a 30-minute random-tap fuzz of kid surfaces (§16.1) |

---

## 5. Competitive parity (Skylight, Hearth)

The bar (G1) is Skylight's and Hearth's core family experience (calendar
sync and views, profiles, lists, chores and rewards, meal planning, photo
screensaver, companion app, parental lock) with no subscription, plus what
neither has: the Toybox, kids' music, Home Assistant, per-room roles and
self-hosting. Each requirement's milestone tag says when it lands.

---

## 6. Target hardware & performance envelope

### 6.1 Measured device profile: kitchen frame (ADB, 2026-10-02)

| Property | Value | Consequence |
|---|---|---|
| Model | Joyhong JT215M-H01, Allwinner `sun50iw10p1` (A133-class), board `ceres` | Vendor quirks: `tool/deploy_frame.sh` handles them; the working facts are in `docs/frame.md` |
| CPU | 4× Cortex-A53 @ 1.51 GHz, `schedutil` | Little cores only. Keep UI-isolate work small; push parsing to isolates. |
| ABI | **32-bit only:** `armeabi-v7a`, `zygote32`, no 64-bit ABI list | Build `android-arm`. Every native dependency MUST ship armeabi-v7a. |
| RAM | 2 GB total, ~1.0 GB free; **`ro.config.low_ram=true`**; Java heap limit 128 MB | Aggressive low-memory killer. Strict image-cache and keep-alive budgets. |
| GPU | **PowerVR Rogue GE8300**, GLES 3.2 (driver build 1.11, 2019); Vulkan 1.0.3 | Flutter 3.47's Impeller rejects this Vulkan driver ("Known bad Vulkan driver… falling back to OpenGLES") → **Impeller OpenGL ES backend**. The Skia opt-out exists but is deprecated (§12.2). |
| Display | 1080×1920 native portrait panel; app currently landscape 1920×1080; **56 Hz** (17.9 ms frame budget) | Both orientations are first-class. Budget frames for 56 Hz, not 60. |
| Density | Physical 230 dpi, **override 173 dpi** → devicePixelRatio ≈ 1.08 | Logical canvas ≈ **1777 × 1000 dp** in landscape. The reported physical dpi is bogus (187×57), so physical size must be configured (§11.2). |
| Android | 10 (API 29), patch 2020-11, `test-keys`, `ro.secure=0`, rooted adb | `minSdk` 29 for displays is fine; Flutter's default minimum is 24. |
| Google Play Services | **None** | No `google_sign_in` or FCM on the frame. OAuth happens on the Hub. |
| System WebView | `com.android.webview` 124.0.6367.219 (already upgraded) | Fine for embedding the YouTube player only. |
| Sensors | Accelerometer (Mi3da), **ambient light** (pt3r850). **No proximity sensor, no camera** (despite feature flags). | Light sensor → auto brightness and night mode. Wake on presence must come from Home Assistant motion sensors. |
| Audio | Speaker; no TTS engine installed | Use parent-recorded clips and Home Assistant TTS (§13.8) for voice; the Toybox bundles pre-generated clips (FR-TOY-07). |
| Storage | 26 GB, 24 GB free | Plenty for photo and music caches (default caps in §12.5). |
| Kiosk | FreeKiosk v2.0.0-beta.4 is Device Owner and HOME launcher | Phase 1 runs Dearth under FreeKiosk **External App mode** (§15). |

### 6.2 Device classes & performance tiers

Every device classifies itself at startup. Users can override the result in
Settings → Device → Advanced.

| Tier | Typical device | Detection heuristic | Effects policy |
|---|---|---|---|
| **T1 (low)** | JT215M frame, cheap 2 GB tablets | RAM ≤ 3 GB, or Impeller-GLES on PowerVR, Mali-4xx or Adreno 3xx | No runtime blurs. Ambient animations capped at 30 fps. Celebrations ≤ 120 particles. Ken Burns off by default. Image cache 48 MB. Keep-alive: Home + current screen. |
| **T2 (mid)** | 4 GB tablets with Vulkan | RAM 3–6 GB, Impeller-Vulkan | Light blurs allowed on small regions. Ken Burns on. Celebrations ≤ 300 particles. Image cache 96 MB. |
| **T3 (high)** | Modern phones, desktops, web on laptops | RAM > 6 GB or desktop | Full effects. Image cache 160 MB. |

| Display class | Rule (logical size) | Layout |
|---|---|---|
| **Wall-L** | width ≥ 1280 dp and landscape | Left navigation rail, 12-column grid, 3-column Home |
| **Wall-P** | height ≥ 1280 dp and portrait | Bottom navigation bar, 6-column grid, stacked Home |
| **Tablet** | shortest side 600–1279 dp | Rail or bottom bar by orientation, 8-column grid |
| **Phone** | shortest side < 600 dp | Bottom bar, single column, companion-first IA |

---

## 7. System architecture

### 7.1 Overview

```
 ┌──────────────────────────────── Home LAN ─────────────────────────────────┐
 │                                                                           │
 │  Kitchen frame (T1)        Kid-room tablet        Entry tablet            │
 │  FreeKiosk → External App  Dearth app             Dearth app              │
 │  ┌──────────────────────┐                                                 │
 │  │ Dearth app (Flutter) │  Phones: Android app (Flutter) · iPhone PWA     │
 │  │ ├ UI + design system │  Laptops: web app (Flutter web) for admin       │
 │  │ ├ Local replica      │                                                 │
 │  │ │  (drift/SQLite)    │                                                 │
 │  │ └ Sync client ───────┼──── WebSocket + HTTP ─────┐                     │
 │  └──────────────────────┘                           ▼                     │
 │                         ┌─────────────────────────────────────────────┐   │
 │                         │ Dearth Hub  (Docker · Dart AOT binary)      │   │
 │                         │ ├ Sync service: op log, LWW merge, fan-out  │   │
 │                         │ ├ Store: SQLite (Postgres planned)          │   │
 │                         │ ├ Blob store + media pipeline (libvips)     │   │
 │                         │ ├ Scheduler & jobs                          │   │
 │                         │ ├ Integration workers ──────────────────────┼───┼──▶ Google Calendar / Photos Picker
 │                         │ │  calendar · weather · photos · recipes    │   │    Weather Underground · Open-Meteo · NWS
 │                         │ │  music · Home Assistant                   │   │    Amazon shared albums · Immich
 │                         │ └ Web: companion PWA, admin, OAuth          │   │    TheMealDB · Spoonacular · recipe URLs
 │                         │        callbacks, webhooks (HTTPS domain)   │   │    Spotify · YouTube oEmbed
 │                         └───────────────┬─────────────────────────────┘   │
 │                                         └── LAN ──▶ Home Assistant         │
 └───────────────────────────────────────────────────────────────────────────┘
```

**Principles**

1. **Local-first UI.** Widgets read only the local database through reactive
   queries. The network is never on the interaction path. Every screen
   works offline using last-known data.
2. **One integration engine.** The Hub owns all provider credentials,
   polling, webhooks and quotas. Displays never talk to Google, Amazon or
   other vendors directly. One weather fetch serves every device.
3. **Push, don't poll.** Devices hold one WebSocket to the Hub and receive
   changes as they happen. There are no per-device polling loops.
4. **One language.** Dart everywhere (app, Hub, shared core), so models,
   validation, sync logic, recurrence and the recipe algorithms are written
   once and tested once.
5. **Everything observable.** Every device reports health, versions, tier,
   renderer and performance counters to the Hub's admin view.

### 7.2 Deployment modes

| Mode | Who it's for | How it works | Limits |
|---|---|---|---|
| **Hub mode** (recommended) | This household; homelabbers | Hub in Docker (`docker compose up`); any number of devices pair with it; remote access via HTTPS domain | Needs an always-on host |
| **Solo mode** (owner request 2026-10-08) | One device, no server | "Run it on this device" at first run (native platforms; not the web, which a Hub serves): the household name, the first grown-up and a four-digit PIN. The **Hub itself runs inside the app**, in a background isolate listening on 127.0.0.1 only (the same code a server runs: sync, jobs, integrations, blobs, recipe search), and the app pairs with it as an admin like with any Hub, so every feature works as it does at home. The Hub's data lives in the app's support folder; it starts with the app, keeps its port across restarts when free, and restarts if it falls over. Settings → Hub & devices moves the household **to a Hub** (its address and admin password) or **from a Hub** to running on its own; both copy the family's data and the pictures it points at (§8.7) | One device: other screens can't join. Runs only while the app does. No libvips on devices: photos are kept and served full size (the app decodes them at display size). Integration keys and Google sign-ins don't move with the household. Leaving the mode without moving deletes the household |
| **Hub-on-device** `[M5]` ★ | Families without a server | The same Hub runtime (pure Dart) runs inside an always-on tablet; other devices pair to it. Builds on Solo mode's built-in Hub: listen on the LAN instead of 127.0.0.1 | Weak devices pay the CPU cost; Google OAuth needs a phone-assisted flow |
| **Toybox only** | A kid's tablet or phone, in the car or away from home (owner request 2026-10-08) | "Just the Toybox" at first run: the child's name and age, what they call the grown-up (for the name games), a four-digit grown-up PIN. The device holds a household of those two, shows only the Toybox (no navigation; every other route leads back to it) and a trimmed Settings (Toybox, People, This display, Toybox mode, About) behind the PIN. Nothing syncs and the Toybox makes no network calls (on Android the app still checks GitHub for updates, §9.6); levels and played games stay on the device | One child per setup. No Hub data (no family faces for Who's That?, no forecast for Weather Dress-Up, which pretends). Leaving the mode clears the device before it connects to a Hub |
| **Web dev mode** | Development | Flutter web build against a local Hub (`docker compose -f compose.dev.yml`) or a seeded in-memory Hub | Not for production displays |

### 7.3 Repository layout (Dart pub workspace)

`AGENTS.md` → Layout keeps the current map: `apps/dearth_app` (every
platform), `hub/dearth_hub`, `packages/dearth_core` (pure Dart: schema,
sync, domain), `packages/dearth_integrations` (provider adapters, used by
the Hub and Solo mode), `packages/dearth_ui` (design system), `e2e/`,
`tool/`, `skills/`.

### 7.4 Technology stack

Exact versions are in the lockfiles. Rows marked *planned* aren't in the code yet.

| Concern | Choice | Rationale / rejected alternatives |
|---|---|---|
| Client | **Flutter 3.50.x (stable), Dart 3.14** | Native AOT on armv7, one codebase for Android, iOS, web and desktop. Requested by the owner. |
| State | **Riverpod 3.5** (`select`-based fine-grained rebuilds) | Mature and testable. The previous edition already used it. Signals is a viable alternative but less proven for this team. |
| Routing | **go_router 18** with `StatefulShellRoute` | Deep links (web URLs), per-tab stacks, explicit keep-alive control |
| Local DB | **drift 2.36** + **sqlite3 3.x** (FFI on native; WASM on web) | Relational, reactive `watch()` streams, migrations, background isolate. Rejected: Hive (no queries), Isar (maintenance risk), ObjectBox (licensing and armv7). |
| Hub DB | drift on SQLite. **Postgres** (`DEARTH_DB_URL`) is *planned*: `SyncStore` needs dialect-aware SQL first (`?` vs `$n` placeholders). Setting `DEARTH_DB_URL` fails startup until it is implemented | Same schema definitions on client and Hub. Owner's Postgres is optional, never required. |
| Sync | **Custom field-level LWW with Hybrid Logical Clocks** (§8.4) | Rejected: PowerSync (needs Postgres logical replication plus extra services), ElectricSQL (read-path only), Firebase/Supabase (cloud or heavy), Dart CRDT libraries (`crdt_sync` unmaintained since 2024). Data volume is small; the protocol stays small. |
| Hub HTTP | **shelf 1.4** + shelf_router + web_socket_channel | Stable and minimal. Rejected: Serverpod (Postgres-first, its own codegen and protocol), dart_frog (adds little here). |
| Serialization | drift-generated row classes; hand-written `toJson`/`fromJson` for API DTOs | Codegen is drift_dev only |
| Images | Hub-rendered derivatives (**libvips** in the Hub image) + decoding at the size shown + a device picture cache (§8.4.7) | Decoding originals on a Cortex-A53 is the main jank and memory risk. Rejected: `cached_network_image` (no control over sizing or offline guarantees). |
| Audio | **flutter_soloud** (sound effects and voice clips, low latency; WebAudio on the web) + **just_audio** (*planned*, with the Music box: streaming, gapless) | Toddler instruments need low latency; music needs streaming and gapless playback |
| Embedded web | `webview_flutter` + `youtube_player_iframe` (*planned*, with the Music box) | YouTube only (§13.7) |
| Animation | Implicit/explicit animations + `CustomPainter` + sprite sheets. Rive only if it passes the T1 benchmark. **No Lottie on T1.** | Predictable cost on Impeller-GLES |
| Charts | Custom painters (weather, progress) | Exact design control, cached pictures, no heavy chart library |
| Calendar views | **Custom** time-grid, month and agenda renderers | Performance and design control. Rejected: Syncfusion (license, weight), kalender/table_calendar (styling limits). |
| Icons & illustration | Material icons + system emoji (with the bundled `DearthEmoji` fallback, §11.3), drawn once into images by `DEmoji`; scenes and game art painted in code. Fluent Emoji and `vector_graphics` are *planned* | Rich, friendly, cheap to draw |
| Testing | flutter_test, `package:test`, Playwright on the web build, integration_test (the perf gate). Goldens (`alchemist`) and on-device `patrol` are *planned* | §16 |
| Hub packaging | `dart compile exe` → slim Debian image with libvips; multi-arch (amd64, arm64); SQLite only (Postgres *planned*, no Compose profile yet) | Small, fast-starting, ARM-friendly (Raspberry Pi) |

### 7.5 Architecture decisions (ADR summary)

- **ADR-01 Native Flutter, not a WebView app.** L1 showed WebView apps are
  slow on this hardware. Flutter AOT with Impeller-GLES is the best
  available renderer here. Re-evaluate only if the M0 benchmark fails.
- **ADR-02 Hub + local-first replicas.** Gives multi-device sync, offline
  operation, and a single place for credentials and quotas. Displays stay
  fast because reads are local.
- **ADR-03 Custom HLC field-level LWW sync.** Off-the-shelf options are
  heavier than the problem or tied to Postgres or a cloud. Our data is small
  and mostly human-paced. Append-only ledgers and deterministic IDs remove
  the hard conflict cases (§8.4).
- **ADR-04 SQLite by default, Postgres optional (*planned*).** Zero-admin for
  other families; the owner can point the Hub at existing Postgres
  (`DEARTH_DB_URL`) once it is implemented. Until then, setting it fails
  startup instead of silently using SQLite.
- **ADR-05 Integrations run only on the Hub** (in Solo mode, the Hub built
  into the app). Tokens
  never land on wall devices. Quotas are shared. Webhooks need a
  server-reachable URL anyway.
- **ADR-06 No Amazon credentials, ever.** Shared-album links only (L2).
- **ADR-07 Design for Impeller-GLES on PowerVR.** Don't rely on the
  deprecated Skia fallback. Enforce design rules (§12.3) instead.
- **ADR-08 Custom calendar rendering.** The calendar is the product's
  centerpiece; it must hit frame budgets and match the design system exactly.
- **ADR-09 FreeKiosk External App mode first.** Device-owner launcher mode
  and silent OTA updates come later (§15).

---

## 8. Data model & sync

### 8.1 Storage

| Where | Engine | Notes |
|---|---|---|
| Device (native) | drift + sqlite3 (FFI), WAL, `NativeDatabase.createInBackground` | All database I/O runs on a background isolate. The UI isolate only receives query results. |
| Device (web) | drift + sqlite3.wasm on IndexedDB (§12.10) | Same schema and queries |
| Hub | drift on SQLite file `/data/dearth.db`; Postgres via `DEARTH_DB_URL` is *planned* (setting it fails startup) | Snapshot backups nightly (§8.7) |
| Blobs (photos, audio, drawings, avatars) | Content-addressed files `/data/blobs/<sha256[0:2]>/<sha256>` on the Hub. Device-side LRU cache in the app's cache folder (§8.4.7). | Derivative variants keyed `sha256 + variant` (§14.5) |

The device database is a **replica**, not the source of truth. A wiped
device re-bootstraps from the Hub in seconds (§8.4.6). In Solo mode the
Hub built into the app holds the source of truth in its own database (in
the app's support folder, with the Hub's nightly backups); the device
database stays a replica of it.

### 8.2 Entity overview

Grouped by domain. Every synced table includes the sync columns from §8.3.

| Domain | Tables (key columns) |
|---|---|
| Household & people | `household` (name, timezone, locale, units, week_start, location) · `profile` (name, nickname, role: adult/child/caregiver/guest/pet, color, avatar_blob, birthday, kid_stage, buddy, pin_hash) · `device` (name, role, tier, orientation, scale, scopes, schedules) · `setting` (scope: household/device/profile, key, value JSON) |
| Calendar | `calendar_source` (kind: local/google/ics/caldav, account_id, remote_id, color, default_profile_id, writable, visible_on_roles) · `event` (source_id, remote_id, remote_source_id, etag, title, icon, start, end, all_day, tz, rrule, exdates, recurring_parent_id, original_start, location, notes, countdown, reminder_minutes[]) · `event_profile` (event_id, profile_id) · `countdown` |
| Lists & notes | `list` (kind: shopping/todo/packing/custom, visibility, provider) · `list_item` (text, qty, unit, category, checked, sort_key, assignee, source_refs) · `note` (kind: sticky/announcement/doodle, body, blob, color, expires_at, targets) |
| Meals | `recipe` (source, source_id, url, title, image_blob, servings, times, cuisine, tags, diets, rating_avg) · `recipe_ingredient` (raw, qty, unit, name_norm, prep, optional, group) · `recipe_step` · `meal_slot` (breakfast/lunch/dinner/snack…) · `meal_plan_entry` (date, slot, recipe_id or title, servings, leftovers_of, notes, profiles) · `shopping_item` (derived + manual; see §10.5) · `pantry_staple` · `recipe_rating` (recipe_id, profile_id, score, at) |
| Kids & chores | `chore` (title, icon/photo blob, voice_blob, rrule, assignees or anyone, reward spec, needs_approval, window, stage) · `chore_instance` (deterministic id; date, profile, status, completed_at, approved_by) · `routine` / `routine_step` (icon, photo, voice, timer_s, song) · `routine_run` · `reward` (kind: item/surprise/family goal, cost, image) · `redemption` · **`ledger_entry`** (append-only: profile, currency: star/sticker/heart/jar, delta, reason, ref) · `sticker_placement` (page, sticker, x, y, scale, rot) · `feeling_entry` |
| Toybox & music | `game_progress` (append-only: game, level, result, duration) · `game_settings` · `artwork` (blob, game, profile) · `music_tile` (source: file/youtube/spotify/ha, ref, art_blob, title, order, profile) · `story_recording` |
| Photos | `photo_source` (kind: amazon_share/google_picker/immich/folder, config) · `photo_item` (source_id, remote_id, taken_at, w, h, orientation, location, people[], blob_refs) · `photo_collection` (name, rules JSON, schedule) · `photo_state` (hidden, favorite) |
| Weather | `weather_snapshot` (Hub-written; current, hourly, daily, alerts JSON, sources, fetched_at). Read-only on devices. |
| Home & devices | `home_layout` (role, orientation, widgets JSON) · `timer` (label, duration, started_at, paused_at, device_scope) · `ha_tile` (entity_id, kind, room, kid_safe) |
| System | `integration_account` (**Hub-only, never synced**: provider, encrypted secrets, health) · `op_log` (Hub) · `sync_state` (device cursor) · `audit_log` (append-only) |

### 8.3 Conventions

- **IDs:** UUIDv7 (time-sortable) for user-created rows. **Deterministic
  UUIDv5** for rows with a natural key, so two devices creating "the same"
  row converge on one ID. Examples: `chore_instance` = v5(chore_id, date,
  profile_id); `shopping_item` derived from the plan = v5(name_norm, unit
  dimension, period).
- **Time:** instants are stored UTC (ISO-8601). Local dates are
  `YYYY-MM-DD` in the household timezone. Recurrence uses RFC 5545 RRULE
  with an explicit TZID. All-day events never shift across zones.
- **Sync columns on every synced table:** `id`, `_hlc` (JSON map field →
  HLC of last write), `_row_hlc` (max HLC), `_seq` (Hub sequence of last
  applied op), `deleted` (tombstone flag, itself an LWW field).
- **Ordering:** fractional-index `sort_key` strings, so concurrent reorders
  converge and moving one item writes one row.
- **Money and counts:** never stored as mutable counters. Balances are sums
  over append-only ledgers.

### 8.4 Sync protocol (v1)

#### 8.4.1 Clocks
Each node (device or Hub) keeps a **Hybrid Logical Clock**: 48-bit physical
ms + 16-bit counter, tie-broken by `node_id`. The encoding is a fixed-width,
lexically sortable string `"{ms:012x}{ctr:04x}-{node}"`. On receiving
remote ops a node advances its clock (standard HLC receive rule). At start it
goes on from the newest stamp in its own database, so an edit made after an
offline restart with the clock behind still beats the ones before it. The Hub
rejects ops more than 10 minutes in the future (unless its own clock has
already reached that stamp) and flags that device's clock in diagnostics. A
device whose ops were rejected starts again from the snapshot's newest stamp.

#### 8.4.2 Operations
```json
{
  "op": "0192f4c4-…",                // UUIDv7, idempotency key
  "t": "event",                      // table
  "id": "0192f4c1-…",                // row id
  "k": "upsert",                     // upsert | insert_only | delete
  "f": { "title": "Swim lesson", "start": "2026-10-03T23:30:00Z" },
  "h": "019a3b7c2f10-0003-dev7",     // HLC
  "a": "profile:mom",                // actor (optional; required for gated ops)
  "v": 3                             // schema major version
}
```
**Merge rule (field-level LWW):** for each field `f`, apply the incoming
value iff `op.h > row._hlc[f]`. Deletes set `deleted=true` with an HLC like
any field. Because ties are impossible (the node id breaks them), every
node converges to the same state regardless of arrival order.

#### 8.4.3 Exchange
- **Push:** the device sends batches of unacknowledged ops (≤ 500 per batch)
  over the WebSocket. The Hub authenticates, validates (schema, ACL, gated
  actions, value constraints), assigns a monotonic `seq`, appends to
  `op_log`, merges into its materialized tables, and acks. **Rejected ops
  return a reason**; the device rolls back the optimistic local change and
  shows a non-blocking toast. A batch is written in a few statements, with
  the result of its ops sent one by one: a rule that reads a table (the jar,
  the acting grown-up) sees the ops before it in the batch.
- **Fan-out:** accepted ops are broadcast to every connected device whose
  scopes match (§8.5), typically within 100 ms on the LAN.
- **Pull:** on (re)connect, the device sends `since=<last seq>` and receives
  missed ops page by page, then switches to live mode. Changes made while it
  catches up wait on the Hub, 5,000 ops at most: past that the Hub closes the
  socket, and the device reconnects and goes on from its cursor.
- **Offline:** devices queue ops durably (an outbox table) and work fully
  offline. Nothing user-entered is ever dropped silently.

#### 8.4.4 Special cases
| Case | Rule |
|---|---|
| Append-only tables (`ledger_entry`, `game_progress`, `audit_log`, `feeling_entry`) | `insert_only` ops. The Hub rejects a device's updates and deletes on these tables, and an insert that carries `deleted` (reason `append_only`); the device then repairs itself from a snapshot. No conflicts possible; concurrent inserts of the same deterministic id converge first-writer-wins (lowest HLC). |
| Natural-key rows (chore instances, derived shopping items) | Deterministic v5 IDs; concurrent creation merges field-wise |
| Approvals and grants (approve chore, redeem reward, adjust stars) | Gated ops: must carry an actor with an adult role and come from a device whose role allows it. The Hub verifies, and the ledger entry is written **by the Hub** as a consequence, so balances can't be forged by a kid-room device. A chore completion freezes its reward terms (stars, jar tokens, sticker, approval rule) on the chore instance, so later edits or deactivation do not erase what was already earned; a grant's net for a reference/currency may not exceed zero (a second grant needs the matching undo first), and its date must be within two days of the household's today. |
| Opening a full reward jar (FR-KID-13) | The kid's own, from any device and without a grown-up: the Hub accepts a `jar_reveal` entry when her jar balance on the Hub covers it, and refuses it otherwise. An op the Hub already has is acknowledged before any rule runs, so a jar opened just before the connection dropped stays open. |
| Integration-owned fields (Google `etag`, `remote_id`, `remote_source_id`, sync metadata) | Written only by the Hub node. The Hub rejects device writes to them. |
| How a sync went (a source's status, the `integrations.status` setting) | An op only when it says something new. Most runs find nothing, and an op each time would fill the log and wake every display. When each integration last ran and last worked stays on the Hub, which tells whoever asks (`/api/admin/status`, FR-ADM-05). |
| Edits to Google-backed events | A device edit syncs to the Hub; the Hub's Google worker pushes it upstream (outbox) and writes back etag/ids (§13.2). |
| Clock skew | HLC tolerates skew; displays rely on Android network time. Diagnostics flag > 2 min drift. |

#### 8.4.5 Schema evolution
Ops carry a schema **major** version. When a device's sync hello names a
different major, the Hub sends an `upgrade_required` error and closes the
WebSocket with close code `4426` (reason "upgrade required"); the device then
shows an "Update needed" card (§10.17) and does not reconnect by itself.
Minor versions only add nullable fields and tables, which older clients
ignore.

#### 8.4.6 Bootstrap & compaction
A new or wiped device downloads a **scoped snapshot**: every table its role
receives, as gzipped JSON read in one transaction at seq *S*, decoded off the
UI isolate. It then pulls from *S*. The Hub keeps `op_log` for 30 days (fixed,
not configurable; nightly maintenance drops older entries). A device offline
longer than that re-bootstraps automatically.

Of a row only the Hub writes (the weather report), the log keeps the newest op
that carries the whole row: writing it drops the older ones, so a device that
was away gets one report, and a backup holds one. The gaps this leaves in `seq`
mean nothing to a cursor.

A device without its snapshot takes no live op and saves no cursor: a download
that fails closes the socket, and the device reconnects with backoff and asks
again. A repair after a rejected op (§8.4.3) works the same way, and its cursor
stays at 0 until the snapshot is in, so a restart repairs too. A cursor without
the household's row counts as no cursor.

#### 8.4.7 Blobs
Rows reference blobs as `{sha256, mime, w, h, bytes}`. Devices fetch
`GET /api/blobs/{sha}?w=&h=` on demand; a read needs the
device's token (a bearer header, or `?t=` on image URLs), and variant sizes
snap up to a fixed list of edges so callers can't mint unbounded files. Uploads
(phone photo, voice recording, drawing) go to `POST /api/blobs`, then the
referencing row syncs as an op.

**Kept pictures.** A native device keeps every picture it fetches on disk, by
sha and size (a recipe site's picture by its link), and drops the longest
unused when a shelf is full (§12.1). The token is no part of the name: pairing
again fetches nothing twice, and leaving the household deletes them all. With
the Hub away, another size of the same picture stands in for one that isn't
kept. A JPEG cut short is shown but never kept. The web app leaves this to the
browser, and Solo mode to its built-in Hub, whose files are on the same disk.
The photo frame **prefetches** the photos coming up (FR-SSV-06); today's recipe
images, kid-chart photos and voice clips are *planned*.

#### 8.4.8 Verification
Property-based tests in two layers (§16.1). In `dearth_core`, random op
streams across three nodes with random delivery order, duplication and clock
skew must leave identical tables, and bulk application must equal applying
op by op. In the Hub, `sync_convergence_test.dart` runs the whole path: the
real kernel (validation, de-duplication, op log, paging, snapshots) and four
devices following the sync client (outbox, lost acks, rejections repaired by
a bootstrap, pages delivered twice or out of order, offline gaps, skewed
clocks, wipes, a kid-room scope), plus the Hub's own writes and a newer
client's unknown columns. After everyone reconnects, each device holds
exactly the Hub's rows (system columns included) for the tables its role
receives; the Hub holds what LWW over its op log gives (each field the
newest write, each `insert_only` row its first insert, every tombstone
kept); and every stamp a device makes beats every stamp it has applied.

### 8.5 Scopes (what each device receives)

| Scope | Contents | Devices receiving it |
|---|---|---|
| `household` | Calendar, meals, lists marked family, chores, photos metadata, weather, layouts | All paired devices |
| `adult` | Adult-only lists, approval queues, feelings reports, audit log, integration health | Adult-role personal devices; shared displays (content hidden until grown-up mode, §9.3) |
| `profile:<id>` | Private lists and notes of one profile | That profile's personal devices only |
| `kid_safe` | Subset for kid-room devices: kid profiles, routines, music tiles, toybox, kid-visible events | Kid-room role (never receives `adult` or other profiles' private scopes) |

v1 implements these scopes at **table granularity** (a device gets whole
tables or none); row-level rules (private lists, per-calendar visible
roles) are a known follow-up.

### 8.6 Ephemeral (non-op-log) channels
Some data streams through the WebSocket without entering `op_log`: Home
Assistant entity states, doorbell rings and their dismissal (FR-HA-03), live timer ticks (devices compute these locally
from `started_at`), device presence and performance heartbeats, remote
commands (wake, sleep, screenshot, reload, play chime), and recipe search
results. Recipe results are fetched on demand and persisted only when saved.

### 8.7 Backups & export
- Nightly Hub snapshot at 03:30 household time (`VACUUM INTO`; a `pg_dump`
  hook is *planned* with Postgres) under `/data/backups`, written under a
  temporary name and renamed when complete. It is due whenever the newest is
  older than 20 h, so a Hub that restarts more often than daily (updates)
  still makes one a night. Kept: the newest 14 (dailies), then the newest
  of each of the 8 Monday–Sunday weeks before them (weeklies are dailies
  kept longer: no extra copies). "Back up now" (admin) keeps its own newest
  10. A pre-migration snapshot is taken before every schema upgrade (the
  newest 5 kept).
- **Off-box copy** (optional, `DEARTH_BACKUP_COPY_DIR`: a mounted NAS
  folder): each nightly is copied there with the same retention, plus the
  blobs it lacks (originals only, add-only: an older backup may point at a
  blob the Hub has since collected). A folder that doesn't exist is an
  error, never created: an unmounted share must not fill the container's
  disk. The secret key never goes along (wiki → Backups).
- **Weekly test restore**: the newest nightly is copied to a temporary
  database, opened the way a restore would (migrations run), and must pass
  `PRAGMA integrity_check` and hold the household; retried nightly after
  a failure.
- Settings → Hub → Backups (admin) shows the newest good backup, how many
  are kept, the last failure, the off-box copy and the last test restore
  (`/api/admin/status` → `backups`).
- **Moving or backing up a household:** there is no admin-UI zip export or
  one-click restore button. Settings → Hub → Backups (admin) shows backup
  status and **Back up now** (a server-side snapshot); restoring a Hub backup
  is the `dearth_hub restore <backup.db>` drill (`docs/owner.md`). The admin
  API exports a JSON snapshot: `GET /api/admin/export` returns
  `{seq, schema, tables}` for every synced table, and `?blobs=1` adds
  metadata rows (`sha`, `mime`, `bytes`, `origin`) for the blobs those rows
  point at, not blob bytes or a zip. `POST /api/admin/import` accepts that
  JSON and requires every referenced blob file to already exist on the
  target.
- **Moving a household** between Hubs (Solo mode ↔ a server, §7.2) is the
  app flow in Settings → Hub & devices → Move to a Hub / Run this device on
  its own: the app reads `GET /api/admin/export?blobs=1`, copies the blobs
  the target lacks (`POST /api/admin/blobs/missing`, `PUT
  /api/admin/blobs/<sha>`, origin kept), then posts the tables to
  `POST /api/admin/import`. Imported rows are stamped with the target's
  clock, so the moving household wins where both have the same row (the
  household itself, default lists, settings): a fresh Hub's boot-time
  defaults would otherwise be newer than the family's real settings.
  Tombstones come along; `devices` rows don't (each Hub registers its own).
  Integration secrets stay behind and must be reconnected on the target Hub
  (no export includes them).
- **Solo file backup** (Solo mode only, Settings → Hub & devices): Back up
  to a file writes `dearth-solo-backup-<time>.jsonl` under a `Dearth Backups`
  folder in Downloads or the app's documents directory (the UI shows it as
  Documents/Dearth Backups): one JSON header with the exported tables, then
  one line per referenced blob in base64. The file is plaintext, omits
  grown-up PIN hashes and integration secrets. Restore from a backup
  validates it, uploads missing blobs and imports it into the Solo Hub with
  restore semantics (keeping the backup's per-field clocks and replacing
  fresh Solo seed rows); set fresh PINs after restoring.
- The backup/restore drill is covered by the Hub's tests in CI
  (`hub/dearth_hub/test/backup_test.dart`).

---

## 9. Identity, roles, security & privacy

### 9.1 Household, profiles & roles
- One household per Hub (v1).
- Profiles: `adult`, `child`, `caregiver`, `guest`, `pet`. Pets can have care
  tasks but no stars.
- Adults have a **PIN** (4–6 digits). The Hub stores a PBKDF2-HMAC-SHA256
  hash (Argon2id isn't available everywhere, e.g. the web), with parameters
  tuned so one verification takes ≤ 300 ms on T1. The hash syncs to shared
  displays so they can verify offline, with rate-limited attempts (30 s
  lockout after 5 failures).
- Kids have a **stage** (`little` 2–3, `preschool` 3–4, `prek` 4–5) that
  tunes their UI and reward mechanics (§10.7). Dearth suggests a stage
  change around birthdays.

### 9.2 Devices & pairing
- **Pairing:** the new device shows a QR code (Hub URL + one-time code) and a
  6-character code. An adult approves it in the companion or web admin,
  picking name, role, orientation and screen size. The device receives a
  revocable bearer token.
- **Roles:** `kitchen` (full experience), `kid_room`, `personal` (phone or
  desktop), or `custom`. `entry` is reserved for the planned Entry layout
  (FR-DEV-03) and is not offered in the admin role picker until that layout
  lands; an existing `entry` device keeps the standard kitchen navigation. A
  role sets navigation, home layout, scopes, screensaver defaults, schedules
  and lock defaults (§10.12).
- Tokens are stored in Android Keystore / iOS Keychain-backed storage on
  phones and tablets, and in the app-private database on web, desktop and
  kiosk Linux (no WebCrypto on LAN http; kiosks rarely run a keyring). A
  phone or tablet whose keystore refuses the token keeps it in that database
  too, so it stays paired across restarts.
  Revoking a token in the admin immediately disconnects the device.
- **The Hub's own web app pairs like any screen**: anyone on the network
  can open it, so being served by the Hub grants nothing. When the page's
  origin is the Hub being paired with, the pairing screen puts the Hub's
  admin password first ("Approve this browser"), the code and QR second.
  Approve with an empty password field asks for the password instead of
  calling the Hub.
- **A device the Hub turns away** (removed in Hub & devices, or a Hub set
  up again): the first refused call (a 401 to a request carrying its
  token) or refused sync connection takes it to one screen that says so,
  with **Pair again** (grown-up mode). That opens pairing with the Hub's
  address, the device's name and its role filled in; the local copy stays
  until the new pairing replaces it with the Hub's snapshot. Until then no
  button shows the Hub's error on its own.
- The Hub's 401s say what to do: "Pair this device with the Hub first"
  (no token), "This device isn't paired with the Hub anymore…" (a token it
  doesn't know), or, on admin routes with neither token nor password,
  "Enter the Hub's admin password, or use an admin device".
- The admin password is stored stretched (salted PBKDF2, 120,000 rounds:
  about 0.6 s of CPU). The Hub remembers the last right one in memory, as a
  hash under a key made at start, so a script or a moving household that
  sends it with every request pays once. A wrong one is always stretched,
  and a changed password ends the old one at once.

### 9.3 Grown-up mode & toddler safety
- Shared displays default to **family mode**. Adult actions (settings,
  delete, approvals, editing other people's items, private or adult content,
  integrations) require **grown-up mode**: PIN entry, auto-relock after
  2 minutes idle, and a visible lock indicator.
- On a paired Hub, unlocking mints a Hub-signed proof bound to the display and
  adult. The proof is valid for creating adult ops for 2 minutes (the local
  unlock window); the Hub keeps accepting a queued op carrying it for up to
  60 minutes after minting, so an approval made just before an offline gap
  still applies when the display reconnects. An older Hub without the unlock
  endpoint falls back to local PIN verification for non-kid displays (kid-room
  and custom displays stay closed).
- **Kid surfaces** (Toybox, Music, routines, kid chart, kid-room role)
  contain no destructive actions at all. Their settings live behind a
  "grown-up corner": a 3-second hold on a small corner glyph, then PIN.
- **Toddler lock** pins the display to one kid surface (Toybox, Music, a
  routine). It suppresses navigation, edge swipes and notifications, and
  exits only via the grown-up corner.
- **No open web from kid areas.** The YouTube player is curated-IDs only,
  with related-video navigation blocked and logo/title links covered by a
  touch-absorbing layer (§13.7).
- FreeKiosk's way out (a magic corner tapped 5 times, then a PIN) can't be
  passed by toddler taps, so they can't escape the app (§15.1). Dearth's
  own: hold Home's big clock for 3 s, then the grown-up PIN, for the kiosk
  menu.

### 9.4 Remote access & web security
- The Hub serves LAN clients and, through the owner's HTTPS domain, remote
  phones. Every API call needs a device token or the admin password (admin
  routes also accept a paired admin device's token).
- Admin web login is password-only: the `x-dearth-admin` header or a paired
  admin device token. There is no built-in TOTP/2FA or reverse-proxy SSO
  header handling; passkeys are planned for `[M5]`. `DEARTH_TRUSTED_PROXIES`
  only makes rate limiting and logs trust the client address from
  `X-Forwarded-For`/`Forwarded`; it does not authenticate requests. Never
  expose the Hub directly to the internet: put an authenticating reverse
  proxy or portal (for example Authelia or Authentik) in front of it.
- Rate limiting on auth, pairing and PIN endpoints. No cookie sessions
  (admin requests carry the password header or a bearer token). Same-origin
  CORS. Strict CSP on the web app. Security headers.
- LAN devices may use the HTTPS domain via split-horizon DNS (recommended)
  or `http://<lan-ip>`. Android's network security config permits cleartext,
  because the Hub's LAN address is chosen at pairing time (and FreeKiosk's
  bridge is on `127.0.0.1`); remote access uses the HTTPS domain.

### 9.5 Secrets
Integration credentials (Google refresh tokens, WU key, Spotify tokens,
Immich key, HA token, Spoonacular key) live **only on the Hub**. They are
encrypted at rest with AES-256-GCM under a master key from `DEARTH_SECRET_KEY`
or a secret file, are never synced to devices, and are redacted from logs.
Exports and the Solo backup never include them (there is no encrypted
credential export option): after moving a household or restoring on another
Hub, reconnect integrations and re-enter their keys or sign-ins there.

### 9.6 Privacy posture
- No telemetry, analytics or third-party crash reporting. Crash and
  performance reports go to the family's own Hub only.
- Outbound network calls go to providers the family configured or opened
  (weather, Google/Spotify/Immich/Home Assistant, ICS feeds, recipe search
  sources — TheMealDB, Wikibooks and Racion are on by default and can be
  switched off in Settings → Recipes — and imported links), plus these
  built-in calls:
  - **GitHub releases:** the Hub's `HubUpdateJob` asks
    `api.github.com/repos/robertzas/dearth/releases/latest` hourly
    (`DEARTH_DISABLE_JOBS=1` stops the scheduler, but Settings → Updates →
    Check now still asks GitHub); the Android app asks the releases list two
    minutes after start, every four hours and when Settings → Updates opens.
    The install policy only controls installation, not the checks; no user
    setting disables the Android checks or the Hub's manual Check now.
    Installing an update downloads the APK or Hub image from GitHub/`ghcr.io`.
    `DEARTH_FAKE_PROVIDERS=1` (dev/E2E only) skips real provider calls and
    Hub update checks.
  - **Google Fonts fallback:** the Hub-served web app bundles its app, engine
    and pinned fallback fonts, but glyphs in scripts those fonts lack (for
    example Hebrew and some Chinese ranges) are redirected by the Hub to
    `fonts.gstatic.com` and fetched by the browser when online; offline they
    show as boxes. There is no setting to disable this redirect.
  - **TheMealDB catalog photos:** the bundled recipe catalog points its photos
    at `www.themealdb.com/images/media/meals/...`; the Hub proxies them
    through `/api/img` and displays load them when online, falling back to
    their emoji tile offline or on error. There is no separate switch for
    catalog photos.
- **Amazon shared-album links are unlisted but public:** anyone with the URL
  can view that album. The setup flow says so plainly and recommends a
  dedicated "Dearth Frame" album (§13.5.1).
- Kids' data (feelings, game progress, artwork) never leaves the Hub unless
  an adult explicitly shares or exports it.

---

## 10. Feature specifications

### 10.1 Home & dashboard (`FR-HOME`)

**Purpose.** The first screen every display shows: today at a glance,
tailored to the device's role and orientation.

- **FR-HOME-01 [M1]** Home is a **widget grid** defined per device role and
  orientation (`home_layout`). Shipped templates: Kitchen-L, Kitchen-P,
  Kid-room, Phone; Entry is planned with FR-DEV-03.
- **FR-HOME-02 [M1]** Widget catalog (v1): Clock & date · Weather (compact
  and expanded) · Today agenda · Up next (with countdown) · Week strip ·
  Tonight's dinner / today's meals · Chores progress (avatar rings) · Kid
  chart (stage-aware) · Shopping list preview · Notes & announcements ·
  Countdowns · Photo tile · Timers. Later: HA tiles **[M4]**, Who's home
  **[M4]**, Birthdays **[M2]**, Bin day **[M2]**, Air quality **[M4]**,
  Wi-Fi QR ★ **[M2]**.
- **FR-HOME-03 [M2]** **Edit Home** (grown-up mode): drag, resize on grid
  snap, add and remove widgets, per orientation. Saved layouts sync to
  every device with that role.
- **FR-HOME-04 [M1]** Header bar: date, time, current weather and alert
  badge, sync/offline indicator (subtle; only shown when degraded), grown-up
  lock state.
- **FR-HOME-05 [M1]** Every widget opens its full screen in one tap and has
  a designed empty state that invites setup ("Connect a calendar").
- **FR-HOME-06 [M2]** ★ **Morning briefing:** during a configurable morning
  window, the first wake shows a full-screen card: greeting, weather +
  "what to wear", today's events, dinner, kid's first routine. Dismiss with
  a tap.
- **FR-HOME-07 [M1]** Rendering: widgets are independent repaint
  boundaries. The clock ticks on minute boundaries, or seconds only when the
  seconds style is enabled. Nothing else repaints when idle (§12).

### 10.2 Calendar (`FR-CAL`)

**Purpose.** Everyone's schedule in one color-coded place. Editable from the
wall, synced two-way with Google, and legible for a pre-reader.

**Sources & sync**
- **FR-CAL-01 [M1]** Sources: **Google** (two-way; multiple accounts, e.g.
  both parents), **ICS URL** (read-only: school, daycare, sports, holidays),
  **Local** (Dearth-only). **[M5]** CalDAV (iCloud, Fastmail, Nextcloud) and
  Microsoft 365.
- **FR-CAL-02 [M1]** Per calendar: on/off, color, default profile(s), which
  device roles show it (e.g. kid room shows only the family and Ava
  calendars), and whether it is the default target for new events.
- **FR-CAL-03 [M1]** Google changes appear within 15 s via push channels,
  with polling as a fallback. Edits from Dearth reach Google within 5 s when
  online and are queued otherwise (§13.2).
- **FR-CAL-04 [M2]** ★ Offer to create a shared **"Family" Google calendar**
  during setup so events created on the wall land somewhere both parents
  see them. Once a Google account is connected, Settings → Calendars shows
  the offer: pick the account it lives in and who to share it with (the
  other connected accounts are preselected; any Google email can be
  added, and Google emails them a link). The Hub makes it, shares it as
  writer, makes it the default for new events and, unless unticked, moves
  the Hub's own Family calendar's events into it (that calendar then turns
  off). A writable Google calendar already named "Family" is offered as is
  instead. "Not now" tucks the offer under *Add calendars*. State lives in
  the `calendar.google_family` setting.

**Views** (all available in both orientations; landscape defaults to Week,
portrait to Agenda)
- **FR-CAL-05 [M1]** **Day:** hour grid with an all-day lane and a now-line.
  Overlapping events are laid out side by side.
- **FR-CAL-06 [M1]** **3-day** and **Week:** time grid with weather on each
  day header (icon, high/low) and swipe paging. The days on screen stay
  until the next ones are ready, so paging never shows an empty grid.
- **FR-CAL-07 [M1]** **Month:** event chips per day ("+3" overflow); tap a
  day to open a day sheet.
- **FR-CAL-08 [M1]** **Agenda:** continuous list grouped by day, sticky day
  headers, infinite scroll in both directions.
- **FR-CAL-09 [M2]** **People:** one column per profile for the selected day
  or 3 days. This is the family "who's where" view.
- **FR-CAL-10 [M3]** **Kid timeline:** a picture timeline for pre-readers.
  Big icons in time-of-day bands (morning, afternoon, evening), a moving
  "now" marker, and a sun or moon cue.
- **FR-CAL-11 [M1]** Profile filter chips (multi-select) persist per device.
  Multi-person events show stacked avatars and a striped color edge.

**Create & edit**
- **FR-CAL-12 [M1]** **Quick add** in natural language ("Swim Saturday 9am
  Ava", "Dentist tue 3:30 mom 1h"), parsed deterministically with a live
  preview chip before saving.
- **FR-CAL-13 [M1]** Full editor: title, icon or emoji (auto-suggested),
  date and time or all-day, duration, recurrence (presets + custom RRULE
  builder), people, calendar, location, notes, reminders, countdown toggle.
  Recurring edits offer *this event / this and following / all events*.
  Days deleted from a series stay deleted when the rest of it changes, and
  changed days stay changed: each moves with the series and takes its new
  details, but keeps the name, date, time, place and notes that were its own. Only
  a day the series no longer has goes with it.
  Moving a series' day moves its rule: "every Monday" becomes "every Tuesday".
  A rule with several days keeps its others where they are, every two weeks too:
  a Friday moved to the Monday after it leaves the Tuesdays in their weeks (the
  rule's week then starts on another day, `WKST`). A series' end date
  stays, unless its last day now comes after it: then it ends on that day.
  A series made in another time zone (Tuesday 8:00 in Tokyo, a Monday evening in
  Denver) keeps that zone while only its details change. With a new day, time or
  rule it becomes one of the household's, on the days the family sees it, and
  ends on the same last day. Its rule is always shown in the household's days.
  Changing the series from a day that was changed before gives it only the new
  change: that day keeps its own name, time and place. A new day or time moves the
  series to where that day was put.
  Every change and delete offers Undo, also for this and following and all events: it
  puts the series and its changed and deleted days back as they were. Only the
  fields the change wrote go back.
- **FR-CAL-14 [M2]** Long-press and drag to move an event, drag the bottom
  edge to resize (grown-up mode), with 15-minute snapping and haptic and
  visual feedback.
- **FR-CAL-15 [M1]** **Auto-icons:** a bundled keyword map (~300 English
  words: "swim" → 🏊, "dentist" → 🦷, "birthday" → 🎂) gives events an
  emoji or icon. Users can
  override per event, and a learned override applies to future events with
  the same title.

**Smart extras**
- **FR-CAL-16 [M1]** **Up next** card with a live countdown ("Swim in
  45 min") and conflict warnings (the same person double-booked).
- **FR-CAL-17 [M1]** **Countdowns:** any event can be flagged. The
  kid-friendly form counts sleeps ("3 sleeps until Grandma!") with moon
  icons.
- **FR-CAL-18 [M2]** **Birthdays & holidays:** profile birthdays, Google
  birthday events, and a bundled public-holiday calendar (US, CA, GB).
  Other countries subscribe to an ICS holiday calendar.
- **FR-CAL-19 [M2]** **Weather on events:** events within 7 days that have a
  location or outdoor keyword show forecast icon and temperature for their
  time and place (Skylight parity).
- **FR-CAL-20 [M2]** **On-display reminders:** chime + banner N minutes
  before (per event or per calendar). Kid-addressed reminders use the
  child's name and icon ("Ava, time for shoes, swim soon!"), voiced when a
  clip or TTS is available (§13.8).
- **FR-CAL-21 [M4]** ★ **Leave-by:** for events with an address, compute
  travel time (HA Waze integration or OpenRouteService) and show "Leave by
  5:05".
- **FR-CAL-22 [M5]** ★ Read-only **share link** for grandparents or a
  babysitter: a scoped week view served by the Hub, revocable.
- **FR-CAL-23 [M1]** Performance: recurrences are expanded into a local
  instance cache (window −60 d … +400 d) on the database isolate. Week and
  day layouts are precomputed per visible range. Scrolling only translates
  cached layers (§12.3).

### 10.3 Weather (`FR-WX`)

**Purpose.** "What's it like outside, and what do I need?" Hyperlocal from
the family's own station when available; complete without a key.

**Data sources & merging** (details in §13.4)
- **FR-WX-01 [M1]** **Station mode (WU key + station ID):** current
  conditions from the family's PWS (temperature, feels-like, wind and gust,
  humidity, pressure, rain rate, **rain so far today**, UV, solar
  radiation). Optionally the WU 5-day forecast for days 1–5.
- **FR-WX-02 [M1]** **Keyless mode (default fallback):** Open-Meteo for
  current, **hourly (48 h)** and **daily (10 days)**; NWS for US alerts and
  nearest official observations. Location by ZIP/postcode, city, or map pin.
- **FR-WX-03 [M1]** Merge policy:
  - Current = PWS if fresh (≤ 15 min), else NWS observation, else Open-Meteo.
  - Days 1–5 = WU when "Use WU forecast" is on, else Open-Meteo.
  - Days 6–10 and all hourly data = Open-Meteo.
  - Alerts = NWS (US).
  - Each tile shows its data age; the detail view names its source.
- **FR-WX-04 [M1]** Station selection: by **station ID**, or **pick from a
  map or list of nearby stations** (WU location API, requires key). A ZIP
  sets the forecast location even when a station is used for current
  conditions.

**Presentation**
- **FR-WX-05 [M1]** Home widget: big current temperature, condition icon,
  feels-like, high/low, today's rain chance, a 12-hour strip, and an alert
  badge.
- **FR-WX-06 [M1]** **Weather screen:**
  - **Now:** "In our backyard" card from the PWS, with rain today and wind
    gusts.
  - **Next 24–48 h:** a combined chart with a temperature line and icons,
    rain-probability bars labelled with amounts, a **sunshine band** (minutes
    of sun per hour), a UV band and wind arrows.
  - **Rain summary** sentence ("Rain likely 3–7 PM, about 0.3 in").
  - **10 days:** high/low range bars, icon, rain % and amount, **sunshine
    hours**, max UV and wind. Tap a day for its hours plus the WU narrative.
  - **Sun & moon:** sunrise/sunset arc, daylight length, moon phase.
  - **Alerts:** severity-colored banner with full text.
- **FR-WX-07 [M3]** ★ **What to wear:** a dress-up character (the child's
  buddy) wears today's outfit, chosen by rules over feels-like temperature,
  rain, wind and UV: coat, hat, mittens, raincoat and boots, sunglasses, sun
  hat, sunscreen reminder. It appears on the morning briefing, the kid room
  and (once the Entry layout lands) the Entry role.
- **FR-WX-08 [M1]** Units (°F/°C, in/mm, mph/km/h), 12/24 h, and an icon set
  that works for kids and adults (one family of icons, day and night
  variants).
- **FR-WX-09 [M1]** Resilience: the Hub caches the last good data per
  source. Devices show stale data with "as of 7:42" rather than empty
  states, and severe alerts stay visible until they expire.
- **FR-WX-10 [M4]** Air quality (US AQI) and pollen where available.

### 10.4 Photos & screensaver (`FR-PHO`, `FR-SSV`)

**Purpose.** Turn idle time into a family photo frame using photos from
wherever they already live, with curation that's easy from a phone or the
wall.

**Sources** (details in §13.5)
- **FR-PHO-01 [M1]** **Amazon Photos shared album:** paste a share link. No
  Amazon credentials are ever requested. Every photo in it arrives (in
  batches, minutes apart, for a big album); new photos added to the album
  appear within an hour. A source can be removed; the same album can't be
  added twice, and a photo in two sources shows once (§13.5.1).
- **FR-PHO-02 [M1]** **Folder / NAS:** one or more paths mounted into the
  Hub container (SMB/NFS mounts are handled by the host), rescanned
  periodically.
- **FR-PHO-03 [M3]** **Immich:** server URL + API key. Supports albums,
  favorites, people and **memories** (on this day), and random sampling
  without enumerating the library.
- **FR-PHO-04 [M3]** **Google Photos (Picker):** "Pick photos" creates a
  picker session. The display shows a QR code; an adult picks up to 2,000
  photos on a phone; the Hub imports them. Google no longer allows
  auto-updating albums for third-party apps (§13.5.2).
- **FR-PHO-05 [M2]** **From phones** ★: the companion's share target ("Send
  to Dearth") uploads photos straight into a "From phones" collection.
- **FR-PHO-06 [M3]** **Kid art:** saved Toybox paintings form an "Ava's art"
  collection that can join the screensaver ★.

**Curation**
- **FR-PHO-07 [M1]** Photos screen: a browsable grid per source (albums,
  people, folders), multi-select, and include/exclude toggles. **Hidden**
  and **favorite** marks sync across devices, and a photo that leaves its
  source and comes back still has them.
- **FR-PHO-08 [M2]** **Collections:** named sets built from manual picks
  plus rules (source/album, date range, favorites, people, orientation, "on
  this day"). Collections can be scheduled ("Halloween" in October; "Family
  favorites" by default) and assigned per device role.
- **FR-PHO-09 [M1]** Long-press a photo on the screensaver (grown-up mode) to
  hide it everywhere, favorite it, or show its source and date.

**Screensaver**
- **FR-SSV-01 [M1]** Starts after a **configurable idle timeout** (per
  device; default 5 min; separate night value), or manually from the nav
  rail. Any touch wakes to the previous screen. A first touch never
  triggers the control underneath it.
- **FR-SSV-02 [M1]** Shows each photo for a configurable time (10–120 s,
  default 30 s). Shuffle without repeats until the pool is exhausted, with
  recent-history suppression.
- **FR-SSV-03 [M1]** Transitions: **crossfade** (default on every tier),
  plus **slow Ken Burns** pan/zoom on T2+, or on T1 only if the M0 benchmark
  passes.
- **FR-SSV-04 [M1]** **Orientation-aware layout:** in landscape, two
  portrait photos taken near each other are **paired** side by side. Single
  mismatched photos get a **pre-blurred background** generated by the Hub,
  so no runtime blur is needed. Photos are never stretched or awkwardly
  cropped (focus point from EXIF or face data where available).
- **FR-SSV-05 [M1]** Overlays (each toggleable): clock and date, current
  weather, next event, and a photo caption ("July 2024 · Lake Dillon" /
  "3 years ago today"). Overlays sit on a gradient scrim and slowly drift a
  few pixels to avoid uneven panel aging.
- **FR-SSV-06 [M1]** Offline guarantee: each display keeps at least the next
  200 photos (a setting for the number is *planned*) cached as display-sized
  derivatives, fetched one at a time while the frame shows. The shuffle goes on
  where it stopped each time the frame starts, so those 200 stay the next ones.
  A slide changes once its photos are on the disk; with the Hub away the frame
  shuffles the photos it has, and takes up the rest when the Hub is back. The
  screensaver never shows a blank screen. Fallback order: cached pool →
  bundled art pack → clock face.
- **FR-SSV-07 [M2]** Ambient alternatives: **clock face** styles (big
  digital, analog for learning time, word clock), "calendar glance"
  (photo + agenda strip), and **night clock** (dim, warm).

### 10.5 Meals, recipes & shopping (`FR-RCP`, `FR-MEAL`, `FR-SHOP`)

**Purpose.** Answer "what's for dinner?" from discovery through plan,
shopping and cooking, and make each next choice easier by reusing what's
already on the list.

**Recipe sources** (details in §13.6)
- **FR-RCP-01 [M2]** Providers behind one `RecipeProvider` interface:
  - **TheMealDB** (free baseline; optional supporter key for V2
    multi-ingredient filters and random sets).
  - **Spoonacular** (optional key; popularity sort, by-ingredients, similar
    recipes, diets; the free tier is ~50 points/day, so cache aggressively).
  - **Wikibooks Cookbook** (no key): about 3,800 community recipes, read
    through the MediaWiki API; CC BY-SA, so every card links its page.
  - **RecipeAPI.io** (optional free key): about 50,000 recipes with
    structured ingredients, steps, cuisine, meal type and diet tags, but no
    photos. The free plan is 500 requests a month, for personal
    non-commercial use.
  - **Tasty** (optional free RapidAPI key, BASIC plan, 500 requests a
    month): photo-led recipes with ratings and tags. An unofficial API run
    by a third party (API Dojo), so it may change or disappear.
  - **Racion** (no key): English recipes with per-serving amounts, times,
    calories and a kid-friendly flag, mostly Eastern European home cooking;
    50 requests an hour and 300 a day per address.
  - **Import from any URL** (schema.org `Recipe` JSON-LD or microdata,
    parsed on the Hub; works with most major recipe sites; also the
    companion's "Share to Dearth").
  - **Family recipe box** (hand-entered or edited; owner request
    2026-10-07: "with all of the features of a discovered recipe").
    "New recipe" in the box, and Edit on any recipe, open one editor:
    title, where it's from (their own recipes; a source's keeps its
    credit), a photo from the family library or a link, or an emoji
    picture, servings, prep and cook minutes, course, cuisine, diets and
    kid-friendly, ingredients one a line ("For the glaze:" starts a group)
    read by the FR-RCP-12 parser with a live "what Dearth understood"
    preview, steps one a line (typed numbers dropped; cook-mode timers
    counted), tags and notes. A saved recipe is a recipe like any other:
    it scales, converts, plans, shops, cooks, takes ratings, is found by
    search (title, cuisine, course, tags, diets, ingredients) and pairs
    with the plan (FR-RCP-11). Editing a source's recipe makes the
    family's version: their copy wins wherever the recipe opens, and an
    unchanged ingredient line keeps the structure its source gave.
  - **[M5]** Mealie/Tandoor connectors and AI suggestions.

  Only free sources (owner, 2026-10-05). A source that needs a key starts
  working once a grown-up adds the key in Settings → Recipes, where any
  source can also be switched off; keys stay on the Hub.
- **FR-RCP-02 [M2]** Every result is normalized into one recipe model:
  structured ingredients (quantity, unit, normalized name, preparation,
  confidence), steps, times, servings, image, tags, diets and source
  attribution (§13.6). A recipe is copied into the family box when saved or
  planned, so the plan never breaks if a provider disappears.

- **FR-RCP-13 [M2]** **Aggregated search** (owner request, 2026-10-05):
  every search asks every enabled source at once and answers with one
  list.
  - **Fan-out:** all sources in parallel with a 6-second budget each; a
    slow or failing source is left out of that search, never blocking the
    rest, and the answer says which sources took part.
  - **One shape:** titles tidied (ALL CAPS, emoji, a trailing "Recipe"),
    total time filled from prep + cook, servings defaulted, ingredients
    through one parser and the knowledge base (FR-RCP-12), cuisines,
    courses and diets in one vocabulary, and every card crediting its
    source (and the others that have the same dish).
  - **Merged:** the same dish from two sources (titles that reduce to the
    same words, or nearly the same words with most ingredients in common)
    becomes one card with the richest fields and an "also on" list. A
    source's own recipes are never merged with each other.
  - **Ranked:** the searched words in the title count most, then in the
    ingredients, tags, cuisine and course; wanted ingredients; completeness
    (photo, steps, time); several sources agreeing; a little popularity.
    Then interleaved: never the same source twice running while another
    source's recipe is nearly as good.
  - **Budgets:** quotas are counted on the Hub and survive restarts; a
    monthly quota is spread over the month (by the end of day *d* at most
    *d* / days-in-month of it may be spent, so quiet days save up), a
    source's own rate-limit headers correct the count, identical searches
    come from a 12-hour cache, and a source that's out of budget is skipped
    until it refills. "Pairs with your plan" (FR-RCP-09) uses only the
    unmetered sources.

**Discovery**
- **FR-RCP-03 [M2]** **Search:** text with typo tolerance; filters for
  cuisine, meal type, diet, **allergens (hard exclusions)**, max total
  time, equipment (air fryer, slow cooker, Instant Pot), and include/exclude
  ingredients.
- **FR-RCP-04 [M2]** **Discover feeds:**

  | Feed | Source |
  |---|---|
  | **Popular this week** | Spoonacular popularity; TheMealDB latest |
  | **Surprise me** | Random, with a playful card-shuffle reveal |
  | **Quick weeknights** (≤ 30 min) | Provider filters |
  | **Toddler-approved** | Family ratings + kid-friendly tags and heuristics |
  | **In season now** | Bundled produce calendar for the household's region |
  | **Cuisine passport** ★ | Pick a country on a map |
  | **Family favorites** | Most cooked, highest rated |
  | **Haven't had in a while** | Plan history |
  | **Use it up** | Choose ingredients you have |
  | **Pairs with your plan** | Ingredient overlap (FR-RCP-09) |

  A feed on screen is fetched again every 6 hours, and one that went stale
  behind another screen when it next shows. If that fails, the recipes stay
  and it tries again every 5 minutes.

- **FR-RCP-05 [M2]** **Recipe card:** image, title, total time, servings,
  diet icons, family rating, and **plan badges** ("uses 4 of your
  ingredients · +3 new").
- **FR-RCP-06 [M2]** **Recipe detail:**
  - **Servings stepper** rescales every ingredient live, with friendly
    fractions (⅓, ¾), smart rounding (1.33 cups → 1⅓ cups; eggs round up
    with a note) and US/metric toggle.
  - Actions: *Add to plan* (date, slot, servings), *Add ingredients to
    list* (without planning), *Save*, *Rate* (each family member gives an
    emoji 😋🙂😐🙅, kids included), and notes ("used less salt").
- **FR-RCP-07 [M2]** **Cook mode:** large type, step by step, screen kept
  awake, and **timers auto-detected** from step text ("bake 25 minutes" →
  tap-to-start chip). Ingredients needed for the current step are
  highlighted, and the screensaver is suppressed.

**Planning**
- **FR-MEAL-01 [M2]** Planner grid: days × slots (breakfast, lunch, dinner,
  snack; configurable). Drag recipes from search, the recipe box or
  favorites into slots. Entries can also be free text ("Eat out",
  "Leftovers").
- **FR-MEAL-02 [M2]** **Planning period:** any date range (e.g. "next 5
  dinners" or Sun–Sat), shown as a summary bar: recipes, new ingredients,
  overlap score.
- **FR-MEAL-03 [M2]** Per-entry servings (default household size, with
  optional per-member opt-outs) and **leftovers** ★ ("cook once, eat twice"
  marks a later slot as leftovers of an entry; leftovers add no shopping
  items).
- **FR-MEAL-04 [M2]** Copy last week, save and apply **templates** ("school
  week"), and repeat favorite entries.
- **FR-MEAL-05 [M2]** Home shows tonight's dinner (photo), with tomorrow's
  dinner peeking.

**Shopping list**
- **FR-SHOP-01 [M2]** **Consolidated list** generated for the planning
  period. Ingredients merge only when normalized names match with high
  confidence **and** units are convertible within one dimension (volume,
  weight, count). Totals display in the friendliest unit.
- **FR-SHOP-02 [M2]** Each item shows its **sources** ("for Tacos (Tue),
  Chili (Thu)"). Excluding a recipe from the period removes its
  contribution.
- **FR-SHOP-03 [M2]** **Pantry staples** (salt, oil, flour…) are excluded or
  shown as "check you have". A one-tap "Have it" hides an item for this
  period.
- **FR-SHOP-04 [M2]** Manual items, quantities and notes. Items are grouped
  by **aisle category** in a customizable store order. Checked state
  survives regeneration when the quantity didn't change.
- **FR-SHOP-05 [M2]** Phone UI for in-store use: offline-safe, big
  checkboxes, a sort-by-aisle toggle, and checks syncing live to the wall.
- **FR-SHOP-06 [M4]** Optional mirror to a **Home Assistant to-do list**
  (so "add milk" through HA Assist works) and Google Tasks.

**Plan-aware recommendations** ("find recipes with similar ingredients")
- **FR-RCP-09 [M2]** Once at least one recipe is planned, Discover shows a
  **"Pairs with your plan"** row and a "Complete my plan" action. Candidates
  are scored locally (algorithm ported from `../dearth_webapp/MEALS.md` §13–§15):
  - `+` **overlap with perishable ingredients** already being bought (weighted
    by perishability and leftover package fraction, e.g. "uses the other
    half bunch of cilantro").
  - `+` overlap with pantry-type ingredients (low weight).
  - `−` **penalty per new ingredient**.
  - `+` family preference (ratings, cuisines liked).
  - variety constraints (protein and cuisine diversity across the period).
  - hard filters: allergens and diets.
- **FR-RCP-10 [M2]** Every recommendation explains itself in one line ("Uses
  your cilantro, limes and black beans · adds 2 items"). Tapping the
  explanation highlights those ingredients.
- **FR-RCP-11 [M2]** The candidate pool combines every remembered recipe (§13.6), the family
  box (on a Hub too, where the family's version of a recipe replaces the
  source's), and provider by-ingredient queries for the plan's top 3 perishables
  (budgeted per day for Spoonacular).

**Ingredient knowledge base**
- **FR-RCP-12 [M2]** A bundled, versioned dataset (~1,500 ingredients):
  canonical names, synonyms and plurals, aisle category, perishability
  (days), typical package sizes, and densities for common volume↔weight
  conversions. The parser handles "2 ½ cups all-purpose flour, sifted",
  ranges ("2–3 cloves"), and "to taste". Unparsed lines are kept verbatim
  and never merged.

### 10.6 Lists, notes & household helpers (`FR-LIST`, `FR-NOTE`, `FR-HH`)

- **FR-LIST-01 [M1]** Lists of kind shopping, to-do, packing and custom.
  Checklist and **board** views (columns per assignee or category).
  Drag to reorder. Assign items to a profile. Lists can be family, adult or
  private (§8.5).
- **FR-LIST-02 [M2]** **Templates** ★: daycare bag, swim bag, beach day,
  vacation packing. Instantiate as a fresh checklist.
- **FR-LIST-03 [M2]** **Google Tasks sync** (owner's choice; Google Keep has
  no API for personal accounts): any list mirrors the Google task list of
  the same name, two ways, through the Hub. Additions, ticks, edits and
  deletions travel both ways; per item the side that changed last wins,
  and on the first sync items with the same words are linked, not
  doubled. Tasks has no push, so the Hub polls every 3 minutes; an edit on
  a display syncs at once.
- **FR-NOTE-01 [M1]** **Sticky notes & announcements:** color, optional
  target profiles or devices, start and expiry. Announcements appear as a
  Home banner and can chime once.
- **FR-NOTE-02 [M2]** ★ **Doodle notes:** draw a quick note on the wall
  ("Love you! ❤"). Strokes are stored as vectors, rendered once to a blob,
  and pinned to the board.
- **FR-NOTE-03 [M3]** ★ **Voice notes:** record on a phone, play on the wall
  ("Message from Daddy" with avatar).
- **FR-HH-01 [M2]** ★ **Bin day & recurring reminders:** icon reminders
  ("🗑️ Trash out tonight") on Home the evening before, dismissible by
  anyone.
- **FR-HH-02 [M4]** ★ **Pet care log:** one-tap logging ("Fed Biscuit 7:32
  AM · Dad") with the last-done time shown prominently, preventing
  double-feeding. Includes medication schedules.
- **FR-HH-03 [M4]** ★ **Guest & babysitter mode:** a curated screen with
  emergency contacts, allergies and medical notes per child, bedtime
  routine steps, house Wi-Fi QR code, "where things are" notes, and parents'
  ETA. Private data is hidden while it's on. Turned on from the companion
  or in grown-up mode.

### 10.7 Chores, routines & rewards (`FR-KID`)

**Purpose.** A chore chart that a 2.5-year-old can run, that grows into a
real responsibility and reward system by age 5, and that also handles the
adults' household chores.

#### 10.7.1 Kid stages

| Stage | Ages | Chart UI | Reward mechanics | Text vs. voice |
|---|---|---|---|---|
| **Little** | 2–3 | 3–4 huge photo cards, one tap "I did it!", celebration every time | Stickers (pick and place), reward jar; no numbers | Voice and picture only |
| **Preschool** | 3–4 | Up to 6 cards, visual routines she runs herself, timers | Stickers + jar + first stars; surprise rewards | Voice first, single words |
| **Pre-K** | 4–5 | Full chart, routines, simple streaks (with grace days) | Star economy with a **pinned goal** and reward store | Words + voice |

Adults and older kids use the standard chore list: points optional, rotation
fairness, reminders.

#### 10.7.2 Chores
- **FR-KID-01 [M3]** Chore: title, **photo or illustration**, **parent-recorded
  voice prompt** (or TTS, §13.8), schedule (RRULE: daily, weekdays, specific
  days, every N days), time window (morning or evening), assignees or
  **Anyone pool**, reward spec (stars, sticker, jar token), approval
  required (yes/no), stage visibility.
- **FR-KID-02 [M3]** Materialization: chore instances for today + 6 days.
  IDs are deterministic, so any device can materialize them offline and
  still converge (§8.3).
- **FR-KID-03 [M3]** Completion: a big "I did it!" tap triggers a
  **celebration** (buddy dance, sound, sticker or star flying to the
  jar/bank). Undo is available for 30 s. If approval is required, the card
  shows "Waiting for grown-up 👀" and approval happens in grown-up mode on
  any device, or by actionable phone notification (§10.14). A grown-up can
  instead send it back ("Not yet"): the chore returns to "I did it!", nothing
  is granted, and the kid can finish it and ask again later.
- **FR-KID-04 [M3]** Ships with an age-sorted **chore library** (Appendix C):
  "Put toys in the bin", "Shoes in the basket", "Feed Biscuit (with
  grown-up)", "Wipe the table", "Water the plants"… Each comes with a
  bundled illustration and a suggested voice line.
- **FR-KID-05 [M3]** Adult household chores: rotation (round-robin or
  least-recently-done), "Anyone" with claim, due reminders, a weekly
  fairness view.

#### 10.7.3 Visual routines
- **FR-KID-06 [M3]** Routines (morning, bedtime, clean-up, daycare
  departure) are ordered picture steps with an optional **visual timer**
  (red-disc countdown, Time-Timer style) and an optional **song** per step.
- **FR-KID-07 [M3]** Run mode: full screen, the current step large and
  centered with its voice prompt, and a **progress path** (the buddy hops
  along stepping stones toward the bed or sun). Completing a step gives a
  small celebration; the whole routine gives a big one. Stray taps can't
  break state.
- **FR-KID-08 [M3]** ★ **Clean-up song challenge:** the tidy step plays a
  song; "Can you finish before the song ends?"
- **FR-KID-09 [M3]** ★ **First–Then board:** two big cards ("First: brush
  teeth → Then: story"), one tap to switch, used ad hoc by parents. A
  classic early-childhood tool. Two taps on pictures make one, from a "First,
  then" tile beside the kid's routines (no PIN: a board only ever replaces
  the board before it), and it opens full screen. The voice reads it out;
  "then" waits until "first" is tapped, a second tap on a done card takes it
  back, and both done is celebrated. A board earns nothing: "then" is the
  reward.
- **FR-KID-10 [M3]** ★ **Choice boards:** parents offer 2–3 picture choices
  ("Which pajamas?", "Which book?"). Building autonomy defuses toddler
  power struggles. The bundled questions, their pictures and the things to do
  are spoken; words a parent types are shown, not said (§13.8). Her pick
  stays on her page, and she may change her mind.
  *Both boards:* a kid has one at a time, for the day it was made. It is a
  `routines` row that never comes due (`active` false, `kind` `first_then` or
  `choice`, a stable id per kid) and her taps are its `routine_runs` row, so
  a kid's-room display shows the board and takes her taps, but can't make
  one or put it away (§8.5).
- **FR-KID-11 [M3]** Templates: morning, bedtime, potty, daycare
  drop-off, bath, tidy-up, with bundled art.

#### 10.7.4 Rewards that work for toddlers
- **FR-KID-12 [M3]** **Sticker book:** each completion earns a sticker she
  **chooses** and **places** anywhere on a themed scene (farm, ocean,
  space, dinosaurs). This combines choice, fine-motor practice and a
  visible collection. Finished pages are kept in a book she can flip
  through.
- **FR-KID-13 [M3]** **Reward jar:** pom-poms or marbles fill a jar. A full
  jar triggers a **surprise reveal** (a gift box opens) showing one reward
  from a parent-curated list (park trip, pancake breakfast, new book).
- **FR-KID-14 [M3]** **Star economy** (pre-K): append-only ledger, reward
  store with costs, **pinned goal** with a progress ring around her avatar,
  and redemption requests approved by an adult with a full-screen
  celebration.
- **FR-KID-15 [M3]** ★ **Family team goal:** every family member's
  completions fill a shared jar toward a family reward (zoo trip). This is
  cooperative rather than competitive, and works well when siblings arrive.
- **FR-KID-16 [M3]** ★ **Kindness hearts:** adults award hearts for kind
  acts (sharing, helping), not just chores. They show as a separate,
  celebrated counter.
- **FR-KID-17 [M3]** ★ **Growing garden:** each completion waters a plant
  that grows through the week and blooms on the weekend. This gives
  long-horizon progress without numbers.
- **FR-KID-18 [M3]** **Potty chart template** (likely relevant at 2.5):
  one-tap sticker + extra-big fanfare, with optional parent approval.
- **FR-KID-19 [M3]** ★ **Proud wall:** a gallery of her artwork, sticker
  pages and parent photos of finished tasks (taken on the phone). It can
  feed the screensaver.
- **FR-KID-20 [M3]** Celebrations come from a **catalog** (confetti, buddy
  dance, fireworks, star shower, bubbles), randomized so they never repeat
  twice in a row. The bedtime variant is calm (soft sparkles, quiet chime).
  All respect mute and reduced-motion settings.
- **FR-KID-21 [M3]** Design guardrails: praise effort ("You did it
  yourself!") over totals, use surprise rewards sparingly, **no streak
  pressure for Little/Preschool**, and **no loss mechanics** (nothing is
  ever taken away from a toddler's collection).

#### 10.7.5 Feelings & buddy
- **FR-KID-22 [M3]** **Buddy:** each child picks a buddy character (bunny,
  dino, unicorn, puppy, robot). It appears in celebrations, the progress
  path, What-to-wear and the morning greeting.
- **FR-KID-23 [M3]** **Feelings check-in** (Preschool+): a face grid with
  voiced labels, embeddable as a routine step. A parent-only report shows
  patterns over time (Hearth parity). Never shown on shared Home screens.

### 10.8 Toybox (`FR-TOY`)

**Purpose.** A safe, ad-free, offline play space with games that *stretch
her thinking* from age 2 to 5, adapt to her level, and respect family limits.

- **FR-TOY-01 [M3]** **Launcher:** big illustrated square tiles (six across
  on a landscape wall, four on a portrait one, two on a phone), no reading
  required, every game on by default (owner, 2026-10-07: ages are starting
  points), with a "new!" sparkle on games not yet opened. Order (owner,
  2026-10-08): games added to the Toybox in the last 30 days that the
  child hasn't played a round of yet, newest first; then their favorites,
  the (up to six) games with the most finished rounds (free-play games:
  sessions) in the last two weeks, three at least, most first (the time
  of a visit left unfinished, recorded for the daily budget, counts for
  neither); then the rest, the ones that suit
  the child's stage first. A new game drops into place once played.
  Grown-ups can switch any game off per kid. A grown-up corner leads to
  settings.
- **FR-TOY-02 [M3]** **Launch set (M3).** The full catalog with age bands,
  skills and difficulty ladders is in Appendix B.

  | Game | Ages | What it does |
  |---|---|---|
  | **Paint Studio** | 2+ | Brushes, crayon, marker, spray, rainbow; stamps; backgrounds; undo; her last six paintings hang there next time, to go on with |
  | **Magic Coloring** | 2+ | Tap-to-fill line art; themed packs |
  | **Bubble Pop & Fireworks** | 2+ | Cause and effect, finger trails |
  | **Animal Sounds Farm** | 2+ | Tap animals; hear the name and the sound |
  | **Shape Sorter** | 2+ | Drag shapes into matching holes |
  | **Jigsaw** | 2+ | 2 → 24 pieces, using **family photos** |
  | **Memory Match** | 2.5+ | 2 → 12 pairs; family-faces option |
  | **Feed the Monster** | 2.5+ | Sort by color, shape or category ("only red food!") |
  | **Counting Garden** | 3+ | Tap to count 1–15, then "how many?" |
  | **Xylophone & Drums** | 2+ | Low-latency pentatonic instruments |

- **FR-TOY-03 [M4]** **Expansion set:**
  - Patterns, Odd-one-out, Shadow Match, Size Order
  - Finger Mazes, Sequencing Stories
  - Letter & number tracing (every capital and small letter, numbers to twenty), including **tracing her own name**
  - Letter sounds, Rhyme Time, Picture Sudoku 4×4, Spot the Difference
  - I-Spy, Who's That? (family faces)
  - Build-a-Creature, Music Sequencer
  - Weather Dress-Up, Freeze Dance, Breathing Buddy
  - Story Time (picture books read aloud; bundled offline narration, the owner's choice over family recordings)
  - Numbers and letters (added 2026-10-04): Dot-to-Dot, Big & Little
    Letters, Frog Hop, Word Builder, Hear the Sound, Sight Words, Banana
    Balance, Who Has More?, Name Zoo, Tallies, Hundred Square — number
    order, comparing and adding; capitals and small letters, alphabet
    order, word building, listening, sight words, first names, tallying and
    counting past twenty
   - More numbers and letters, built on the games played most (added
     2026-10-08): Cookie Count, Letter Monster, Bus Stop, Word Pop, Rocket
     Countdown, Alphabet Train, Number Fishing, Letter Creatures — counting
     out a set of a given size, adding and taking away as a story she
     watches, counting back from twenty, reading numerals to twenty on the
     move, pairs that make five; letter names, small letters, letter
     sounds and first sounds, fed to a monster or built into a creature;
     sight words at a glance, on moving bubbles; where a letter sits in
     the alphabet
   - Six more number games on the skills her longest-played games exercise
     (added 2026-10-10; the owner chose to show all six from 2½, her age):
     Creature Count — counting out a set as parts on a creature she
     dresses, then reading the numeral alone; Snack Snap — amounts at a
     glance on plates (rows, dice pips, ten-frames), flashed and covered
     at the top level;      Finger Count — fingers as numbers, five and some
     more on two hands; Animal Race — first, second, third and last as a
     race she ribbons; Bead Slider — the counting rack, fives and tens
     to twenty; Fair Share — sharing cupcakes equally between the
     monsters, one left over at the top
   - Four number games for fun (added 2026-10-13, all from 2½): Dice
     Dash — a board game with ladders and slides and no one to lose to:
     dice patterns, one counted hop per dot, counting on, two dice added;
     Block Tower — building a tower to a number, as tall as another, one
     taller or shorter; Drum Count — counting sounds and actions, by ear
     at the top; Peekaboo Pals — how many are hiding: the parts of a number
   - For a three-year-old (added 2026-12-22): Alphabet Castle — all 26
     letters on one screen from the first round, each asked once before any
     comes again, so every castle ends with the whole alphabet; Caterpillar
     Count — counting from one to fifty, a tap a number and ten a round,
     each ten in its own color; Color Mixer — what two colors make, each
     new one a missing stripe of a rainbow


- **FR-TOY-04 [M3]** **Adaptive difficulty:** each game tracks how rounds
  end. It levels up after three wins at a level with no miss between them,
  among the last six rounds there; a round won with a hint counts neither
  way (owner, 2026-12: it used to end the streak, and a three-year-old never
  left the easy levels). A first level that is one long round with nothing
  to get wrong (Alphabet Castle's 26 windows) takes one win. Where there are
  only two answers, one slip is a miss:
  a guess is right half the time, and "won with a hint" let 99 % of random
  tappers climb. It eases off after three misses in a row, and
  **never shows failure screens** (gentle retry cues instead). Parents can
  pin a level. Little hands tap twice, and with several fingers: **nothing
  counts between an answer and the next question.**
- **FR-TOY-05 [M3]** **Parent controls:** games on/off, daily time budget
  with a friendly "Toybox is sleeping" ending (with a countdown warning), both
  said aloud, since she can't read: "Two more minutes!" takes its turn with the
  game's own voice, and nothing talks over the goodnight; Toybox hours (closes at bedtime), volume cap, and Toddler Lock (§9.3).
- **FR-TOY-06 [M4]** **Skills progress** (parent view, Settings → Toybox,
  read-only): per kid, the last seven days (time each day, rounds, the games
  played with their levels), the skills those games practice (each game's
  catalog skills) and where each is mastered (three wins at a game's top
  level), and the games not tried yet (no finished round or free-play
  session; a visit left mid-round is time, not a try). Derived from
  `game_events` on every display, no progress table. Item-level detail
  ("counts to 7, recognizes 12 letters") would need per-item results in
  `game_events`: a follow-up.
- **FR-TOY-07 [M3]** Content and assets: original or permissive art
  (**Kenney CC0** game assets, **Fluent Emoji** MIT, commissioned or
  generated illustrations reviewed for style consistency), CC0 sound
  effects, and parent or grandparent voice recordings. **No ads, no links,
  no purchases, no network needed** (family photos are pre-cached). The
  games' own voice (letters and their sounds, words, rhymes, I Spy clues,
  numbers, breathing prompts) is pre-generated offline with an open-weights
  TTS engine and bundled, since the frame has no TTS engine; letter sounds
  are spelled the way children hear them ("buh", a short "a"), not as
  names.
  What she makes in Paint Studio, Build-a-Creature and Music Sequencer is
  kept for each child on the display she made it on (key-value rows that
  don't sync: a painting is up to a few hundred KB of strokes). The synced
  `artwork` table waits for the proud wall (FR-KID-19).
- **FR-TOY-08 [M3]** Engineering: each game is a self-contained module built
  on `CustomPainter`/sprites (no physics engine) with a T1 frame budget
  test. Sound effects use flutter_soloud for under 30 ms latency (verify in
  M0).
- **FR-TOY-09 [M4]** **A game left alone goes quiet.** It asks, reminds her
  twice (every game that asks something does, with its hint showing where it
  has one), and then waits for a touch, which brings the reminders back. A 🔊
  says the question again whenever she likes. Freeze
  Dance, played without touching, starts three songs and then waits for a tap;
  Music Sequencer's beat rests after a minute. When the display goes to its
  photos, the night clock or off (§10.12), the open game closes without a
  sound, and only the time up to her last touch counts toward her day
  (FR-TOY-05).

### 10.9 Music box (`FR-MUS`)

**Purpose.** A parent-curated wall of big album-art tiles that a toddler can
tap to play, whatever service the song lives on.

**Status: deferred** (owner, 2026-10-05). The requirements below stand,
but the music box isn't being built now; we'll come back to it later.

- **FR-MUS-01 [M3]** Tiles: cover art, title (optionally hidden for
  toddlers), and per-profile boards ("Ava's songs", "Dinner music",
  "Lullabies"). Parents curate tiles from the companion or web admin by
  pasting a link or searching.
- **FR-MUS-02** Sources:

  | Source | Plays on | Milestone | Notes |
  |---|---|---|---|
  | **Own files** (upload, or a NAS folder via the Hub) | This display, offline, ad-free | **[M3]** | Cached on the device. The best toddler experience. |
  | **YouTube / YouTube Music** | This display (embedded player) | **[M3]** | Curated video IDs only. Ads possible. Some videos block embedding (detected and flagged). |
  | **Spotify** | Any Spotify Connect device (Echo, Sonos, phone; the frame only if the Spotify app runs on it) | **[M3]** | Official Web API; Premium required (§13.7) |
  | **Amazon Music** | An Echo, via Home Assistant (Alexa Media Player) | **[M4]** | Unofficial on the HA side; a tile can also run any HA script |

- **FR-MUS-03 [M3]** Playback UI: huge play/pause and next, an animated
  "now playing" tile (equalizer bars at 15 fps on T1), and a **volume
  limiter**. A **sleep timer** fades out at the end.
- **FR-MUS-04 [M3]** Output target per board: "this display", a Spotify
  Connect device, or a Home Assistant media player (kitchen speaker). The
  tile shows where it will play.
- **FR-MUS-05 [M4]** ★ **Dance party:** an optional HA scene (colored lights)
  while a "party" board plays. **Freeze Dance** (Toybox) uses the same
  player.
- **FR-MUS-06 [M4]** Kid room role: lullaby board, white noise and nature
  loops (bundled), and a fade-out timer.

### 10.10 Timers, alarms & announcements (`FR-TMR`)

- **FR-TMR-01 [M2]** Multiple named kitchen timers with preset chips (1, 3,
  5, 10, 15, 30 min, custom) and a big ring countdown. They stay visible
  as a floating pill on every screen. When finished: chime, pulsing pill
  and a wake from screensaver.
- **FR-TMR-02 [M2]** Timers sync: start on a phone and it rings on the wall
  (or both). Recipe cook-mode timers are named after the step.
- **FR-TMR-03 [M3]** **Visual kid timers** (red disc) for routines, plus
  "5 more minutes" transitions with a gentle sound.
- **FR-TMR-04 [M4]** Scheduled **announcements** ("Bath time in 10 minutes")
  with chime, optional voice (§13.8), and target devices. Quiet hours are
  respected.

### 10.11 Smart home: Home Assistant (`FR-HA`)

- **FR-HA-01 [M4]** Connect HA (URL + long-lived token on the Hub). Choose
  exposed entities by room. Tile kinds: light (with brightness), switch,
  scene, script, climate, cover/garage, lock, media player, sensor.
- **FR-HA-02 [M4]** Safety: **locks, alarm and garage need grown-up mode.**
  Kid surfaces only show tiles explicitly marked kid-safe ("Ava's lamp").
- **FR-HA-03 [M4, built]** **Doorbell pop-up:** a ring wakes every display
  but kid rooms' (from the photo frame, Night or a dark screen), chimes once
  (the doorbell ding-dong, §11.5) and covers the screen with the door's name,
  the camera and **Dismiss**. Two things ring it: the **doorbell entities**
  chosen in Settings → Home Assistant (an `event` entity's new press — not
  its restore from `unavailable` —, or a sensor going off → on) and a
  **`dearth_doorbell` event** fired by any HA automation (optional data
  `camera`, a camera entity, and `name`, "Back gate"). Presses within 10 s
  showing the same camera are one ring. The camera refreshes from snapshots,
  2 fps on T1 and 4 elsewhere, each asked for at the box's pixel width and
  decoded at that size; the next only after the last landed. Dismiss closes
  it on every display; nobody answering closes it after 2 minutes. "Ring it
  now" (admin) tries it out. Quick actions (unlock, behind grown-up mode)
  come with the tiles (FR-HA-01/02).
- **FR-HA-04 [M4]** **Presence wake:** HA motion or occupancy sensors near
  a display wake it from screensaver or night-off. This compensates for the
  frame having no camera or proximity sensor.
- **FR-HA-05 [M4]** **Who's home** widget from HA person entities.
- **FR-HA-06 [M4]** HA → Dearth: HA automations fire `dearth_*` events
  (announcement, chime, wake, show tile), e.g. "Washer done" → announcement.
  Dearth → HA: events such as `routine_started` and `display_mode_changed`
  for automations like dimming lights at bedtime.
- **FR-HA-07 [M4]** TTS and notifications are provided via HA (§13.8,
  §10.14).

### 10.12 Device roles & display modes (`FR-DEV`, `FR-DSP`)

**Roles**
- **FR-DEV-01 [M1]** **Kitchen:** full navigation, Kitchen home template,
  family + adult scopes (adult content gated), photo screensaver.
- **FR-DEV-02 [M4]** **Kid room:**
  - **OK-to-wake clock**: moon and dim red/orange means stay in bed; sun and
    green means OK to get up, with per-day times.
  - **Night light**: chosen color at minimum brightness with a fade-off
    timer.
  - Sleep sounds, bedtime routine, music board, "sleeps until" countdown,
    and a morning greeting with weather dress-up.
  - `kid_safe` scope only.
- **FR-DEV-03 [M4]** **Entry (deferred; not yet assignable):** planned
  dedicated layout with today's key events, weather with umbrella and
  jacket hints, leave-by (later), a departure checklist ("backpack, water
  bottle, library book"), pickup assignments, and door/garage status (HA).
  Until this layout lands, the role is not offered in the admin role picker
  and an existing `entry` display keeps the standard kitchen navigation.
- **FR-DEV-04 [M1]** **Personal (phone/desktop):** companion IA (§10.13).
- **FR-DEV-05 [M1]** Per-device settings: name, role, orientation (auto via
  accelerometer, landscape, portrait, reversed), screen diagonal and
  viewing distance (drives UI scale, §11.2), performance tier override,
  schedules, and screensaver collection. On Android, **Android settings**
  (grown-up) opens the system's own Settings app; under a kiosk's lock task
  Android won't start it, and Dearth says how to leave the kiosk instead.

**Display modes** (state machine, evaluated on device and overridable from
the Hub)

| Mode | Enters on | Shows | Exits on |
|---|---|---|---|
| **Active** | Touch, wake trigger | Full UI | Idle timeout |
| **Screensaver** | Idle ≥ timeout (default 5 min) | Photo frame + overlays | Touch, wake trigger, timer or alarm |
| **Night** | Schedule (e.g. 21:00–06:30) or, when the display asks, two minutes of ambient light below 3 lux | Dim warm clock, or very dim photos (optional) | Schedule end, or 20 s of light above 12 lux; touch shows a dim UI for 60 s |
| **Off** | The night schedule, on a display set to "At night: Screen off" (never for a dark room alone) | Screen physically off (FreeKiosk `screen/off`) or black at 0 % brightness | Schedule end, HA presence, timer or alarm (FreeKiosk `screen/on` and the app's own wake lock) |
| **Privacy** | Manual or guest mode | Photos + clock only | Grown-up PIN |

- **FR-DSP-01 [M1]** Mode priority: Off > Night > Privacy > Screensaver >
  Active. Manual "keep awake 1 h" override.
- **FR-DSP-02 [M1]** **Auto-brightness from the light sensor** using a
  lux → brightness curve (log scale between 2 and 800 lux; separate curves
  per mode: the UI 15–100 %, the photo frame 10–85 %, the dim UI at night
  4–35 %, the night clock 1–12 %, Off 0). The light is smoothed (lights on
  are followed in about 2 s, a darker room in about 8 s, so a passing
  shadow doesn't count), small changes are ignored and real ones ramp at
  most 50 % a second, so it never flickers. Applied at the window level by
  the app. Per display (Settings → Screen & sound): Follow the room or
  Android's, and Dimmer / Normal / Brighter. Without a sensor the system's
  brightness stands by day and the night scenes still dim. Settings shows
  the room's lux and the screen's level as they are.
- **FR-DSP-03 [M1]** Touch in Off mode can't wake an Android screen, so
  **Off is only allowed with a scheduled end** (and optional HA presence
  wake). Night (dim) is the recommended default.
- **FR-DSP-04 [M1]** Burn-in and wear: overlays drift and the clock position
  rotates slowly in Night mode.
- **FR-DSP-05 [M1]** **A clock that isn't set yet:** frames have no clock
  battery and boot at their ROM's build date until the network sets the
  time. Until the clock is past 2026-01-01 and no more than a day behind
  the last time the device saw it set, "Setting the time…" covers the app
  and nothing syncs, so no date on screen and no change sent is decades
  off. After a minute it says to check Wi-Fi, and when only the "last
  seen" rule holds it back, offers "The time is right".

### 10.13 Companion app & web admin (`FR-CMP`)

- **FR-CMP-01 [M1]** One codebase, **Personal** role. Android phones: the
  Flutter Android app. **iPhones: the PWA** served by the Hub over HTTPS
  (installable, offline shell, Web Push on iOS 16.4+). Native iOS is a
  later option (needs a Mac and an Apple developer account). On any
  computer or phone the web app **installs as an app of its own** (its
  window, an icon with the other apps): Settings → Screen & sound →
  Install Dearth shows Chromium's install dialog when the browser hands
  it over, and otherwise the steps for that browser (Safari: Add to Dock
  / Add to Home Screen). Chromium installs only from a secure origin
  (https:// or localhost); on a plain http:// Hub address the row says so.
- **FR-CMP-02 [M1]** Phone IA: **Today** (personal agenda + family), **Add**
  (quick-add event, list item, note), **Lists** (store mode), **Approvals**,
  **More** (meals, photos, kids, settings).
- **FR-CMP-03 [M2]** Share targets: "Send to Dearth" for photos (to the
  screensaver), recipe URLs (to recipe import), and YouTube/Spotify links
  (to music tiles).
- **FR-CMP-04 [M2]** **Web admin** on laptop-sized screens for content-heavy
  work: meal planning, photo curation, chore and reward setup, music
  boards, device management, integrations, backups.
- **FR-CMP-05 [M3]** Remote device control: wake or sleep, show
  announcement, play chime, start timer, screenshot, reload.

### 10.14 Notifications (`FR-NTF`)

| Channel | Use | Milestone |
|---|---|---|
| On-display banners and chimes | Reminders, timers, announcements, approvals waiting | **[M1]** |
| **HA mobile app notify** (recommended for this household) | Phone pushes, including **actionable approvals** ("Approve Ava's chore" → HA event → Hub) | **[M4]** |
| Web Push (VAPID) | PWA users (iPhone) | **[M2]** |
| ntfy (self-hosted) | Families without HA | **[M5]** |

- **FR-NTF-01 [M2]** Triggers (each toggleable per person): event
  reminders, approvals pending, reward requests, timers done, severe
  weather alerts, integration failures (admins only). Quiet hours apply.

### 10.15 Onboarding & settings (`FR-SET`)

- **FR-SET-01 [M1]** Device first run: welcome, then **"Connect to your
  Hub"** (scan QR or enter URL, then pair, §9.2), **"Explore the demo"**,
  **"Just the Toybox"** (§7.2 Toybox only) or **"Run it on this device"**
  (§7.2 Solo mode, native platforms).
  Then role, orientation, screen size and viewing distance (with a live
  scale preview), then done.
- **FR-SET-02 [M1]** Household setup wizard (web admin or companion):
  household name, timezone, location (ZIP or map), units and week start;
  family profiles (name, color, photo, role, birthday, kid stage, buddy;
  a birthday picks its year from a grid first, then month and day, and
  shows the year);
  connect Google and map calendars to people; weather (WU key + station, or
  keyless); photos (Amazon link, folder); done. Dearth then offers sample
  chores, routines and meal ideas.
- **FR-SET-03 [M1]** Settings IA, in four groups, each setting in one
  place: **Family** (Household · People · Kids & chores · Toybox), **This
  display** (Screen & sound · Photo frame & night: this display's idle,
  night clock and keep-awake beside every display's photo frame and night
  schedule), **Connected services** (Calendars · Photos · Lists · Recipes ·
  Weather: the forecast pace and a Weather Underground station, FR-WX-04 ·
  Home Assistant: its address and token, the doorbell pop-up, FR-HA-03)
  and **System** (Hub & devices · About). Later: Music, Smart Home tiles,
  Notifications, Backups, Updates, Diagnostics. A search box at the top
  keeps the sections where every word matches the title, the summary or a
  setting inside, and names the settings it matched. Every setting has
  inline help. People: a person's face can come from the family photo
  library (pick a photo, drag and pinch the face into a circle); it is
  their avatar on every display and their face in Who's That?.
- **FR-SET-04 [M1]** Accessibility settings: text size, high contrast,
  reduced motion, color-blind-safe palette, sounds and haptics.

### 10.16 AI assistant: pluggable, deferred (`FR-AI`)

Decision deferred by the owner. v1 ships the **interface and UX hooks
only**.

- **FR-AI-01 [M5]** `AiProvider` interface on the Hub with these
  operations:
  - `extractEvents(text | image | pdf) → EventDraft[]`
  - `extractMealPlan(...) → PlanDraft`
  - `normalizeRecipe(raw) → Recipe`
  - `suggestRecipes(planContext, constraints) → RecipeIdea[]`
- **FR-AI-02 [M5]** **Nothing publishes without approval.** Drafts land in
  an adult-only review queue with field-level diffs. AI is off by default.
  Each feature is toggled separately, and there's a monthly cost meter
  (built from each response's `usage`, FR-AI-05).
- **FR-AI-03 [M5]** Inputs: a forwarded email (IMAP folder poll), a photo
  from the companion, PDF upload, pasted text. Parity with Skylight's Magic
  Import and Hearth Helper.
- **FR-AI-04 [M5]** Reference implementation when enabled: Anthropic
  Messages API over HTTPS from the Hub (there is no official Dart SDK, so
  use raw HTTP). Default model `claude-opus-5-5`, configurable. Use
  structured outputs (`output_config.format` with a JSON schema; every
  object `additionalProperties: false`), images and PDFs as content blocks,
  and check `stop_reason` (including `refusal`) before reading content.
  Opt into server-side refusal fallbacks. Re-verify current API details when
  this feature is picked up, since the API evolves quickly.
- **FR-AI-05 [M5]** **Cost discipline** (none of these lowers output
  quality):
  - **Prompt caching from the first call.** Each operation's system prompt
    and JSON schema are frozen text with a `cache_control` breakpoint
    after them; anything per request (today's date from `HouseholdTime`,
    the household's context, the input itself) goes after the breakpoint,
    never inside the cached prefix.
  - **Batch what nobody waits for.** The IMAP email poll and background
    `suggestRecipes` go through Message Batches (half price, results within
    24 h); their drafts land in the review queue anyway (FR-AI-02). Pasted
    text, companion photos and PDF uploads that a grown-up is waiting on
    stay live calls.
  - **Shrink inputs on the Hub.** Downscale photos before sending (to the
    size the model reads, not the camera's) and send only the PDF pages
    that matter.
  - **Size the output.** Each operation sets a `max_tokens` that fits its
    schema, with headroom; a `max_tokens` stop is treated as a failed
    draft, not parsed.
  - **The cost meter prices every token kind.** It sums `usage` per
    feature and month: regular input, cache writes, cache reads and output,
    each at its own rate, with rates kept as configurable data checked
    against the published pricing, never hard-coded. It is also the
    baseline for any later cost work.
  - **Effort and model are tradeoffs, not free wins.** Set `effort`
    explicitly per operation (the default model's own default is
    `medium`); lower it, or change model, only when an eval of real
    household inputs shows quality holds.

### 10.17 Administration, updates & diagnostics (`FR-ADM`)

- **FR-ADM-01 [M1]** **Devices view:** online state, app version, role,
  tier, renderer backend, memory and CPU, frame stats (p50/p95), uptime,
  last error, data cache sizes. A grown-up can **remove** any other device
  (PIN, then a confirmation): its token is revoked at once, it drops off
  the list, and it has to pair again to come back. A display that
  disconnects itself tells the Hub first (best effort), so the list keeps
  only displays that can still sync.
- **FR-ADM-02 [M1]** **Remote screenshot:** the device renders its own
  Flutter layer to PNG and uploads it. `adb screencap` returns 0 bytes on
  this ROM, so this matters.
- **FR-ADM-03 [M1]** Remote log tail and crash reports, stored on the Hub
  only.
- **FR-ADM-04 [M2]** **App updates:** every green push to `main` that
  changes more than documentation (§16.2) publishes a GitHub release with
  an APK per ABI, all signed with one release key.
  The Android app reads the latest release from GitHub itself (two minutes
  after start, then every four hours, and when Settings → Updates opens),
  shows a newer build there, and a grown-up installs it. A display that can
  install silently can also install by itself, nightly or when idle.
  Install mechanics depend on the device (§15.3). The Hub updates itself
  the same way: it checks GitHub every hour, shows its version in
  Settings → Updates, and installs when a grown-up taps, nightly or right
  away, as the household chose. (The owner chose GitHub
  over a Hub-hosted feed on 2026-10-10: it works in demo, Solo and Hub
  modes, and displays update without waiting for a newer Hub. For the
  Android app it is the only direct network call outside the Hub, besides
  the loopback FreeKiosk bridge; §9.6 lists the other built-in calls: the
  Hub's own GitHub check, web fallback-font redirects and catalog photos.)
- **FR-ADM-05 [M1]** Integration health page: status, last success, next
  run, quota use (WU calls per day, Spoonacular points), and a "Reconnect"
  button.

---

## 11. UX & design system

The bar: it should feel like a premium appliance, not a hobby app. That
comes from consistency (tokens, components, motion rules), restraint (calm
by default) and craft (typography, spacing, photography). It must stay
within the T1 performance budget.

### 11.1 Design principles

1. **Glance first.** The most important answer on each screen is the
   biggest thing on it. Secondary information is quieter, not smaller-than-
   readable.
2. **People are the color.** Profile colors are the primary color system:
   events, chores, avatars and lists. The brand accent is used sparingly.
3. **Calm by default, delight on demand.** Ambient screens are still.
   Motion and sound mark moments that matter: completions, celebrations,
   timers.
4. **Big, forgiving touch.** Wall targets ≥ 64 dp (≥ 48 dp for dense
   secondary controls). No double-taps, hovers, right-clicks or tiny close
   buttons. Generous hit-slop.
5. **Keep context.** Details open in side sheets (landscape) or bottom
   sheets (portrait) over the current view. State survives rotation and
   screensaver.
6. **Kid surfaces are their own world.** No reading required, no
   destructive actions, voice and picture first, bigger everything.
7. **Performance is a design constraint.** Effects are designed per tier;
   every component lists its T1 behavior.
8. **Tokens, not one-offs.** Every color, size, radius, duration and curve
   comes from `dearth_ui` tokens. Lint rules flag raw values in feature
   code.

### 11.2 Scale, grid & navigation

**UI scale.** The panel reports a bogus physical DPI, and Android's density
override (173) is an arbitrary vendor choice. So Dearth computes its own
**`uiScale`** from the configured screen diagonal, resolution and **viewing
distance** (near ≈ 0.5 m, room ≈ 1.5 m, across-kitchen ≈ 3 m). The user can
adjust it from 80 % to 140 % with a live preview. All typography and spacing
tokens multiply by `uiScale`; layout breakpoints use logical size. Reference:
on the 27" frame at "room" distance, `uiScale = 1.0` and Body text = 22 dp
(≈ 7 mm line height).

| Display class | Columns / gutter / margin | Navigation |
|---|---|---|
| Wall-L (1777×1000 dp) | 12 / 24 / 32 dp | **Left rail**, 104 dp wide, icons with always-visible labels; every destination fits without scrolling (on a short screen the list shrinks to fit). No clock in the rail: the time is Home's big clock, and holding it opens the kiosk menu (§9.3) |
| Wall-P (1000×1777 dp) | 6 / 24 / 32 dp | **Bottom bar**, 5 destinations + More |
| Tablet | 8 / 16 / 24 dp | Rail (landscape) or bottom bar (portrait) |
| Phone | 4 / 16 / 16 dp | Bottom bar: Today · Add · Lists · Approvals · More |

Primary destinations on Kitchen: **Home, Calendar, Meals, Lists, Kids,
Toybox, Music, Photos, Home Control (M4), Settings**. Roles can hide any of
them.

### 11.3 Visual language

**Direction: "Warm Daylight."** Warm paper neutrals, deep ink text, soft
depth, rounded geometry, photography-forward, people-colored accents.
**Evening** (dark) uses deep blue-charcoal; **Night** uses near-black with
dim amber text that is easy on eyes in a dark room.

| Token | Light | Evening (dark) | Night |
|---|---|---|---|
| `surface` | `#F7F4EE` | `#14161C` | `#000000` |
| `surface-raised` (cards) | `#FFFFFF` | `#1D2029` | `#0B0B0B` |
| `surface-sunken` | `#EFEAE1` | `#0F1116` | `#000000` |
| `ink-primary` | `#1E1C24` | `#F2F0EC` | `#B8753A` |
| `ink-secondary` | `#5E5A66` | `#A9A6B2` | `#6E4A2A` |
| `outline` | `#E2DCD1` | `#2C3040` | `#1A1209` |
| `accent` (brand) | `#5B5BD6` | `#8E8CF5` | `#8A5A2E` |
| `success` / `warning` / `danger` | `#2E9E6A` / `#E9A23B` / `#D9534F` | `#4CC38A` / `#F5B85A` / `#F07470` | dimmed variants |

*(Proposed values; final values come from the M0 design pass with contrast
checks for every pairing.)*

**Profile palette** (12 colors, each with `solid`, `tint` and `on-solid`,
tuned for both themes and checked for color-blind distinguishability; color
is never the only signal):
Coral `#F2795D` · Amber `#F2B33D` · Lime `#8CC152` · Mint `#3CC59A` ·
Teal `#26A9A0` · Sky `#3D9BE9` · Indigo `#5B6CF2` · Violet `#9B6CF0` ·
Pink `#EE6BA8` · Red `#E5484D` · Brown `#A8785A` · Slate `#6B7A8F`.

**Typography** (bundled, subset to Latin, no runtime fetch; both OFL):
- **Plus Jakarta Sans** (variable) for UI. Use **tabular figures** for
  clocks, times and quantities.
- **Fredoka** (variable, rounded) for kid surfaces and playful display
  numerals.
- Alternatives to evaluate in M0: Nunito, Figtree, Inter.

| Style | Wall size (dp @ uiScale 1.0) | Use |
|---|---|---|
| Clock XL | 120 / weight 300 | Screensaver, night clock |
| Display | 72 / 600 | Home clock, big temperature |
| H1 | 44 / 700 | Screen titles |
| H2 | 32 / 650 | Section titles, Up next |
| Title | 26 / 600 | Card titles, event titles |
| Body | 22 / 450 | Default text |
| Label | 18 / 600 | Chips, buttons, metadata |
| Caption | 16 / 500 | Timestamps, sources (minimum on wall) |

The phone class uses a 0.72× type ramp.

**Icons & illustration**
- **Material Symbols Rounded** (variable font; outlined by default, filled
  for the active state) for UI.
- **Fluent Emoji** (MIT; 3D style) for content: event icons, chores, meals,
  weather "for kids", rewards. Pre-rasterized at 96/192/384 px and selected
  per size. *Not built yet:* today content emoji come from the system font,
  with `DearthEmoji.ttf` (`tool/fonts/make_emoji_font.sh`: the Noto emoji
  Android 10's font lacks) last in every fallback list, and `DEmoji` draws
  each one once into an image at its on-screen size (emoji drawn as text
  under a changing transform are re-uploaded every frame on the frame).
- Empty-state illustrations and kid scenes in one consistent style,
  precompiled with `vector_graphics`.

**Shape & depth**
- Radius tokens: S 12 · M 20 · L 28 · XL 36 · pill.
- Elevation: e0 flat · e1 card (y 2, blur 8, 8 % ink) · e2 raised (y 8,
  blur 24, 12 %) · e3 sheet.
- Single analytic shadows only. **No glassmorphism blur on T1**; "frosted"
  surfaces use semi-opaque fills instead.

### 11.4 Motion

| Token | Duration | Curve | Use |
|---|---|---|---|
| `micro` | 90 ms | easeOut | Press states, toggles |
| `fast` | 150 ms | easeOutCubic | Chips, small reveals |
| `standard` | 220 ms | easeOutCubic | Sheets, fade-through between destinations |
| `emphasized` | 320 ms | cubic(0.2, 0, 0, 1) | Card → detail, celebrations' entrance |
| `ambient` | 1,200 ms | easeInOut | Screensaver crossfade |
| `celebration` | ≤ 1,600 ms | custom | Confetti, buddy dance, star flight |

Rules:
- Animate **transform and opacity of leaf layers**; never animate the
  layout of large subtrees.
- No animated blur or shadow radius.
- Stagger at most 6 items at 30 ms.
- Top-level navigation uses **fade-through** (no sliding pages on T1).
- Card → detail uses a hero/container transform on T2+ and fade + scale
  on T1.
- Reduced motion turns everything into ≤ 150 ms crossfades and calm
  celebrations.

### 11.5 Sound

- Adult UI is silent by default.
- Kid surfaces have tap and success sounds.
- Chimes: timer (escalating), reminder, announcement, doorbell.
- Volume per category, quiet hours, and a global mute on the Home header
  long-press.
- All sounds are short CC0 or self-produced assets, loudness-normalized.

### 11.6 Themes

- Light, Evening, Night. **Auto** switches at local sunset and sunrise (NOAA
  solar math at the household location) or when ambient light crosses a
  threshold; the user picks the source.
- ★ **Seasonal accents** (opt-in, subtle): leaves in fall, snow in December,
  hearts in February. On T1 these are static or use ≤ 20 particles at
  20 fps.

### 11.8 Component library (`dearth_ui`)

Foundation: `DTokens` (color, type, space, radius, motion, elevation per
theme × tier × uiScale), `DIcon`, `DEmoji` (sized bitmap selection),
`DText` styles.

Components:
- **Containers:** `DCard`, `DTile`, `DSection`, `DSideSheet`, `DBottomSheet`,
  `DDialog` (no nested dialogs)
- **Feedback:** `DToast`, `DBanner`
- **People:** `DAvatar` (with progress ring), `DProfileChip`
- **Calendar:** `DEventPill`, `DTimeGrid`, `DMonthGrid`, `DAgendaList`
- **Controls:** `DBigButton`, `DSegmented`, `DStepper`, `DPinPad`
- **Progress & time:** `DCountdownRing`, `DVisualTimer`, `DProgressPath`
  (kid routine path)
- **Charts:** `DRangeBar` (weather high/low), `DSparkline`, `DBarStrip`
- **Media:** `DPhoto` (blob-backed, sized decode, placeholder color)
- **States:** `DSkeleton`, `DEmptyState`
- **Moments:** `DCelebration` (catalog player), `DStickerCanvas`

Each component documents its T1 behavior, has golden tests for 4 display
classes × 3 themes, and appears in the **widget gallery** app for design
review.

### 11.9 Accessibility & i18n

- WCAG 2.2 AA contrast for all text and icons in Light and Evening themes
  (Night is exempt by design, but readable).
- Screen-reader labels on every interactive element. Color plus icon or
  text for every status. A color-blind-safe palette option.
- Text size setting (independent of `uiScale`), high-contrast mode,
  reduced motion.
- English first, with the strings in the code. **[M5]** All strings
  externalized (ARB, `flutter_localizations`).
- Dates, times and numbers follow locale + household timezone; week start
  is configurable.

### 11.10 Toddler-proof interaction rules

1. Kid surfaces have **no destructive or irreversible actions**.
2. The **first touch on a sleeping display only wakes it**; it never
   activates the control underneath.
3. A **multi-tap storm** (≥ 6 taps/s) on non-kid screens triggers a gentle
   "Little hands detected 🐣" overlay offering Toybox or Music. Nothing
   underneath is triggered. ★
4. Long-press actions need ≥ 600 ms and show progress feedback. Drag
   actions need a deliberate threshold.
5. Dialogs never stack. A tap on the backdrop never confirms.
6. Exits from kid surfaces go through the grown-up corner (3 s hold + PIN).

---

## 12. Performance engineering

Performance is a feature with budgets, tooling and release gates. All
numbers refer to the JT215M (T1) in **profile** builds unless noted.

### 12.1 Budgets

| Budget | Target |
|---|---|
| Frame (56 Hz) | 17.9 ms total. UI thread (build + layout + paint record) p90 ≤ 7 ms; raster p90 ≤ 10 ms |
| Jank | < 1 % janky frames per scenario; no frame > 50 ms outside cold start |
| Cold start → Home interactive | ≤ 3.5 s (splash shows the clock within 1 s) |
| Memory (PSS) | No fixed ceiling (owner, 2026-10-11: the 2 GB frame has room; 220 MB was never a real limit). What counts: no growth over a soak, and no rise against the perf gate's baseline without a reason |
| Dart heap | ≤ 60 MB steady |
| Image cache | T1 48 MB / T2 96 MB / T3 160 MB (`PaintingBinding.imageCache`) |
| CPU | Idle Home ≤ 3 %; screensaver ≤ 12 %; Toybox games ≤ 45 % |
| APK size | armeabi-v7a APK ≤ 35 MB (fonts subset, assets compressed, icons tree-shaken) |
| Device disk caches | Photos 1.5 GB · music 2 GB (*planned*) · recipe images 200 MB · other blobs 300 MB (LRU; settings for these are *planned*) |
| Device network | No polling. One WebSocket; blob fetches are prefetch-scheduled |

### 12.2 Renderer strategy

- On the frame, Flutter's engine picks **Impeller's OpenGL ES backend** (the
  PowerVR Rogue Vulkan 1.0 driver is denylisted). Impeller keeps no raster
  cache, so everything on screen is drawn again on every frame that
  anything moves, and the GE8300 is fill-rate bound with no clock headroom.
  Measure with `dumpsys SurfaceFlinger --latency` or the perf gate (§12.9):
  HWUI `gfxinfo` sees nothing under a Flutter surface.
- **Shipped (owner decision 2026-10-05): Impeller at native resolution.**
  The Skia opt-out (measured 56.8 fps against Impeller's 14 on the old
  Toybox grid) and lower resolutions (`wm size`: 57 fps at 540p) were
  rejected for renderer longevity and photo and text crispness. No renderer
  flag ships in the manifest.
- So the gap is closed app-side: costly fills are what hurt. A full-screen
  gradient drawn corner to corner costs ~73 ms a frame there (top to bottom:
  ~5 ms), and gradients inside paths, rounded cards and scaling radial glows
  are the same slow kind; flat fills, `DStillPaint` (a still painter drawn
  once into an image) and emoji as images (§11.3) are the fixes. Text that
  moves with a scroll counts too: the Toybox launcher's tiles (title, level
  dots, "New!" chip) are each painted once into one image, drawn pixel for
  pixel and unfiltered (`crisp:`) so the words stay as sharp as live text.
  Recipe cards are painted the same way (surface, shadow, emoji tile and
  words in one image); only a photo stays live, over the tile it covers.
  So is the calendar's month: its days and event chips are one image. In the
  time grid (day, 3-day, week, People) each column's event blocks are one
  image, as tall as the hours that have events, and so are the day headers and
  the all-day lane. One detector over each image finds what a finger is on, and
  its painter names every target for screen readers and tests
  (`PaintedTargets`), so an event adds no widget. The images are shared by what
  they show (16 MB in all), so coming back to a week draws the ones it had.
  Paging builds only the title and the days: the view switcher, the filter
  chips and quick add don't watch the date.
- **Revisit on every Flutter upgrade** with the perf gate: PowerVR Rogue
  GLES work, Impeller caching for GLES, and the opt-out's announced removal.
- Escalation ladder for display perf: 1. tighten tier rules and component
  T1 variants; 2. fix the specific hot path; 3. file upstream issues with
  reproductions; 4. a time-boxed Skia opt-out with an exit plan (not
  shipped, by owner decision).

### 12.3 Rendering rules

**Do**
- Wrap independently changing regions in `RepaintBoundary`: clock, timers,
  now-line, each Home widget, celebrations, screensaver layers.
- Use `const` widgets aggressively, and `AnimatedBuilder`/`ListenableBuilder`
  with a `child:` for static subtrees.
- Use `ListView.builder` / `SliverList` with `itemExtent` or `prototypeItem`
  for long lists. Virtualize calendar grids by visible range.
- Draw charts, rings, paths and game scenes in **one `CustomPainter`** each,
  caching a `Picture` when the inputs haven't changed.
- Pre-render expensive looks into bitmaps on the Hub: blurred backgrounds,
  drop-shadowed stickers, gradients over photos where possible.
- Throttle ambient animations (equalizer bars, weather icons, buddy idle
  animation) to **≤ 30 fps on T1** with a frame-skipping ticker.
- Use `FadeTransition`/`ScaleTransition` (layer-backed) instead of
  rebuilding with new opacity values.
- Spread what a screen can't build in one frame: its frame first, at the final
  size so nothing moves, then a part a frame. The time grid opens with its days
  and hours, then the all-day lane, then a column a frame. What replaces
  something on screen is got ready behind it (`Offstage`: laid out, not drawn),
  in fewer frames, since each one is a wait and nothing moves meanwhile. Not on
  the web, which paints live: there it would only draw more often.
- Per-item controls (rows, chips, cells, the shared pressable) create their
  animation controllers on first use, not at build: a ticker per item costs
  at mount and on every `TickerMode` change, animating or not.

**Don't** (checked in review; custom lint rules are *planned*)
- Don't use `BackdropFilter`, `ImageFilter.blur` or `ShaderMask` on T1
  paths.
- Don't put an `Opacity` widget over large subtrees (it forces offscreen
  layers). Use per-leaf alpha.
- Don't stack `ClipRRect`/`ClipPath` over scrolling content. Prefer
  rounded `DecoratedBox` + `Clip.hardEdge` on images.
- Don't animate font size (it churns the glyph atlas). Scale with
  transforms instead.
- Don't nest multiple `BoxShadow`s on cards in lists.
- Don't use Material 3's `InkSparkle` (shader). Use `InkRipple` or custom
  press states.
- Don't use `IntrinsicHeight/Width` in lists, or `shrinkWrap` lists inside
  scroll views.
- Don't run any `Timer.periodic` faster than 1 Hz outside active
  animations.

### 12.4 State & rebuilds

- Riverpod providers expose **narrow** slices. Widgets use `select` so that,
  for example, a ledger change repaints only the ring that depends on it.
- A write that changes nothing on screen (a sync time, another setting, a
  calendar's status) recomputes no events. A query runs again on every write to
  its table, so providers compare values: a setting its raw text, the calendars
  without their sync times, the switched-on calendars as a set.
- drift `watch()` queries are **scoped to visible ranges** (the visible week,
  today's chores) and debounced (16–50 ms) when bursts of ops arrive.
- Clock and countdown widgets own their tickers and align to minute
  boundaries. Nothing else listens to time.

### 12.5 Images & media

- Devices **never decode originals**. The Hub produces derivatives sized for
  each device class (e.g. 1920×1080 cover, 960 px cards, 384 px thumbnails)
  as **baseline JPEG q≈82** (fastest decode on ARM; WebP only where alpha
  is needed).
- Decode at the size shown, whatever the Hub sent: Solo mode's built-in Hub
  has no libvips and sends originals (§7.2), 48 MB decoded for a 12 MP photo.
  Every Hub picture goes through `hubPicturesProvider`, which does this and
  keeps the file (§8.4.7). `precacheImage` the
  **next** screensaver photo at least 5 s before its transition, and keep at
  most 3 decoded full-screen images.
- Placeholders (*planned*): each photo row carries a dominant color and a 16-px
  blur-hash so the first frame is never blank.
- Video is out of scope on T1 except the YouTube player (§13.7).

### 12.6 Memory & lifecycle

- Keep-alive budget per tier: T1 keeps **Home + current** destination;
  T2 also keeps one recent destination. Offstage routes run with
  `TickerMode(enabled: false)`.
- When Android signals memory pressure (`didHaveMemoryPressure`): clear the
  image cache, the emoji and still pictures drawn into images (those on screen
  draw themselves again), drop keep-alives, release game assets.
- Dispose controllers, streams and subscriptions deterministically (lint
  rule). A leak test runs a 1-hour scripted navigation loop in the perf
  gate and asserts no PSS growth beyond 5 %.

### 12.7 Data & isolates

- The database runs on a background isolate. Batches of incoming ops apply
  in single transactions.
- JSON decoding of large payloads (snapshots, recipe searches, and any
  weather report or sync message over 8 KB),
  recurrence expansion, layout precomputation for dense weeks, and recipe
  scoring run in `Isolate.run` or a long-lived worker isolate.
- Nothing on the UI isolate takes more than 4 ms; violations are logged
  with stack traces in debug and profile builds.

### 12.8 Startup

- Show a native splash, then the Flutter frame with clock and cached
  weather within 1 s.
- Open the database and render Home from local data **before** connecting
  to the Hub. What the first frame needs comes in three reads (`DeviceStart`):
  the device's keys in one, the newest sync stamp and the household.
- Start at the performance tier of last time (`perf.tier`): Android's memory
  answer and the device's override come a moment later, and a changed tier
  rebuilds the whole theme.
- Defer the initialization of non-visible features (games, music engine,
  HA) until first use or idle time.

### 12.9 Measurement & gates

- **Perf HUD** (*planned*; hidden developer menu): frame chart (build and raster), PSS,
  CPU, renderer backend, image-cache size, isolate queue depth.
- **Telemetry to the Hub** (local only): per-device p50/p95/p99 frame times
  per screen, jank counts, memory, uptime, shown in Admin → Devices.
- **`tool/perf_gate.sh <device>`**: builds a profile APK whose entry point
  is the scenarios (`apps/dearth_app/integration_test/perf_test.dart`, the
  real app on a demo household at full motion), installs it over ADB over
  the installed Dearth (same package and key), reads one
  `PERF_RESULT` line per scenario from logcat (frame build, raster and
  total p50/p90/p99 from `FrameTiming`, frames over the display's budget
  and over 50 ms, CPU from `/proc/self/stat`, RSS; PSS at the end from
  `dumpsys meminfo`), then puts the installed APK back. Not `flutter
  drive`: FreeKiosk relaunches the app whenever it stops, so the scenarios
  start with the app. The live test binding asks for a frame after every
  frame, which made a still screen redraw at 56 fps; the gate's binding
  passes on only the frames the app asks for. It compares with
  `tool/perf/baseline-<model>.json` (checked in, `--update-baseline`) and
  fails on regressions: p90 frame, build or raster time over 1.25× + 2 ms,
  frames over 50 ms over 1.3× + 5, CPU +3 points, memory ×1.15 (run-to-run
  noise on the JT215M is up to ~20 %). The §12.1 budgets are printed beside
  each scenario; misses already in the baseline don't fail it.
  `--only <scenario>` probes one (`--only games` or `game.<id>` plays
  each Toybox game; `still.<id>`, `quiet.<id>`, `idle.<id>` and
  `--only probes` separate screen, sound and technique costs); `--soak
  <min>` adds the memory soak. It runs unattended and ends in a Markdown
  report beside its logs. It first asks the app what it is (`--es
  dearth_tool session`, answered on logcat as `DEARTH_TOOL session {…}`).
  A display **joined to a Hub is reset** for a clean measurement: the app
  gets a single-use rejoin code from its Hub (`POST
  /api/devices/self/rejoin`), its data is cleared, and afterwards the gate
  hands the code back (`--es dearth_hub --es dearth_enroll`) so it returns
  as the **same device** (only the token is new) and waits until it syncs
  live. Solo, Toybox-only and demo displays are never reset (`--no-reset`
  skips it for any). The scenarios keep their own token in memory
  (`SessionStore(secure: false)`): the Keystore is shared with the
  installed Dearth, and a demo start would wipe it. `--reboot` boots the
  display fresh first. A scenario slower than the baseline is **measured
  again** at once (`debug.dearth.perf_only`, no rebuild) and fails only
  when slower both times: on the JT215M navigate's build p90 swings
  between ~95 and ~160 ms with the same build (cause not found). Exit
  codes: 0 passed, 1 slower or failed, 3 the display couldn't be put back.
  CI can't run it (it needs the frame); the web perf check below stands in
  for it on every push.
- **`tool/web_perf.sh`** (the web perf check, `e2e/perf/web_perf.mjs`): CI's
  `web-perf` job measures each push's web build against the previous
  release's in one frame-like, limited setup: the frame's wall layout
  (1777×1000 at 1.08×), no GPU (SwiftShader), the browser on two cores and
  its main thread throttled 4× (CDP). Both builds run on one runner, in
  alternating rounds (three by default), each from its own test Hub on a
  demo household at full motion (no `e2e=1`, which reduces motion).
  Metrics: start to Home, five screen switches, time lost to slow frames
  (past 1.5 frames at 60 Hz) on Home idle (once the other screens have been visited), opening
  Calendar and Month and paging three weeks (once their emoji have loaded),
  while scrolling Calendar's week, Meals' Discover feeds and the Toybox launcher, and in Bubble Pop, and the
  JS heap. A metric
  past baseline × 1.25–1.3 + slack is measured again (two more rounds of
  both) and fails only when still worse; errors the baseline didn't log
  fail it too. The report is the job summary. The release waits for it
  (§15.3, §16.2). It catches regressions in the Dart and Flutter work every
  platform shares, not the frame's GPU fill costs (§12.2): those need the
  frame gate.

  | Scenario | Measures |
  |---|---|
  | Home idle 60 s | Idle CPU, repaint count |
  | Navigate all destinations ×3 | Transitions |
  | Agenda fling (300 events) | Scroll jank |
  | Week view page ×10 (60 events/week) | Grid layout + paint |
  | Month view open | Chip layout |
  | Recipe search results scroll (40 cards with images) | Image decode + scroll (not yet: needs a Hub's recipe photos) |
  | Cook mode with 2 timers | Ticker cost (not yet) |
  | Screensaver 10 transitions | Crossfade + optional Ken Burns |
  | Celebration ×5 | Particles (Bubble Pop: 120 taps) |
  | Paint Studio 30 s of strokes | Stroke rendering |
  | Toybox launcher fling | The GPU-bound grid (§12.2) |
  | Jigsaw 12 pieces drag | Drag + hit testing (not yet) |
  | 1-hour soak | Memory growth |

### 12.10 Web build

The web build serves development, desktops and the iPhone PWA; the frame runs
the native app.

- **It is built twice, and the browser takes the best it can run**: WebAssembly
  drawn by **skwasm** in Chrome, Edge and the like; JavaScript drawn by CanvasKit in
  Firefox and Safari, where Flutter leaves WebAssembly off, and in old browsers.
- **The database is in IndexedDB**, held in memory by drift's shared worker. The Hub
  sends no isolation headers (COOP, COEP): with them Chrome would put the database
  in files (OPFS), and Home's data came half a second later (ROADMAP, Decided
  against). skwasm draws on the main thread without them, and Chrome's console says
  so; it is harmless.
- **It needs only the Hub.** The renderers, Roboto, every emoji and the few symbols
  the app draws are files of the build (`tool/build_web.sh`), so it starts and
  looks right on a network without internet. Other scripts the bundled fonts
  lack (Chinese, Hebrew) are the exception: the Hub redirects those fonts to
  Google Fonts, and without internet they show as boxes.
- **It arrives compressed.** The build puts a `.br` and a `.gz` beside every file
  that shrinks, and the Hub sends the smallest the browser takes: the app is
  5.7 MB as WebAssembly (2.0 with gzip, 1.8 with Brotli) and 6.3 as JavaScript
  (1.8 and 1.6). Browsers take Brotli only over HTTPS or on localhost. The Hub
  also gzips JSON replies from 1 KB up. What no browser would load (debug
  symbols, two opt-in renderers, flutter_soloud's web files) is left out of the
  build: 31 MB (`tool/web_finish.mjs`).
- **Updates show on the next load or reload.** The Hub serves every file
  with `no-cache` and an ETag, and the PWA service worker (`sw.js`)
  precaches only the app shell (entrypoints, engine, database worker and
  pinned fallback fonts). Navigations and mutable entrypoints (`main.dart.*`,
  boot/bootstrap scripts) are network-first with the cache as the offline
  fallback; other static files are cached lazily on first use, and pinned
  fallback fonts are cache-first because their paths carry their version.
  Every build gets a content-hashed `sw.js` and cache name. Because the
  worker registers only after Flutter's first frame, a page still controlled
  by an older cache-first worker can finish its first load on the old shell
  while the new worker installs and clears the old cache on activation; the
  update shows on the next load or reload (offline loads use the cached
  shell).

---

## 13. Integrations

### 13.1 Adapter framework (`dearth_integrations`)

Every provider implements a small interface:
`CalendarProvider`, `WeatherProvider`, `PhotoProvider`, `RecipeProvider`,
`MusicProvider`, `SmartHomeProvider`.

Shared base behavior:
- Typed config and secrets.
- `probe()` health check.
- Token-bucket rate limiting and **quota accounting** (per-day counters).
- A time limit on every try, from connecting to the last byte of the body:
  20 s, a minute for images and calendar feeds. A try that passes it is
  aborted, so its connection closes, and counts as a network failure.
- Exponential backoff with jitter; honor `Retry-After`.
- Circuit breaker (open → half-open).
- Response caching with TTL.
- Structured health status shown in Admin.
- **Recorded fixtures** so CI runs offline.

No adapter is ever called from device UI code (Solo mode runs the whole
Hub, adapters included, in a background isolate).

### 13.2 Google (Calendar; later Photos Picker, Tasks)

**OAuth (on the Hub)**
- Each family creates its own Google Cloud project with an OAuth **Web
  application** client and enters its ID and secret in Settings →
  Calendars (saved on the Hub). The redirect URI is
  `https://<hub-domain>/api/oauth/google/callback`, or
  `http://localhost/dearth-oauth` for the paste-back flow. Use
  `access_type=offline`, `prompt=consent`, and PKCE.
- **Publishing status must be "In production"**, not "Testing": External
  apps in Testing get refresh tokens that **expire after 7 days**. An
  unverified production app shows Google's "unverified app" warning, which
  the family accepts once. That's fine for personal use (up to 100 users).
  The wiki's Google Calendar page walks through it.
- Scopes, least privilege:
  - M1: `openid email profile`,
    `…/auth/calendar.calendarlist.readonly`, `…/auth/calendar.events`.
  - M2 (optional, to create a "Family" calendar): `…/auth/calendar.app.created`,
    plus `…/auth/calendar.acls` when it is shared from Dearth (Google
    allows sharing only with that scope). Both are asked for only when the
    family accepts the offer (FR-CAL-04).
  - M3 (Photos Picker): `…/auth/photospicker.mediaitems.readonly`.
  - M4 (optional): `…/auth/tasks`.
- Several Google accounts per household are supported.
- Without an HTTPS domain (other families): use the Hub's **paste-back
  flow**. The admin opens the consent URL on any browser, then pastes the
  final redirected URL back into the admin UI. The Hub reads `code`,
  `state` and `error` from whatever is pasted (stray spaces, no scheme,
  only the query), and ignores a `DEARTH_PUBLIC_URL` on a reserved
  example domain (RFC 2606/6761), which would otherwise switch this flow
  off. The wiki's Google Calendar page is the family's step-by-step guide. **Device-code flow is not
  usable**: Google doesn't allow Calendar scopes there.

**Inbound sync**
- Initial sync per calendar: `events.list` with `singleEvents=false` (keep
  masters + exceptions; we expand locally) over a −1 y … +2 y window, then
  store `nextSyncToken`.
- Incremental: `events.list(syncToken)`. On `410 Gone`, do a full resync
  for that calendar.
- **Push:** `events.watch` channels to
  `https://<hub-domain>/api/webhooks/google/calendar`. A notification
  triggers an immediate incremental sync. Channels renew before their
  `expiration`. A fallback poll runs every 10 min.
- Cancelled events (`status=cancelled`) → tombstones. Exceptions map to
  `recurring_parent_id` + `original_start`.

**Outbound**
- Device edits arrive as ops. The Hub outbox sends `insert`/`patch`/`delete`
  with `If-Match: <etag>`. On `412`, refetch and resolve per calendar policy
  (default: **last-writer-wins on field level**, using Google's `updated`
  vs the op HLC time). The user sees a toast if their edit lost.
  A delete is a change like any other, on either side: the later one wins.
- **No edit is lost on the way up.** The outbox lives in `job_states` and is
  filled from `op_log` after a cursor, so a Hub that stops at any moment finds
  every edit again. An edit leaves it once Google has it. No internet, a
  Google outage, a spent quota or an ended sign-in keep it there: the Hub tries
  again after 1, 2, 4 and 8 minutes, then every 10, without a limit. Only a
  refusal of that one event (a 4xx about the event) gives up.
- Settings → Calendars shows how many edits wait and for what, and names each
  event Google refused until it is edited again.
- An event made on the wall gets a Google id derived from its row, so an insert
  whose answer got lost is not made twice.
- **An event given another calendar on the wall** leaves the one it was in.
  `remote_source_id` says which calendar its Google id is in; while that isn't
  the event's `source_id`, the move is still to be made. Within one account
  Google moves the event (`events.move`: same id, guests and video link stay).
  To another account, or when Google refuses (someone else's invitation), the
  Hub deletes it there and makes it anew in the new calendar, without guests.
  To a calendar that isn't Google's, it is only deleted there. A change made in
  Google after the wall's comes along; a delete doesn't undo the move.
  - A series takes its changed and skipped days along.
  - One day of a series given another calendar becomes an event of its own, and
    is cancelled in the series.
- Recurring edits:
  - "This event" patches the instance.
  - "This and following" truncates the master's `UNTIL` and creates a new
    series, with its own instance exceptions for the changed days.
  - "All" patches the master, and the changed days with it. A day that lands on
    another exception's original start takes over that row, because Google has
    one instance per original start.
  - "Never repeats" (and Undo of a repeat just added) sends an empty
    `recurrence` when Google's copy has a rule, because a patch keeps what it
    doesn't name. A series of `RDATE`s alone, which the wall shows without a
    rule, keeps its dates.
  - "This event" edits made on a display become instance exceptions:
    Google's instance id is the series id plus the original start
    (`<id>_20261017T230000Z`, or `<id>_20261017` all-day), so the Hub
    patches that instance, or deletes it to cancel one day.
  - Undo drops the row a changed or deleted day got. Google can't forget a
    changed day, and deleting it there would cancel it, so the Hub patches it
    back to what the series says. It is cancelled only when the series has no
    such day any more.
  - Google promises only the ids and the original start of a cancelled day, so
    the pull takes no more than those and the status from one. The row keeps its
    title and times, and Undo sends them back.
  - Undo for a series writes back the columns the change wrote, and each row's
    calendar and status with them, because by then Google may have sent a deleted day
    back as cancelled. A series deleted in Google is confirmed again under its own
    id, and the new series that "This and following" made is deleted.
- **Reminders** (FR-CAL-20) map to `events.reminders`: popup reminders are
  the wall's leads; an event on `useDefault` stores `calendar` and reminds
  with the calendar's default from Settings → Calendars (none unless the
  family sets one, so a parent's work calendar doesn't chime in the
  kitchen). All-day leads shift by 8 h (Google counts from midnight, the
  wall from 8:00); "Morning of" has no Google form and stays on the wall
  only. Email reminders aren't shown and are sent back untouched. The Hub
  sends reminders upstream only when a display changed them, so other
  edits leave a parent's phone reminders alone. At most 5 per event.
- Loop prevention: the Hub records `(remote_id, etag)` for every applied
  inbound change and never echoes its own writes.

**Quota & health:** incremental sync with push keeps usage tiny. Per-account
health is shown with a "Reconnect" action when a refresh token is revoked.

### 13.3 ICS & CalDAV

- **ICS [M1]:** poll each URL (default 6 h, minimum 15 min) with
  `ETag`/`If-Modified-Since`. Parse defensively (folded lines, TZID,
  EXDATE, RECURRENCE-ID). Replace that source's events in one transaction.
  Local annotations (profile mapping, icon) survive via the `UID` key.
  A feed is UTF-8 unless its server names another charset. One that fails, or
  answers with something that isn't a calendar (a sign-in page), keeps its
  events, says why in its status and doesn't stop the others.
- **CalDAV [M5]:** two-way via `sync-collection` REPORT. iCloud uses
  app-specific passwords.

### 13.4 Weather

**Weather Underground (PWS key)**
- Current: `GET https://api.weather.com/v2/pws/observations/current?stationId={ID}&format=json&units=e&numericPrecision=decimal&apiKey={KEY}`
- Forecast: `GET https://api.weather.com/v3/wx/forecast/daily/5day?geocode={lat},{lon}&format=json&units=e&language=en-US&apiKey={KEY}`.
  Includes day/night parts with `precipChance`, `qpf`, `cloudCover`,
  `uvIndex`, narratives, sunrise/sunset and moon phase. Note that today's
  `temperatureMax` becomes null in the afternoon.
- Nearby stations: `GET https://api.weather.com/v3/location/near?geocode={lat},{lon}&product=pws&format=json&apiKey={KEY}`.
  Postal lookup: `v3/location/point?postalKey={zip}:US`.
- Key limits: **1,500 calls/day, 30/minute**. Hub cadence: current every
  5 min (288/day) + forecast every 30 min (48/day), so about 340/day.
- WU provides **no hourly forecast and no days 6–7** for PWS keys. That's
  why the keyless sources are always on.

**Open-Meteo (keyless; always on)** — verified for Aurora, CO on 2026-10-02
- `GET https://api.open-meteo.com/v1/forecast?latitude=…&longitude=…&timezone=…&forecast_days=10`
- Current: `temperature_2m, apparent_temperature, weather_code, is_day`
- Hourly: `temperature_2m, precipitation_probability, precipitation,
  cloud_cover, sunshine_duration, uv_index, weather_code, wind_speed_10m,
  wind_gusts_10m`
- Daily: `temperature_2m_max/min, precipitation_sum,
  precipitation_probability_max, precipitation_hours, sunshine_duration,
  daylight_duration, uv_index_max, sunrise, sunset, weather_code`
- Cadence: every 10 min by default (5 with a personal weather station), set
  per household in Settings → Household (5 min to 1 hour). Attribution:
  "Weather data by Open-Meteo.com" (CC BY 4.0).
  Free for non-commercial use.
- **[M4]** Air quality via `air-quality-api.open-meteo.com` (US AQI; pollen
  where available).

**NWS (US; keyless)**
- Alerts: `GET https://api.weather.gov/alerts/active?point={lat},{lon}`
  every 5 min.
- Observations: `/points/{lat},{lon}` → `observationStations` →
  `/stations/{id}/observations/latest`.
- A descriptive `User-Agent` header with contact info is required.

**Geocoding:** ZIP → zippopotam.us (US/CA). City → Open-Meteo geocoding.
With a WU key → WU location point. The result is stored once in `household`.

**Unified model** (Appendix D): `Current`, `Hourly[48]`, `Daily[10]`,
`Alerts[]`, `Astro`, each field tagged with source and timestamp. WMO
weather codes and TWC icon codes map to Dearth's icon set.

### 13.5 Photos

#### 13.5.1 Amazon Photos: shared-album link (unofficial, anonymous)

- **Setup:** in the Amazon Photos app, create an album (e.g. "Dearth
  Frame"), Share → **Get link**, and paste the link into Dearth. Supports
  both link kinds and regional domains (`.ca`, `.co.uk`, `.de`…):
  - **Group share links**, what the app makes today:
    `amazon.com/photos/shared/{token}` (older form
    `…/photos/groups/share/{token}`). The token is `{groupId}.{secret}`.
    Read path, verified 2026-10-06 against a real link, no sign-in:
    1. `GET https://www.amazon.{tld}/cdrs/drive/v2/photosGroups/shares/{token}`
       returns the share's `name` and `groupId`.
    2. `GET https://www.amazon.{tld}/drive/v1/search/groups/{groupId}?groupShareToken={token}&searchContext=groups&asset=ALL&limit=200&offset={n}&tempLink=false&resourceVersion=V2`
       lists every file shared into the group, albums' photos included
       (album nodes, `VISUAL_COLLECTION`, are skipped). `resourceVersion=V2`
       is what adds each node's `ownerId`.
    3. `https://thumbnails-photos.amazon.{tld}/v1/thumbnail/{nodeId}?ownerId={ownerId}&viewBox=2048&groupShareToken={token}`
       serves a JPEG, HEIC originals included.
  - **Share links** (older): `amazon.com/photos/share/{shareId}`, read
    as below.
  - Collaborative albums (`…/photos/shared/album/…`,
    `…/photos/shared/collection/…`) need a signed-in viewer and aren't
    supported.
- **Read path** (no cookies or credentials; confirmed by public scripts,
  to be **re-validated in M0** against a real link):
  1. `GET https://www.amazon.{tld}/drive/v1/shares/{shareId}?shareId={shareId}&resourceVersion=V2&ContentType=JSON&asset=ALL`
     returns the album's `nodeInfo.id`.
  2. `GET https://www.amazon.{tld}/drive/v1/nodes/{nodeId}/children?asset=ALL&limit=200&offset={n}&searchOnFamily=false&shareId={shareId}&resourceVersion=V2&ContentType=JSON`
     is paginated. Items carry `id`, `ownerId`, `name` and image metadata.
  3. Derivatives: candidates, in order (validate in M0):
     - `https://thumbnails-photos.amazon.{tld}/v1/thumbnail/{nodeId}?ownerId={ownerId}&viewBox=1920&shareId={shareId}`
     - `…/drive/v1/nodes/{id}/contentRedirection?querySuffix=%3FviewBox%3D1920&shareId={shareId}`
     - `POST …/drive/v1/batchLink?shareId=…` (zip of originals; last resort).
- **Cadence:** refresh the listing every 60 min. Fetch derivatives
  incrementally into the Hub blob store, 150 per source per run; while an
  album still has photos to fetch, the next run comes 20 s later (status
  "adding photos · n of m"), so a large album arrives in minutes, not 150
  an hour. Those catch-up runs download from the hour's listing; only the
  hourly run lists again (with a pause between pages): listing a big album
  every 20 s got the Hub refused with HTTP 503 after ~440 photos. A photo
  that fails to download is skipped until the hourly run. A busy reply
  (429, 5xx) pauses that source, 1 min then doubling up to an hour
  (status "paused · …"), and stops its batch instead of marking photos
  failed. Keep serving from cache forever if Amazon changes anything.
- **One album, one source:** the Hub refuses a second source for the same
  share (however its link was copied: query strings, `groups/share` or
  `shared`), and folds duplicates added earlier into the copy with the
  most photos. Settings → Photo frame → a source → **Remove this source**
  removes it and its photos from every display (the album isn't touched).
  A photo that two sources share is one image (one blob) and shows once.
- **Failure posture:** health badge + docs. The screensaver never goes blank
  (FR-SSV-06). Because no credentials are involved, breakage can't lock
  accounts or trigger 2FA prompts.
- **Privacy:** an unlisted public link (§9.6). Revoke by deleting the share
  in Amazon Photos.

#### 13.5.2 Google Photos: Picker API (official) `[M3]`

- Since March 31, 2025, third-party apps can't browse libraries or albums;
  only user-picked items are accessible.
- Flow:
  1. Hub `POST https://photospicker.googleapis.com/v1/sessions` returns
     `pickerUri`.
  2. The display or admin shows a **QR code**; an adult picks on a phone
     (≤ 2,000 items).
  3. The Hub polls `sessions.get` until `mediaItemsSet`.
  4. The Hub lists `mediaItems` and downloads `baseUrl=w2048-h2048` with
     the bearer token **within 60 min** (baseUrls expire).
  5. The Hub stores derivatives and deletes the session once every photo is
     in. Until then the session stays open (also across a restart, and while
     the family picks again): what Google refused is tried again until the
     session expires.
- Re-pick any time to add more. There's no auto-sync; the UI says so.

#### 13.5.3 Immich (official REST API) `[M3]`

- URL + API key (`x-api-key`). The probe checks server version and key
  scope.
- Uses: album list and assets, `search/random` (sampled pools without
  enumerating), metadata search (date, favorites, people), **memories (on
  this day)**, and `thumbnail?size=preview`.
- Endpoints follow the server's OpenAPI for the detected version; the
  adapter is version-gated.

#### 13.5.4 Folder / NAS `[M1]`

- Paths mounted into the Hub container (`/photos/...`), scanned hourly, at
  most 10,000 pictures each. The scan runs in an isolate: a slow NAS must not
  hold up sync or a page.
- A folder with no pictures, whose source has photos, is an error that keeps
  them: a share that isn't mounted looks just like that. To empty a source,
  remove it.
- HEIC, JPEG, PNG and WebP are supported via libvips. A photo's date is its
  file's; reading EXIF date and GPS is *planned*.

**Common pipeline:** each source yields `photo_item` rows. New ones are written
25 at a time, and the ones that left the source in one write: every write is a
message to each display, and one that shows photos reads its list again. The
photos a run fetched before a service refused are kept. The same image in two
sources has the same sha and shows once; matching near-duplicates by perceptual
hash is *planned*. Derivatives and pre-blurred backgrounds are made on first
request (§14.4).

### 13.6 Recipes

- **TheMealDB:** `www.themealdb.com/api/json/v1/{key}/…` (search, lookup,
  filter by single ingredient, category or area, random). The test key `1`
  works for development. A supporter key unlocks V2 (multi-ingredient
  filter, random selection, latest). Catalog is small (~600–700 meals), so
  it's a baseline source, not the whole story.
- **Spoonacular** (optional key): `complexSearch` (sort=popularity, diets,
  intolerances, maxReadyTime), `findByIngredients`, `{id}/information`,
  `{id}/similar`, random. **Free tier ≈ 50 points/day**: the Hub enforces a
  daily point budget and degrades gracefully when the budget runs out. Its
  terms allow caching for an hour at most and storing only a recipe's id,
  title and image; the owner keeps its recipes in the store below anyway
  (personal, non-commercial use, 2026-10-06).
- **Wikibooks Cookbook** (no key): one request,
  `en.wikibooks.org/w/api.php?action=query&generator=search&gsrnamespace=102&prop=revisions|pageimages|info&rvprop=content&rvslots=main`,
  returns the hits with their wikitext, photo and address. A recipe comes
  from its "Recipe summary" template (servings, time, category), its
  Ingredients section (subsections become ingredient groups) and its
  Procedure section; a "Cuisine of …" link gives the cuisine. Pages
  without both sections are articles, not recipes. CC BY-SA 4.0: every
  card links its page.
- **Racion** (no key): `racion.app/api/recipes?q=…&country=US&lang=en`
  lists summaries; the top four are looked up (`/api/recipes/{id}`) for
  their per-serving ingredients and steps, and the kid flag is carried
  over from the summary. 50 requests an hour and 300 a day per address:
  `X-RateLimit-Remaining-Hour/Day` are read and a search that wouldn't fit
  isn't started.
- **RecipeAPI.io** (free key, `Authorization: Bearer sk_live_…`):
  `/api/v1/recipes?search=…&search_in=both` (plus `ingredients`,
  `cuisine`, `dietary_tags` when they match its values; `per_page` ≤ 10 on
  the free plan). No photos. 500 requests a month, spread over the month.
- **Tasty** (free RapidAPI key, BASIC plan): `tasty.p.rapidapi.com/recipes/list?q=…`
  with `X-RapidAPI-Key` and `X-RapidAPI-Host`. Compilations are opened
  into their recipes and videos skipped; `X-RateLimit-Requests-Remaining`
  corrects the monthly count (500, spread). Unofficial (API Dojo).
- **Recipe store** (owner request, 2026-10-06): every recipe a source
  returns (searches, feeds, "pairs with your plan" lookups, URL imports) is
  kept on the Hub indefinitely in `recipe_cache` (id, source, title, the
  whole recipe as JSON, first and last seen), refreshed when seen again.
  Not synced. When a search's sources come back short of a page (offline,
  a quota spent, a source gone), remembered recipes that fit the query
  fill it; "pairs with your plan" ranks everything remembered. Every
  source is kept, Spoonacular included (owner decision); the bundled
  catalog and the family's box are already on hand. Search answers
  themselves are held 12 hours, so new recipes still turn up.
- **Ruled out** (2026-10-05): Edamam (no free plan any more, and recipes
  may not be stored), API Ninjas (the free plan is for evaluation only and
  forbids storing), MyPlate Kitchen (no API).
- **URL import:** the Hub fetches the page (desktop UA, size and time
  limits), extracts **schema.org `Recipe`** from JSON-LD (incl. `@graph`)
  or microdata, sanitizes HTML, downloads the image, and runs the
  ingredient parser. Pages without structured data trigger "Couldn't read
  this recipe automatically; paste the ingredients?" (with optional AI
  cleanup in M5).
- **Attribution:** every recipe shows source name and link, and provider
  terms are respected (§18).

### 13.7 Music

- **Own files:** upload via the companion or web admin, or point at a Hub
  folder. Tags are read for title, artist and cover art. Files are
  transcoded only if the codec is unsupported (AAC/MP3 pass through).
  Devices cache boards for offline play.
- **YouTube / YouTube Music:**
  - Parents paste links; the Hub resolves title and thumbnail via
    **oEmbed** (no API key).
  - Playback uses the official IFrame player in `webview_flutter`
    (`youtube_player_iframe`) with related videos limited (`rel=0`), no
    keyboard, inline playback, and an overlay that absorbs taps on the
    YouTube logo and title links.
  - Embed-blocked videos (errors 101/150) are flagged on the tile.
  - **M0 spike:** compare an in-tree platform view against a dedicated
    native activity for smoothness and memory on T1.
  - Ads may appear: Premium can't be signed in to inside an embedded player
    on this device.
- **Spotify:**
  - Authorization Code + PKCE on the Hub with redirect to the HTTPS domain.
    Scopes: `user-read-playback-state user-modify-playback-state
    playlist-read-private user-library-read`.
  - Play via `PUT /v1/me/player/play?device_id=…` with `uris` or
    `context_uri`. Devices come from `GET /v1/me/player/devices`.
  - **Premium required.** Spotify apps in development mode are limited to
    an allowlist of users, which is fine for one family.
  - Whether the Spotify Android app runs on the 32-bit frame (making it a
    Connect target with local audio) is an **M0 check**. Otherwise it plays
    on Echo, Sonos or phones.
- **Amazon Music (via Home Assistant) [M4]:** requires the community
  **Alexa Media Player** integration in HA. The Hub calls
  `media_player.play_media` on an Echo entity with
  `media_content_type: AMAZON_MUSIC` and a search phrase. It's fragile by
  nature (unofficial on HA's side) and isolated to that tile type. A
  generic **"HA script" tile** is also offered.

### 13.8 Home Assistant `[M4]`

- **Transport:** the Hub keeps one WebSocket to `ws(s)://<ha>/api/websocket`,
  authenticated with a long-lived access token (address and token in the
  vault, §9.5; never sent to a display), reconnecting with backoff (a refused
  token waits 5 minutes or a new token). It uses `subscribe_entities` for
  exposed entities and the doorbell entities, `call_service` for actions,
  and `subscribe_events` for `dearth_*` events (HA lets only an
  administrator's token subscribe to custom events; without one the entities
  still ring, and Settings says why the event doesn't). Fake providers
  (E2E) never connect.
- **Camera:** displays ask the Hub (`GET /api/ha/camera/{entity}?w=`), which
  fetches `GET /api/camera_proxy/{entity}?width=` (HA resizes) and shares
  each frame for 400 ms, so every display polling costs HA one fetch. Only the
  configured camera, or the one a ring showing now named; never for kid-room
  displays. Rings and their dismissal go out on the `doorbell` ephemeral
  channel (§8.6).
- **TTS for displays without an engine:** `POST /api/tts_get_url`
  `{engine_id, message, language}` returns an audio URL. The Hub fetches and
  caches the clip as a blob; the display plays it with just_audio. Chore,
  routine and reminder prompts can be pre-generated this way when no parent
  recording exists.
- **Notifications:** `notify.mobile_app_<phone>` with actionable buttons for
  approvals. HA returns `mobile_app_notification_action` events, which the
  Hub handles.
- **To-do mirror:** `todo.get_items`, `todo.add_item` and `todo.update_item`
  against a chosen HA to-do entity (FR-SHOP-06).

### 13.9 FreeKiosk bridge (frames running FreeKiosk)

- Local REST at `http://127.0.0.1:<port>` with `X-Api-Key`. FreeKiosk
  serves it on every interface (it has no bind option), so the key is all
  that guards it on the LAN: ~100 random bits. `tool/deploy_frame.sh` makes
  the key once, keeps it in `~/.config/dearth/`, turns the API on and hands
  the key to Dearth (an intent extra; Dearth keeps it in its private
  storage). FreeKiosk only takes a key over ADB while it holds none, so a
  frame that had one needs the new key typed once in its settings (the
  script says so).
- Used for:
  - `POST /api/screen/off` and `/api/screen/on` (true screen off via
    Device-Owner `lockNow()` and wake).
  - `GET /api/status`, `/api/health` (Settings → Screen & sound → Kiosk).
  - `POST /api/reboot` ("Restart this frame", grown-up).
- Brightness is the app's own (window level, FR-DSP-02), not FreeKiosk's:
  FreeKiosk's brightness only reaches its own window, behind Dearth.
- **FreeKiosk's own screensaver is disabled** (provisioning) so it never
  fights Dearth's.
- **A stuck boot screen:** FreeKiosk (v2.0.0-beta.4 and .5) times its boot
  screen with the wall clock; when the network sets the clock while that
  screen is up, its timeout fires at once and loops on "Starting kiosk…"
  under lock task. Two minutes after every boot (uptime clock), Dearth
  checks that it is in front and otherwise asks for FreeKiosk's main
  screen, which ends it (up to three times). Starting an activity from the
  background needs "display over other apps", granted by the script.
- **Fallback when FreeKiosk is absent:** window-level brightness and a black
  overlay. "Off" mode is then 0 % brightness, not a physically off screen.

### 13.10 Holidays

Public holidays come from a bundled dataset (US, CA, GB; the country
follows the household's time zone). Other countries, and school calendars,
arrive via ICS. (An online holiday source, e.g. Nager.Date, was dropped by
the owner on 2026-10-09.)

---

## 14. The Hub server

### 14.1 Responsibilities

The Hub:
- is the **sync authority**: validates ops, keeps the op log, fans changes
  out, and serves snapshots;
- runs **integration workers** and the **job scheduler**;
- runs the **media pipeline** and **blob store**;
- serves the **web app** (iPhone PWA + admin) and the OAuth, webhook and
  pairing endpoints;
- handles **device management**: pairing, roles, commands, diagnostics
  (app updates come from GitHub releases, §15.3).

### 14.2 API surface (v1)

All endpoints live under `/api`, take a device token except where noted, and
return JSON. Those under `/admin` need an admin device's token or the admin
password (`x-dearth-admin`). The routes are in `hub/dearth_hub/lib/src/api/`.

| Area | Endpoints |
|---|---|
| Health | `GET /api/health` (no auth) — JSON checks (database, web app, disk); 200 or 503 |
| Pairing | `POST /pair/start` → code, secret and approve URL · `POST /pair/status` (the waiting device polls) · `POST /pair/claim` (an enrollment code) — no auth, rate limited · `POST /admin/pair/approve` · `POST /admin/enroll` |
| This device | `DELETE /devices/self` · `POST /devices/self/rejoin` |
| Sync | `WS /sync` (push/ack, live ops, ephemeral channels, commands) · `GET /sync/snapshot` |
| Blobs and pictures | `GET /blobs/{sha}?w=&h=&fit=cover&blur=1` · `POST /blobs?normalize=1` (≤ 50 MB) · `GET /img?u=` (a remote picture, resized and kept) |
| Google and Spotify sign-in | `GET /oauth/{google,spotify}/callback` (public) · `GET /admin/oauth/{…}/start` · `POST /admin/oauth/{…}/complete` (the pasted address) · `DELETE /admin/google/{account}` · `POST /webhooks/google/calendar` (public, checked by channel token) |
| Recipes | `GET /recipes/search` · `GET /recipes/discover/{feed}` · `GET /recipes/cuisines` · `POST /recipes/import` · `POST /recipes/recommend` |
| Music | `POST /music/resolve` · `GET /music/spotify/devices` · `POST /music/spotify/{play,pause}` |
| Doorbell | `GET /ha/camera/{entity}?w=` · `POST /ha/doorbell/dismiss` · `GET /admin/ha/entities` · `POST /admin/ha/ring` (a test ring) |
| Places | `GET /geo/search?q=` · `GET /admin/weather/stations` |
| Admin: devices | `POST /admin/devices/{id}` (role, admin) · `DELETE /admin/devices/{id}` · `POST /admin/devices/{id}/command` (wake, sleep, reload, screenshot, chime, announce) |
| Admin: integrations | `GET /admin/integrations` · `PUT /admin/integrations/{name}` · `POST /admin/calendars/ics` · `POST /admin/calendars/google/family` · `POST /admin/jobs/{id}/run` |
| Admin: photos | `POST /admin/photos/sources` · `DELETE /admin/photos/sources/{id}` · `POST /admin/photos/sources/{id}/pick` (Google's picker) · `POST /admin/photos/refresh` |
| Admin: the Hub | `GET /admin/status` · `GET /admin/metrics` · `POST /admin/backup` · `GET /admin/export` · `POST /admin/import` · `POST /admin/blobs/missing` · `PUT /admin/blobs/{sha}` · `GET /admin/update`, `POST /admin/update/{check,install}` |
| Web | `/` (the Flutter web app and its manifest) |

### 14.3 Jobs & schedules

| Job | Cadence |
|---|---|
| Weather (WU current and forecast, Open-Meteo, NWS alerts, one run) | Every 10 min by default, 5 with a personal weather station; per household, 5 min to 1 hour |
| Google Calendar | Push-triggered + fallback 10 min; channel renewal daily |
| Google Tasks (two-way list sync) | Push-triggered + every 3 min (5 s while catching up); full resync every 24 h |
| ICS feeds | Per source (default 6 h) |
| Photos: every source | 60 min; every 20 s while an album still has photos to fetch |
| Nightly maintenance: backups, off-box copy, weekly test restore, op-log compaction, blob clean-up (§14.4) and pairing-code expiry | 03:30 household time; a failed backup retries with backoff |
| Hub update check (GitHub releases; installs per the household's choice, §15.3) | Hourly |
| HA connection | Persistent with reconnect backoff |

A job never overlaps itself. A run that passes its limit (30 min; photos 3 h,
the nightly work 6 h) is recorded as failed and the job goes back on its
cadence, so one stuck run can't stop it until the Hub restarts.

Chores and routines are expanded on each device from their schedules
(`dueChores` for chores, `isDueOn` for routines), not materialized by a Hub
job. Recipe quotas (Spoonacular's daily points and the recipe providers'
`QuotaBudget` limits) reset lazily by period key when next read, so there is
no scheduled budget-reset job; remembered recipes are kept indefinitely (§13.6).

### 14.4 Media pipeline

- **libvips** (the `vips` command) in the Hub image: fast, streaming and
  low-memory. Reads JPEG, PNG, WebP, HEIC and AVIF (libheif) and GIF. The
  Dockerfile builds it from Debian's source for those alone; Debian's package
  brings 130 MB of libraries for others. Building the image tries each format
  (`tool/image_formats.sh`). A picture in any other format is kept and served
  as it came.
- Per photo:
  - EXIF auto-rotate, stored at 2048 px at most.
  - Variants at a fixed list of edges (64 to 4096 px), fitted or cropped to
    fill (`vips thumbnail --crop attention`).
  - One pre-blurred background.
  - *Planned:* dominant color, blur-hash, perceptual hash.
- Per audio file (*planned*, with the Music box): tags and cover art
  (`ffprobe`), loudness analysis (EBU R128).
- Variants are generated on first request and cached. One gets its final name
  only once it is whole, and the Hub clears unfinished ones at start.
  Prewarming them for screensaver pools is *planned*.
- The Hub downloads four pictures at a time and runs four `vips` processes at a
  time; the rest wait in line. A download holds its slot until it ends or the
  1-minute download timeout aborts it (there is no 5-second yield), so one
  slow site can delay the queue for at most that timeout. One address asked
  for twice at once is one download.
- A picture from the web is kept by every address it came from, so the same
  one at two sites is one file and each address is asked once.
- **Clean-up:** the Hub notes, to the day, when a blob was last opened. One that
  no row points at goes, with its variants, 7 days after that, or 90 days if it
  came from a web address (a recipe seen in search, a removed album's photo);
  asked for again, it is downloaded again. A recipe or a music tile points at its
  picture by address too: a display keeps its own copy and may not ask for
  months. Deleted rows still count, since they can come back, except photos.

### 14.5 Configuration (environment)

| Variable | Default | Purpose |
|---|---|---|
| `DEARTH_DATA_DIR` | `./data` (`/data` in Docker) | Database (SQLite), blobs, backups, logs |
| `DEARTH_DB_URL` | *(unset → SQLite)* | Reserved for *planned* Postgres (`postgres://user:pass@host:5432/dearth`); setting it fails startup until implemented |
| `DEARTH_PUBLIC_URL` | — | Public HTTPS origin of the Hub; needed for OAuth redirects, webhooks and the PWA. Without it Google sign-in uses paste-back. |
| `DEARTH_LAN_URLS` | — | Extra origins for LAN access, e.g. `http://10.0.1.20:8080` |
| `DEARTH_SECRET_KEY` / `_FILE` | — (required) | Master key for secrets at rest (supplied keys are stretched; wrong key fails closed) |
| `DEARTH_ALLOW_UNREADABLE_SECRETS` | off | Explicit emergency override to start/restore even when stored secrets cannot be decrypted with the current key; prefer restoring the original key |
| `DEARTH_PORT` | `8080` | HTTP port (TLS terminates at the reverse proxy) |
| `DEARTH_TRUSTED_PROXIES` | empty | Reverse-proxy peer IPs/CIDRs whose `X-Forwarded-For` / `Forwarded` header names the real client for rate limits and logs only; it does not authenticate requests |
| `DEARTH_PHOTO_DIRS` | — | Colon-separated mounted photo folders |
| `DEARTH_MUSIC_DIRS` | — | Colon-separated mounted music folders |
| `DEARTH_BACKUP_COPY_DIR` | — | A mounted folder off the Hub's disk (NAS) that gets every nightly backup and the blobs (§8.7) |
| `DEARTH_LOG_LEVEL` | `info` | Structured JSON logs |
| `DEARTH_HTTP_PORT` | `8080` | Host port `compose.yml` publishes to the container's `8080` (Docker only; the Hub binary ignores it) |

In Docker, `compose.yml` pins `DEARTH_PORT` to `8080` inside the container and
ignores any `DEARTH_PORT` in `.env`; set `DEARTH_HTTP_PORT` in `.env` to change
the host port. `DEARTH_PORT` only moves the listen port when running the Hub
binary directly.

### 14.6 Deployment

```yaml
# compose.yml (excerpt)
services:
  dearth:
    image: ghcr.io/robertzas/dearth-hub:latest     # multi-arch: amd64, arm64
    restart: unless-stopped
    environment:
      DEARTH_PUBLIC_URL: https://dearth.example.com
      DEARTH_SECRET_KEY_FILE: /run/secrets/dearth_key
      DEARTH_PORT: "8080"      # container listen port; host port is DEARTH_HTTP_PORT
      # DEARTH_DB_URL is reserved for planned Postgres; setting it fails startup.
    volumes:
      - dearth-data:/data
      - /mnt/nas/photos/frame:/photos/nas:ro
      - /mnt/nas/music/kids:/music/kids:ro
    ports: ["${DEARTH_HTTP_PORT:-8080}:8080"]
    secrets: [dearth_key]
    healthcheck: { test: ["CMD", "/app/bin/dearth_hub", "healthcheck"], interval: 30s }
volumes: { dearth-data: {} }
secrets: { dearth_key: { file: ./dearth_key } }
```

The image is built from a multi-stage Dockerfile (`dart build cli` and libvips,
then `debian:trixie-slim` with both; ffmpeg for `ffprobe` is *planned*, with the
Music box) and runs as a non-root user. It is 233 MB unpacked: 104 the web app (35
of them the Toybox's voice), 87 Debian, 27 libvips, 15 the Hub. A reverse proxy (Caddy, Traefik, NGINX) terminates TLS for the HTTPS
domain and must allow WebSocket upgrades on `/api/sync`. Compose pins the
container's listen port to `8080` and publishes `${DEARTH_HTTP_PORT:-8080}` on
the host; a `DEARTH_PORT` in `.env` is ignored under Compose.

### 14.7 Observability & resource budget

- Structured JSON logs. Admin-only `GET /api/admin/metrics` returns a JSON
  object of operational gauges (not Prometheus text): uptime, RSS, database
  size and sequence range, online sessions and device telemetry, job states,
  backup and integration status, libvips/web health and config flags. It
  never exposes secrets.
- Budget on a Raspberry Pi 4-class host: **RSS ≤ 256 MB steady**, idle CPU
  < 2 %, cold start < 2 s.

---

## 15. Kiosk deployment & device management

### 15.1 Phase 1: the kitchen frame under FreeKiosk "External App" mode

FreeKiosk is **Device Owner** and the HOME launcher, in External App mode
locked to Dearth. `tool/deploy_frame.sh` (§15.2) sets all of the below up,
including after a factory reset.

1. Build `apps/dearth_app` release APK for **armeabi-v7a**, signed with the
   Dearth release key.
2. `adb install` it, then pair the device with the Hub (QR flow).
3. Reconfigure FreeKiosk to **External App mode** targeting Dearth's
   package id. Keep auto-relaunch on exit or crash, the PIN-protected magic-corner
   settings gesture, and boot autostart.
4. Disable FreeKiosk's screensaver; keep its REST API on, bound to
   localhost, with the key handed to Dearth during provisioning.
5. Dearth hides the system bars on wall displays (immersive) and follows
   the accelerometer (`fullSensor`), whatever Android's auto-rotate switch
   says.
6. Disable the ROM's vendor apps (`deploy_frame.sh` keeps the list).
   **Never disable `com.waophoto.fota`**: every app crash-loops without it.
7. Verify with Dearth's own remote screenshot (FR-ADM-02) and the Admin →
   Devices health view.

**Toddler consideration:** the magic corner is an invisible 48 dp button
8 dp from the bottom-right corner; 5 taps on it within 2 s open a PIN
prompt. Repeated toddler taps can surface that prompt but never get past
it. Dearth keeps the bottom-right corner free of controls
(`kKioskCornerClearance`); FreeKiosk's tap-anywhere mode is not used,
because any 5 quick taps in Dearth would trigger it. FreeKiosk needs the
"display over other apps" app-op for the corner to exist at all: Device
Owner does not grant it on the JT215M ROM.

### 15.2 Provisioning script

`tool/deploy_frame.sh <ip | USB serial> [--check] [--build | --apk FILE] [--join HUB
CODE] [--no-kiosk] [--reboot]` (`--help` lists everything it sets). `--no-kiosk`
skips FreeKiosk and makes Dearth the Home app instead (§15.5). It installs or
upgrades FreeKiosk (pinned, SHA-256 checked) and the Dearth APK for the
device's ABI, makes FreeKiosk Device Owner and HOME, writes the External
App config, hands Dearth FreeKiosk's REST key (§13.9), sets up the
keyboard (HeliBoard, pinned) and the ROM's quirks, and can pair Dearth
with a Hub. Every step reads the device first and changes only what
differs; `--check` reports without changing anything.

### 15.3 App updates

Releases come from GitHub (FR-ADM-04): the newest 20 releases (drafts and
pre-releases skipped), the asset
`dearth-<version>-android-<abi>.apk` for the ABI of the installed APK,
checked against the SHA-256 GitHub publishes for it. Releases are
semantic versions `<major>.<minor>.<CI run number>` (major and minor from
the app's pubspec; the Android versionCode's build part is the run
number), and a release is newer when its version is higher. Releases from
before 2026-10-10 (`0.1.0-build.<n>`) read as `0.1.<n>`. Builds made
anywhere else (`0.1.0-local.<sha>` from `deploy_frame.sh --build`,
`0.1.0-dev` without a version, perf-gate profile builds) are not release
versions: they never update by themselves, and a grown-up's Install
replaces them. Every build a display
runs (CI releases, local release and profile builds) is signed with the
one release key (wiki → Building from source → Android signing), so each installs over the
others.

| Device | How updates install |
|---|---|
| With the ROM's network ADB open (the JT215M: adbd on 5555 with no authorization, as root on the stock ROM or the shell user on LineageOS) | **Silently.** Dearth isn't Device Owner, and lock task allows only FreeKiosk and Dearth, so Android's installer screen can't appear. Dearth connects to its own adbd on 127.0.0.1:5555 (`LocalAdb`) and runs `pm install -r -S <size>` in the foreground through adbd's `exec:` service, streaming the APK to its input (adbd as the shell user can't read the app's files): adbd ends everything its shell started when the shell ends (`nohup` and `setsid` included), and pm stops the app to replace it, so the new version starts itself from `MY_PACKAGE_REPLACED` (it may start an activity from the background where FreeKiosk's setup lets it draw over other apps; without FreeKiosk, Android restarts it because it is the Home app, §15.5). A build that fails to install (pm's refusal, or the old version still running 5 min later) is shown in Settings and never retried by itself. Per display (Settings → Updates, grown-up): **When I tap** (default), **Nightly** (the household's night hours, or 2–5 am without a night schedule) or **When idle** (the photo frame, the night clock or the screen off). Never while the display is in use or a kitchen timer is running or ringing. |
| Other Android devices (phones, tablets) | A grown-up taps Install: a `PackageInstaller` session, and Android shows its confirm screen (the first time, Android asks to allow Dearth to install apps). |
| Developer path | `tool/deploy_frame.sh` installs the latest release, `--apk` a given one, `--build` a local build (keeping the installed build number, so it installs over a newer release). |
| Dearth as Device Owner/launcher (M5, optional) | Silent `PackageInstaller` sessions without ADB, with staged rollout (one frame first) and automatic rollback if the new version fails to report healthy within 10 min. |
| iPhone | The PWA updates on reload. |
| The Hub (Docker, `compose.yml`) | The Hub knows its version (`DEARTH_VERSION`, set in the image) and checks GitHub hourly (`HubUpdateJob`). Settings → Updates on an admin device shows it; a grown-up taps **Update the Hub**, or the household picks **Nightly** (3–5 am household time) or **Right away** (setting `hub.updates`). A process can't replace itself, so the Hub asks the Watchtower beside it (`nickfedor/watchtower`, the maintained fork; only its token-protected `POST /v1/update` is on, it never polls by itself, and `--label-enable` limits it to the Hub's container), which pulls the image's tag and recreates the container with the same settings and volume. CI moves `latest` before it publishes the release, so the image found is the release seen. A Hub still answering on the old version 15 minutes later, or restarted on it, marks that release failed and doesn't try it again by itself. A Hub without the updater (an older `compose.yml`, the archives, the Hub built into the app) only reports new releases. |

**What a release has passed.** CI publishes a release only after the gate,
E2E and the web perf check (§12.9) pass, so every display is offered the
newest release, whether it installs by itself or a grown-up taps Install.
The frame perf gate needs the frame and a person to start it, so it no
longer gates releases (2026-12-14: the frame left the developer's desk; it
used to mark releases `Frame-tested:`, and displays that install by
themselves took only those).

### 15.4 Watchdog & recovery

- FreeKiosk relaunches Dearth on crash. Dearth restores the last screen and
  mode within 3 s.
- Uncaught errors in a feature show a calm "This part hiccuped 🙈" card,
  never a red error screen. The card deliberately has no retry button (the
  next navigation or sync change mounts the failed part afresh). Errors are
  kept in a small ring buffer and sent to the Hub with device telemetry
  (FR-ADM-03).
- *Planned:* an optional nightly maintenance window (03:45) would restart
  the app (FreeKiosk `restart-ui`, or app self-restart) for long-uptime
  hygiene; it is not implemented yet.
- `tool/deploy_frame.sh` is the factory-reset-safe recovery path: it
  rebuilds the FreeKiosk Device Owner + lock-task setup, including the
  device-owner removal steps when a fresh start is needed.

### 15.5 Other devices

| Device | Kiosk approach |
|---|---|
| Kid-room and entry tablets | FreeKiosk External App mode (same script), or Android screen pinning on tablets with Play Services |
| Displays without FreeKiosk (a ROM you control, e.g. LineageOS on the JT215M) | **Dearth is the Home app** (`deploy_frame.sh --no-kiosk`, or Android's Default apps → Home app; the manifest offers HOME). Android starts it on boot and again after a crash or a silent update (§15.3): Relaunch's own background start is refused on Android 10+ without lock task or "display over other apps". No lock task and no magic corner; Settings → Screen & sound → Android settings (grown-up PIN) is the way out. |
| Phones | Normal app (Android) or PWA (iPhone). No kiosk. |

The provisioning script detects ABI and installs the matching APK
(`armeabi-v7a` or `arm64-v8a`).

### 15.6 Future: Dearth as its own launcher ★ `[M5]`

Dearth can become the HOME app and Device Owner itself, replacing FreeKiosk.
This would add:
- silent OTA updates;
- `lockNow()` screen-off and wake scheduling;
- scheduled reboots;
- the lock-task allowlist (e.g. Spotify);
- no dependency on FreeKiosk's beta releases.

Revisit after v1 based on how well FreeKiosk works in practice.

---

## 16. Quality & engineering practices

### 16.1 Testing strategy

| Layer | What | Tooling | Bar |
|---|---|---|---|
| Core logic (unit) | HLC/LWW merge, recurrence (incl. DST and exceptions), quick-add, schedule materialization, ingredient parsing, unit conversion, consolidation, reuse scoring, solar math, weather merge, ledger balances | `package:test` | Every rule has a test; coverage isn't measured |
| App logic (unit) | Riverpod providers, repositories, display-mode state machine, idle engine, grown-up/kiosk gesture recognizers, sync client (against an in-process Hub) | `flutter_test` | Every rule has a test |
| Sync convergence | Random op streams × 3 nodes × reordering, duplicates, clock skew; the full device ↔ Hub path × partitions, lost acks, rejections, wipes | Property-based tests (seeded generators) | Every CI run: 260 store seeds and 40 whole-path seeds (4 devices, 160 steps each); invariants in §8.4.8 |
| Provider adapters | Every adapter against **recorded fixtures**, including error, quota and 410/412 cases | Fake HTTP client | Runs offline in CI |
| Hub | Route handlers, ACLs, pairing, snapshot, backups/restore drill | `package:test` + in-memory SQLite | Every CI run. |
| Widgets | `dearth_ui` components, key screens, and every Toybox game at four screen sizes | `flutter_test`. Goldens (`alchemist`) are *planned* | Every CI run |
| **Web E2E (primary end-to-end suite)** | **Every user journey** in §10 on the Flutter **web build**, served by a real Hub started with a fresh data dir and **fake providers** (deterministic weather, recipes, calendars, photos). Viewport projects: Wall-L 1920×1080, Wall-P 1080×1920, Tablet 1280×800, Phone 390×844. Includes **multi-device sync** tests (two browser contexts paired to one Hub), offline/reconnect, grown-up PIN, kiosk gesture, toddler lock, screensaver timing, and visual snapshots of key screens. | **Playwright** (`e2e/`), selectors are semantics identifiers (§16.3) | Required on every PR; release blocker |
| Native smoke | What web E2E cannot reach: Android platform channels (FreeKiosk bridge, light sensor, brightness, wake lock), native SQLite on armv7, audio, YouTube platform view, FreeKiosk External App behavior | *Planned* (`integration_test`/`patrol`): by hand on a display until then | — |
| Performance | §12.9: the web perf check against the previous release on every push; the scenarios on the frame when it is at hand | `tool/web_perf.sh` (CI), `tool/perf_gate.sh` | Web check: release blocker |
| Toddler monkey | 30-minute random-tap/drag fuzz on kid surfaces and Home with toddler lock on/off | *Planned* (`patrol`) | 0 destructive actions, 0 exits from locked surfaces, 0 crashes |
| Accessibility | Contrast, labels, tap targets | Contrast tests on the color tokens (`dearth_ui`) + manual audit | AA for Light/Evening |

### 16.2 CI/CD (GitHub Actions)

`.github/workflows/build.yml` runs on every push to `main` (a newer push
cancels older runs): codegen check, analyze, every unit and widget suite,
the Playwright suite in shards, and builds for Android (armeabi-v7a and
arm64), web, Linux, Windows, macOS, iOS (no codesign) and the multi-arch
Hub image (`ghcr.io`). A green run publishes a GitHub release
`v<major>.<minor>.<run>`, which displays and the Hub update from (§15.3).
A push that changes only documentation (Markdown anywhere, `docs/`,
`skills/`) starts no build and publishes nothing, so no display downloads and
restarts for it; a lightweight docs check still runs `tool/start.py --check` and
the LFS guard. Nothing the build or a test reads may live there.
The frame perf gate (§12.9) can't run in CI; the web perf check
(`tool/web_perf.sh`) runs there instead. `docs/development.md` → Testing has
the commands that reproduce each job.

### 16.3 Conventions

`AGENTS.md` holds the working rules (golden rules, style, testing). The
ones this spec relies on:

- FR IDs appear in test names (`FR-CAL-12: quick add parses "…"`), in
  both Dart tests and Playwright specs.
- **Test identifiers:** every interactive or asserted widget on a user
  journey carries a stable `Semantics(identifier: 'area.thing')` (helper
  `tid()`), which the web renders as the `flt-semantics-identifier`
  attribute Playwright selects on. The app forces the semantics tree on
  with `?e2e=1` (or `--dart-define=DEARTH_E2E=true`). Renaming one is a
  breaking change for `e2e/`.
- **Why web E2E is the primary suite:** Flutter renders the same widgets and
  runs the same Dart on web and native, so journeys verified in Chromium hold
  on Android/iOS/desktop. Web can't verify platform channels, armv7 native
  libraries, or Impeller-GLES performance; those stay covered by the native
  smoke test and the perf gate.
- Changing specified behavior means updating this SPEC in the same commit.
- Dependencies: each new package needs a reason, armv7 verification if
  it's native, and a compatible license. Prefer first-party (Dart/Flutter
  team) packages.

### 16.4 Definition of done (per feature)

- FRs implemented and tested.
- CI's web perf check passes; on a T1 display too, when one is at hand.
- Works offline (or degrades as specified); sync conflicts considered.
- Kid-surface safety reviewed if any child can reach it.
- Empty, loading and error states designed. Accessibility labels in place.
- Docs updated (user guide + SPEC).

### 16.5 License

**AGPL-3.0** (`LICENSE`). Third-party assets: OFL fonts (Noto emoji
included), CC0 sounds and assets, MIT Fluent Emoji when they land. A
licenses screen is generated.

---

## 17. Roadmap & milestones

Each milestone ends in a usable product on the real frame. **v1.0 (the
"switch the frame" release) = M1 + M2 + M3.**

### M0: Foundations
Repo scaffold (pub workspace), CI, `AGENTS.md`, `dearth_ui` token
foundation, **Playwright E2E harness** (test Hub with fake providers,
viewport projects, semantics-identifier selectors). Done.

### M1: Wall-ready core
Hub (pairing, sync, blobs, jobs, admin basics, backups) · app shell, design
system, navigation for all display classes · Home (core widgets) ·
**Calendar** (Google two-way + ICS + local; all views except People and
Kid timeline; quick add; editor; countdowns; up next) · **Weather** (WU +
Open-Meteo + NWS; widget + screen) · **Photos & screensaver** (Amazon
shared album + NAS folder; curation grid; pairing and pre-blur) · display
modes + auto-brightness + FreeKiosk bridge · grown-up mode · Android
companion basics + PWA shell · Admin → Devices, screenshots, logs.

### M2: Meals & household
Recipe providers (TheMealDB, Spoonacular, URL import, family box) ·
discovery feeds · recipe detail + scaling · cook mode + timers · planner ·
consolidated shopping list + phone store mode · plan-aware recommendations
· ingredient KB · kitchen timers · lists/templates · doodle notes · bin day
· morning briefing · Edit Home · People calendar view · weather on events ·
birthdays and holidays · Web Push · web admin for content · drag-to-move
events · on-display reminders · optional shared "Family" Google calendar ·
photo collections · photos sent from phones · share targets · clock faces ·
Wi-Fi QR widget · app updates from GitHub releases (§15.3).

### M3: Kids & play
Kid stages · chores + library · routines + run mode + visual timers ·
First–Then and choice boards · sticker book, reward jar, star economy,
family goal, kindness hearts, garden · potty chart · celebrations catalog
· buddy · feelings check-in · **Toybox launch set** (10 games) with
adaptive difficulty and parent controls · **Music box** (files, YouTube,
Spotify) · kid timeline view · What to wear · **Immich** and **Google
Photos Picker** · kid art in the screensaver · voice notes · remote device control from the
companion · perf and polish pass →
**v1.0 release; switch the frame from the old webapp.**

### M4: Smart home & multi-room (v1.1)
Home Assistant (tiles, doorbell pop-up, presence wake, who's home, events
both ways, TTS, actionable notifications, to-do mirror) · Amazon Music via
HA · **Kid room** role (OK-to-wake, night light, sleep sounds) · **Entry**
role · announcements · Toybox expansion set · skills progress · air quality
· guest/babysitter mode · pet care log · leave-by times · dance-party scene ·
kid-room music (lullabies, sleep sounds).

### M5: Extensions (v1.2+)
AI provider (if approved) · CalDAV/iCloud + Microsoft 365 · share links ·
Hub-on-device (Solo mode's built-in Hub, open to the LAN) · Dearth as Device Owner launcher + silent OTA ·
passkeys · i18n · ntfy · Mealie/Tandoor · voice via HA Assist.

---

## 18. Risks & mitigations

| Risk | Likelihood / impact | Mitigation |
|---|---|---|
| Impeller-GLES on PowerVR GE8300 underperforms or renders incorrectly | Med / High | It does underperform on fills (§12.2): tiered effects, app-side fixes, the perf gate on every Flutter upgrade, upstream reports |
| Flutter/Dart drops 32-bit ARM | Low–Med / High | Pin display builds; monitor release notes; frames keep working on the pinned version; future hardware is arm64 |
| Amazon changes the anonymous share endpoints | Med / Med | Cache-forever pipeline; multiple derivative paths; health badge; Immich/folder alternatives; no credentials means no account lockouts |
| Google OAuth "Testing" status expires tokens after 7 days | High if missed / Med | Setup docs + Hub health check warn on Testing status; reconnect flow |
| WU API key limits or policy changes | Low / Low | Keyless sources always on; ~340 calls/day vs a 1,500 limit |
| YouTube embeds: ads, embed-blocked videos, player changes | High / Low–Med | Own files as the primary toddler source; embed checks on tile creation; overlay to block link-outs |
| Spotify dev-mode limits or Premium requirement | Med / Low | Family allowlist; tiles show the requirement; other sources unaffected |
| Alexa Media Player (unofficial) breaks | Med / Low | Isolated to Amazon Music tiles; generic HA script tiles as a workaround |
| Low-memory killer on a 2 GB `low_ram` device | Med / High | Memory budgets, keep-alive limits, pressure handling, soak tests, FreeKiosk auto-relaunch + state restore |
| FreeKiosk beta regressions | Med / Med | Pin a known-good version; provisioning script; M5 own-launcher option |
| Sync bugs (lost or duplicated data) | Low–Med / High | Property-based convergence tests, append-only ledgers, deterministic IDs, op log retention, nightly backups |
| Hub exposed on the internet | Med / High | Put an authenticating reverse proxy/portal in front of the Hub (the Hub itself is password-only: no built-in 2FA/SSO); token/password auth everywhere, rate limits, minimal public endpoints (OAuth callback, webhooks with secrets), security headers |
| Recipe provider ToS (caching, attribution) | Low / Med | Respect per-provider caching rules; attribution on every recipe; family box copies only what's needed for planning; URL import is for personal use |
| Scope creep vs quality bar | High / High | Milestone discipline; v1 = M1–M3; DoD includes perf and goldens; ★ items are optional |

---

## 19. Open questions

Answered ones are gone (package id `app.dearth`, AGPL-3.0, both
orientations followed by the accelerometer, Google calendars and the
shared Family calendar, Amazon shared links, recipe keys).

1. **Screen size:** the frame reports model JT215M (usually a 21.5" panel),
   but it's described as 27". Which is it? This drives the default
   `uiScale`.
2. **Family details for personalization:** the daughter's favorite themes
   (animals? dinosaurs? space?) for stickers, buddy and coloring packs;
   dietary restrictions or allergies.
3. **Spotify Premium?** (Required for playback control.) Is **Alexa Media
   Player** already installed in HA? (Music box, deferred.)
4. **Hub domain & LAN:** do LAN devices resolve the HTTPS domain to the
   LAN IP (split-horizon DNS), or should displays use the LAN IP directly?
5. **Toddler-room and entry hardware:** which tablets? Their tier and ABI
   affect testing.
6. **Grandparents:** should they get anything (read-only calendar link,
   sending photos to the frame, cheering on chores)?

---

## 20. Appendices

### Appendix A: JT215M raw facts (2026-10-02)

```
model JT215M-H01 · brand Allwinner/joyhong · hardware sun50iw10p1 · platform ceres
Android 10 (SDK 29) · patch 2020-11-05 · test-keys · ro.secure=0 · debuggable
ABI armeabi-v7a, armeabi (32-bit only; zygote32) · kernel 4.9.170 armv8l
CPU 4× Cortex-A53 (0xd03) max 1.512 GHz schedutil
RAM 2,017,644 kB; ~1.03 GB free with FreeKiosk running · ro.config.low_ram=true
dalvik heapgrowthlimit 128m / heapsize 256m
GPU PowerVR Rogue GE8300, OpenGL ES 3.2 build 1.11@5516664; Vulkan 1.0.3 (vulkan.ceres.so)
Display 1080×1920 (native portrait) @ 56.0 Hz · density 230, override 173
Sensors: accelerometer (Mi3da), light (pt3r850) · cameras: 0 · TTS engines: none
WebView com.android.webview 124.0.6367.219 · Google Play Services: absent
Storage /data 26 GB (24 GB free)
FreeKiosk 2.0.0-beta.4 (Device Owner, HOME) · com.freekiosk PSS ≈ 318 MB (WebView mode)
Flutter 3.47.2 engine: Impeller detects PowerVR Rogue → "Known bad Vulkan driver… falling back to OpenGLES"
```

### Appendix B: Toybox game catalog (ages 2–5)

Difficulty ladders advance automatically (FR-TOY-04). Ages are starting
points, not limits.

| Game | Ages | Skills | How it plays | Difficulty ladder | Milestone |
|---|---|---|---|---|---|
| Paint Studio | 2+ | Creativity, fine motor | Brushes, crayon, spray, rainbow, stamps, backgrounds, undo. Her last six paintings are kept, stroke by stroke; the next time they hang beside a fresh sheet, newest first, and a tap takes one down to go on with (undo stops at how it was). A crayon or a tool picked instead is a fresh sheet | Tools unlock: stamps → layers → symmetry mode | M3 |
| Magic Coloring | 2+ | Colors, fine motor | Tap-to-fill line art, four or five pictures a level. A finished picture is a win; one she starts and leaves is a miss, so the pictures get simpler again after three | 4 big regions → 30 small regions | M3 |
| Bubble Pop | 2+ | Cause and effect, counting | Pop bubbles (on the finger going down, several fingers at once), finger-trail fireworks; every pop counted aloud | Bubbles slow → faster; color-call "pop the blue ones!", never the same color twice running: another color says its own ("Red!") and bounces away, and after two of those the ones she's after wear a gold ring | M3 |
| Animal Farm | 2+ | Vocabulary, listening | Tap animal → its real sound, then its name said; "Where's the cow?", or "Who says this?" and the sound; "Yes! The cow says moo!" | Free play with six → asked by name among three → asked by sound among six | M3 |
| Shape Sorter | 2+ | Shapes, spatial | Drag shapes into holes; any of the eight shapes at every level, other ones than the round before | 2 shapes → 3 → 4 (circle and oval, square and diamond never on one board) → 6 → 8, rotated holes | M3 |
| Jigsaw | 2+ | Spatial reasoning | Drag pieces (family photos or the art pack, each picture once before any comes again), snaps when close; two tries or 15 s without a piece going in light the spot for the piece she holds | 2 → 4 → 6 → 9 → 12 → 16 → 24 pieces | M3 |
| Memory Match | 2.5+ | Working memory | Flip pairs: animals, and every other board the family's faces (Settings → People) when there is one for each pair | 2 → 12 pairs | M3 |
| Feed the Monster | 2.5+ | Classification | Monster eats only one color/shape/category, and says so ("I only eat red food!"); names what it eats and what it won't ("Banana. No, thank you!", then its rule again); always two foods or more to find | 1 attribute → 2 attributes ("red AND round") | M3 |
| Counting Garden | 3+ | Number sense | Tap to count flowers (each says its number); "how many flowers?"; "Three flowers!"; after a wrong answer the garden counts with her and asks again | 1–3 → 1–5 → 1–10 → subitizing flashes of 1–6 → 11–15, a full ten-frame and some more (counted together from "ten") | M3 |
| Xylophone & Drums | 2+ | Music, rhythm | "Let's make music!"; low-latency pentatonic bars, drums; two songs to follow as the bars light up (Mary Had a Little Lamb, Old MacDonald); the parrot's "echo me": a slip plays the tune again, two light the next bar | Free play and songs → echo two neighboring bars → three notes on three → five on five | M3 |
| Patterns | 3+ | Logic | What comes next? The row is read aloud, each picture hopping at its name ("apple, banana, apple, banana…"; a tower by its height), and again after a slip. Never the same pictures twice running | AB → AAB → ABC → one missing from the middle → growing towers | M4 |
| Odd One Out | 3+ | Categorization | Tap the one that doesn't belong. Only one answer is right: a row where another picture is the only one of its kind (three fruits and a tomato, when the banana is the odd color) is never dealt. After a slip, the three that go together hop | Color → shape → category → function | M4 |
| Shadow Match | 2.5+ | Visual discrimination | Drag object to its silhouette | 2 → 6 options, similar shapes → 4 turned shadows (the picture turns to fit as it goes in) | M4 |
| Small to Big | 2.5+ | Seriation | Line up small → big; from level 3 every other round goes big → small | 3 → 6 items | M4 |
| Finger Mazes | 3+ | Planning, motor | Guide buddy home with a finger, from another corner each time to the opposite one, picking up 2–3 treats on the way, counted aloud | Wide paths (4 × 3) → branches → dead ends (7 × 5); on an upright screen the maze stands on its short side (3 × 4 … 5 × 7) | M4 |
| What Happens Next | 3.5+ | Narrative, cause/effect | Put 3–5 pictures in order (seed → sprout → flower); each one named as it goes in, the finished story told. Never the same story twice running | 3 → 5 cards | M4 |
| Letter & Name Tracing | 3+ | Pre-writing, writing letters | "Start at the green dot, and follow the arrows!"; trace with arrows, the ink following her finger only along the path; each letter named as it comes up and sounded out when done. A visit deals every glyph of its level before any comes round again (never one twice in a row), so she meets the whole alphabet, not a few favorites; **trace her own name**, a letter at a time | Lines and curves → capitals of straight lines → every capital → every small letter → every letter, capital or small, with her own name first and every fourth round | M4 |
| Number Tracing | 3+ | Numerals, numbers to twenty | The voice names the number; once traced, that many things pop up as the voice counts them. Past nine both digits are traced, left to right, and the count shows ten and some more: a whole ten-frame fills at once ("Ten.") and the rest are counted on into a second ("Eleven. Twelve.") | 1–5 → 0–9 → 10–15 → 11–20 | M4 |
| Letter Sounds | 3+ | Phonics | "Tap a letter, and hear its sound!"; tap letter → sound + picture word | Hear → find the letter (first between two that look nothing alike) → first-sound game | M4 |
| Rhyme Time | 4+ | Phonological awareness | The choices are named, each hopping at its word, then "Cat. What rhymes with cat?"; a wrong one says its word and the question comes again | 2 → 4 choices | M4 |
| Picture Sudoku | 4+ | Logic | 4×4 grid with pictures: fruit, animals or vehicles, a different set each round. After a slip, the square that already has that picture lights up | 1 blank → 6 blanks | M4 |
| Spot the Difference | 4+ | Attention | Find 3–7 differences | Big → subtle (smaller, moved, or turned around: only pictures with a clear left and right) | M4 |
| I Spy | 3+ | Vocabulary, attention | "I spy something yellow" in one of Story Time's painted scenes, never one that has that color or shape itself; some things stand half behind a bush, a rock or a snowdrift. Found, it comes out and the voice says why ("The banana is yellow!") | Colors (6 things → 8) → shapes (7 → 8) → letters (8) | M4 |
| Who's That? | 2+ | Family recognition | The family's **own faces** in big circles (photos picked from the family library in Settings → People and fitted to a circle, FR-SET-03; they show as each person's avatar everywhere). The voice asks for one by the family word their name or nickname is ("Where's Grandma?", Mommy, Daddy, Nana, Papa…), the child by "Where are you?", a dog or cat as "the doggy"/"the kitty"; faces the voice can't name are there to tell apart. The right face hops ("Yes! You found them!", "That's you!"); a wrong one wiggles and sits back; a wrong one the voice can name says who it is ("That's Daddy!"), and after a find every face still answers; two slips light the right one; a long pause asks again. Shown once two people have faces and one can be asked for | 2 → 4 → 6 faces (as many as have photos) | M4 |
| Build-a-Creature | 2.5+ | Creativity, language | Mix body parts; it dances and says its silly name. Her last one is there again next time | More parts and colors | M4 |
| Music Sequencer | 4+ | Patterns, rhythm, music | A row per animal (dog, cat, frog, chicken), a column per step; a playhead loops across (330 ms a step) and every lit square makes its animal's short call (one call each, cut from the farm's CC0 recordings) while the animal hops. A plain beat plays from the start; she lights and darkens squares (a lit one calls at once), taps an animal to hear it, and rolls the dice for a new pattern. Her last pattern plays next time (a longer loop repeats it). Free play | 4 steps × dog and cat → 8 steps (two lines of four, one under the other, where eight across are too small to hit: an upright phone) → + frog → + chicken | M4 |
| Weather Dress-Up | 2.5+ | Reasoning, self-care | Dress a paper-doll buddy for **today's real forecast**: the sky takes the day's look and the voice says it ("It's snowy today! What should Buddy wear?"; the kind of day by What to wear's rules, FR-WX-07, through the same `wearInputs`); one part at a time from up to three things, one that suits the day and the others the opposite kind of day's. A pick that suits goes on the buddy and is named ("Boots!"); one that doesn't wiggles, says its name and fades; two slips light one that suits. "Ready to go outside!" Only the first round is today: the next ones pretend another day ("Let's pretend it's rainy!"), as often one for a T-shirt as one for a coat, and so does every round without a forecast. Each round another buddy: skin, hair and how it's worn | the top → the top and the shoes → the whole outfit (top, legs, feet and one more thing: a sun hat, sunglasses, an umbrella, mittens or a scarf) | M4 |
| Freeze Dance | 2+ | Movement, self-regulation | A buddy from Build-a-Creature (her own, once she has made one) dances to a loop the app plays (one of three pentatonic xylophone tunes, slow, middling and quick, over kick, snare and hat; never the same twice running until the animals bring their own, and the buddy keeps its time); the music stops dead, the voice says "Freeze!" and the buddy holds its pose in a block of ice until "Dance!". "Great dancing!" ends the song. The screen can't see her, so it's free play (levels unlock with visits); tapping the buddy makes it twirl | four long dances and three-second freezes → five dances and pauses of uneven length (listen!) → each dance an animal's, the buddy turned into it and moving its way: "Dance like a frog!", hop like a bunny, wiggle like a snake, stomp like an elephant, flap like a bird, swim like a fish | M4 |
| Breathing Buddy | 3+ | Calm-down | "Tap the balloon, and let's breathe!"; it inflates and deflates; "smell the flower, blow the candle" | 3 → 5 breaths | M4 |
| Story Time | 2+ | Language, listening, print awareness | A shelf of picture books; she picks one by its cover and the voice says the title and reads it **a page at a time** (bundled narration, pre-generated offline; the owner chose narration over family recordings, 2026-10-07). Each page is a painted scene (day, sunset, night, rain, beach, under the sea, space, snow, a party) of things she can tap to hear their names, with the sentence printed big underneath and lit while it's read. Arrows turn the pages; the first page's back and the last page's next lead to the shelf; "The end!", quietly (free play, no cheer) | four-page board books → six pages, a little plot → eight pages, a journey (three books each; the shelf holds every book unlocked, the newest first) | M4 |
| Dot-to-Dot | 3+ | Number order, numerals, alphabet order | Join the dots in order (tap them or draw through them) to reveal one of 15 code-drawn pictures, which fills in and comes alive; each dot says its number or letter, a wrong one says which to find, and after two slips or a long pause a golden ring shows it. The paper is the whole screen under the prompt, and the picture as big as it allows | 1→5 → 1→10 → 1→15 → 1→20 → A→M → A→Z (a phone stops at M) | M4 |
| Big & Little Letters | 3.5+ | Letter recognition: capitals and small letters | Little letters find their big letters; the voice names each pair | 3 look-alike pairs (c C, o O, s S) → 5 pairs that look different (a A, g G) → b, d, p and q → 5 from the whole alphabet, with two of b, d, p and q that mirror each other | M4 |
| Frog Hop | 3.5+ | Number line, one more and one less, first adding | A frog hops along numbered lily pads: "Hop to 6!", "One more than 4!", "3 and 2 more!" as hops the voice counts ("One. Two. Five.") | 0–5 → 0–10 → one more / one less → adding as hops → 10–20 | M4 |
| Word Builder | 4.5+ | Phonics: blending and spelling | A movable alphabet: the picture's word (cat, sun, bed; 22 short words, 12 of four letters) as slots, small-letter tiles in the Montessori colors below. The voice says the word and asks for the missing sound; every tile says its sound when touched, and goes into the glowing slot (tap or drag), left to right. Extra tiles never sound like a letter in the word (no b against p, no e against i) or spell another picture. Once whole, each letter hops as its sound is said, the letters slide together, and the voice says the word | Missing first letter (3 tiles) → missing last or middle (a vowel among vowels) → all three (+1 tile) → four-letter words with blends, frog, drum (+1 tile) | M4 |
| Hear the Sound | 3+ | Phonics, listening | A parrot asks "Which letter says sss?" — the sound alone, no word — and says the sound again when tapped; she taps the small letter that makes it. A wrong letter says its own sound (the slip is a comparison she hears); two slips light the answer. The right one hops, shows its picture and says "S. Suh, suh, sun." | easy sounds (a, m, s, p, t; 2 letters) → more sounds (3) → a sound beside the one it's mixed up with (b/p, d/t, k/g, f/v, m/n) → digraph sounds (sh, ch, th) with their letters together on one tile, beside the lone first letter, and those pairs again now and then | M4 |
| Sight Words | 4+ | Early reading, whole words | Street signs along a road, each with a word in the Toybox's print (the commonest early-book words, Dolch pre-primer and primer); the voice says "Find the word go.", she taps the sign, and a little bus drives along and stops under it while the word is read, and once more as it hops. A wrong sign reads itself out (a slip is still reading) and wiggles; two slips light the answer | 2-letter (a, I, go, no; 3 signs, each starting with a different letter) → 3-letter (the, and, can; 4) → 4-letter (here, with, look; 4, one starting like the answer) → two-word labels (the bus; 4, sharing a word) | M4 |
| Banana Balance | 3+ | Comparing quantities, more and fewer, making equal | A see-saw with a monkey on the middle and a pile of bananas (later a number card) on each plate; "Which side has more?" (or fewer). She taps a side: the heavier one goes down, the monkey hops and the voice says "Five is more than three." A wrong side wiggles and says its number; the other plate then glows. At the top she makes them the same: a tap on the basket puts a banana on her plate as the voice counts it and the plank comes up a little, until it rests level ("It balances!"); one too many tips it the other way, and a tap on her plate takes it off (one is fine) | piles of 1–5 at least two apart → piles of 1–10, some one apart, more or fewer mixed from here on → a pile against a numeral → two numerals → "Put on bananas until it balances!": two to five short of a pile or a numeral, 3–9 | M4 |
| Who Has More? | 3.5+ | Comparing numerals, more and fewer, number order | Double-decker buses pull in one by one, each with its route number on a roof sign, and the voice names each number as its bus stops; then "Which bus has more kids?" (or fewer). The windows stay empty until she answers: the right bus honks and hops, the kids pop into every bus's windows, ten to a deck (13 is a full deck and three more), and the voice says "Seven. That bus has more kids!" A wrong bus wiggles and says its number, the kids show so she can see who has more, and the right bus glows; a long pause asks again and shows them | two buses, 0–9, at least two apart → 0–20 with a teen → three buses, more or fewer, mixed → three to line up at the stop, fewest first | M4 |
| Name Zoo | 3.5+ | Reading first names, letter names | Animals queue at the zoo gate; the one at the front holds up an empty name card in a speech bubble. The voice asks ("Find your name!", "Find the name I spell.") and spells the name with letter-name clips (the names are the household's own, which no bundled clip can say). She taps the card: the name fills the bubble, the animal hops, says "Thank you!" and walks in. A wrong card fades and wiggles, the bubble shows the first letter and the name is spelled again; two slips light the card | her own name among three cards (the others start with other letters), every third time someone else's beside hers → a family name (people and pets, nicknames first; buddies fill a small family) among four → a name of up to five letters built from tiles into slots that show it faintly, each tile saying its letter (+2 tiles, no b/d or p/q look-alikes) | M4 |
| Tallies | 3.5+ | Keeping count, counting on, tally marks | Bunnies hop up to a chalkboard one at a time and wait; she taps the board (or the bunny) and a chalk line draws itself while the voice says the count, and the bunny hops off; the fifth line crosses the four. A tap with no bunny makes no mark (one bunny, one mark) and the board shakes; while the last one is still hopping off it is only early, and does nothing. When the last bunny has gone the marks light up as the voice counts them back (by the bundle once she counts on) and says "Seven bunnies!". A long wait: the board glows and the voice says to tap it | 1–5 bunnies, counted back one by one → five already on the board ("Five bunnies already! Let's count on."), 1–5 more → a finished tally of 2–10 and three numerals one or two apart; a wrong one has the voice count the marks with her, two slips light the answer → counting on from five or reading, by chance, to 11–15 | M4 |
| Hundred Square | 4+ | Counting past 20, place value | Number squares in rows of ten in the Toybox's digits (two fives a ten on an upright phone; a phone shows fifty of the hundred, the number in any row of them), a ladybug at the corner. The voice asks "Find the number fifty-four."; the right square brings the ladybug flying to it and lights its whole row (the fifties) as the number is said. A wrong square wiggles and says its own number (45 for 54: the reversed twins are the decoys); two slips light the right row, three the square | the first row (1–10) → the first two rows (1–20) → three (1–30) → five rows (1–50) → anywhere up to 100, mostly past twenty (from thirty on) → a dozen squares blank (six on a phone) and the asked number one of them: "It's hiding! Where does it go?" (its row neighbors stay), a blank she tries shows what it hid | M4 |
| Cookie Count | 3+ | Counting out a set, adding and taking away | Feed the Monster's purple cousin holds up a number: "I want five cookies!" She taps the jar and a cookie flies onto the plate as the voice says the new count; a cookie tapped on the plate goes back to the jar. The plate is a straight-sided tray ruled as a ten frame (two rows of five). When she thinks it's right she rings the bell: the monster gobbles them one by one ("Five cookies! Yum, yum!"), or shakes its head ("More, please! I want five." / "Too many! I want five.") and the cookies stay so she can fix the plate; two wrong rings show a spot for each cookie it wants. The bell is explained once a session; a long pause asks again | 1–5 with a spot on the plate for each cookie → 2–5, no spots → 5–10 → the plate starts with cookies, one to three too few or too many | M4 |
| Letter Monster | 3+ | Letter names, small letters, letter sounds, first sounds | Feed the Monster's orange cousin eats only letter biscuits (each with its letter piped on in the Toybox's print) and says which one it wants: "I want the letter B!", then "I want the letter that says buh!", then a picture in its thought bubble ("Bee. Which letter does bee start with?"). She taps a biscuit or drags it to the mouth; the right one is munched and the voice says "B. Buh, buh, ball."; another gets a head shake, says its own name and goes back to its plate. Two slips, or a long pause, light the right plate | capitals by name among three that don't look alike → small letters by name among four, with the mirror twin (b/d, p/q, n/u, m/w) as a decoy → small letters by sound among four (never two that make one sound, like c and k) → a picture's first sound among five | M4 |
| Bus Stop | 3.5+ | First adding and taking away, counting on | Who Has More?'s double-decker pulls in with kids in its windows and a "?" on its roof sign ("Three kids are on the bus."). Kids waiting at the stop walk to the door and climb on one at a time, each filling a window with a pop ("Two more get on!"); later some climb off first and walk away ("One gets off!"). Then "How many kids are on the bus now?" and three number cards: the answer, the number it started with (forgetting the change) and a neighbor. The right card puts the number on the sign ("Five kids on the bus!") and the bus drives off. A wrong card wiggles and says its number, then the windows light one by one as the voice counts the kids, and the right card glows | 1–3 on the bus, 1–2 get on (to five) → 2–6 on, 1–4 get on (to ten) → 3–10 on, 1–3 get off → 1–3 off, then 1–3 on | M4 |
| Word Pop | 4+ | Early reading, sight words at a glance | Bubble Pop's bubbles drift up the screen with a word on each (Sight Words' lists, in the Toybox's print on a pale band, as big as the round's widest word lets them all be). The voice asks for one ("Find the word: go."); she pops three bubbles that say it, each bursting as the voice reads it and filling a bubble in the pill at the top. A bubble with another word bounces up and reads itself; after two slips, or a long pause, the bubbles she's after get a golden ring. Always at least two of them up, never more than three; bubbles nudge apart so words don't overlap, and shrink away at the top | two-letter words, 3 words on 5 slow bubbles → three-letter, 4 on 6 → four-letter with a look-alike start, 4 on 7 → all three lists mixed, 5 words on 8 quicker bubbles | M4 |
| Rocket Countdown | 3.5+ | Counting back, number order, numerals to twenty | A rocket on its pad under a night sky of numbered gold stars. "Count down from ten!": she taps the stars in order, ten, nine, eight… Each says its number, plays a xylophone note a step higher than the last, settles into a small pale star, and lights a segment of the rocket's fuel gauge; the rocket shivers. At one: "Zero! Blast off!", and it lifts off in flame and smoke, then a new one rolls out. A star out of order wiggles and says its number; after two, or a long pause, the voice asks for the next ("Find the number seven.") and it glows; mid-count the say-it-again button asks for it too | from five → from ten → from a start between eleven and fifteen → from twenty | M4 |
| Alphabet Train | 3.5+ | Alphabet order, letter names, small letters | A steam train pulls in with a letter block in each carriage, in ABC order, and an empty carriage with a "?". The voice reads the letters as the carriages stand (one clip a carriage, each bouncing; the say-it-again button starts them over), then asks "What comes next?" or "Which letter is missing?"; the empty carriage glows. She taps the block on the platform that belongs and it hops in. Whole, the train is read front to back as each carriage bounces, "All aboard! Choo choo!", and it chugs away. A wrong block (or the second gap's letter first) wiggles and says its letter; two slips or a long pause light the right one. The decoys are the letters just before and after the train | the next of three capitals (3 blocks) → a missing one of four (3) → small letters, five carriages, one missing (4) → two missing, filled left to right (4) | M4 |
| Number Fishing | 3.5+ | Reading numerals to twenty, the biggest number, pairs that make five | Fish with a number on a white patch on their sides swim back and forth across a pond, a lane each, turning to face the way they go (the number never mirrors). The voice calls one ("Find the number seven."), later "Catch the biggest number!", then "Catch two fish that make five!", where under its number each fish has five places with that many dots in them. She taps the fish: it says its number and leaps out of the water in an arc into the bucket on the bank, where its tail sticks out; a pair is said together ("Two and three make five!"). A wrong fish wiggles and says its number; two slips or a long pause put a golden ring on the right one | 1–5 among three, slow → 6–20 among four, one sharing a digit with the answer (12 and 2, 7 and 17) → the biggest of three up to twenty, at least two above the next → two of four that make five, exactly one pair able to | M4 |
| Letter Creatures | 3.5+ | First sounds, letter sounds | Build-a-Creature's parts, picked by sound. A creature grows on the stage a part at a time (a "?" egg until the body comes): the pill shows the letter and the voice asks "Find a body that starts with rrr!"; three or four painted parts wait beside it, each with a key word that starts with its own sound (round, egg, pear; googly, sleepy, happy; horns, bunny ears; wings, fins; curly, spiky…). The right one goes on as the voice links sound and word ("Rrr, rrr, round!"); another says its own name ("Bunny ears!") and wiggles; two slips or a long pause light the right one. With every part on, the creature dances to Build-a-Creature's tune and says its silly name | body and eyes, three to choose from → top and legs too → arms and tail too, four to choose from | M4 |
| Creature Count | 2.5+ | Counting out a set, reading numerals | A creature with a face but few parts (no eyes when it asks for eyes) asks for some ("Give it three eyes!"): a button per part adds one, each saying the new count; a tap on a part takes it off; the dance button checks — right: it dances and says "Yay! Three eyes!"; wrong: "More eyes, please!" or "Too many eyes!", and two slips show outlines where the parts go. Eyes, legs, horns and spots on Build-a-Creature's bodies | one part 1–3 with outlines → 1–5 → two parts at once → the numeral alone ("Give it this many spots!", up to nine) | M4 |
| Snack Snap | 2.5+ | Seeing amounts at a glance | The orange monster asks for a number of treats ("Four treats, please!"); plates show amounts as rows, dice or ten-frames; she taps the plate with that many and the monster eats them; another plate wiggles and says its amount ("That's three!"), two slips light the right one. At the top the plates flash for two seconds and silver lids cover them whole | 1–3 in rows → dice 1–6 → ten-frames 5–10 → flashed plates | M4 |
| Finger Count | 2.5+ | Fingers as numbers, five and some more | A big cartoon hand: "Show me three fingers!" She raises fingers (in order at first, then any; two hands for 6–10, a tap on the palm raising a whole hand: "Five! A whole hand!") and gives it a high five to check: "Three fingers!" or "More fingers!"/"Too many fingers!"; two slips outline the fingers. At the top the hand shows fingers and she picks the number | 1–5 in order → 1–5 any fingers → 6–10 on two hands → read the hands | M4 |
| Animal Race | 2.5+ | First, second, third, last | Three animals (then five) race across their lanes and coast to a stop in finishing order. "Who came second?" The prompt shows the rosette asked for; she taps the animal: the ribbon pins on ("Second place!"); another one says its own place ("I came third!"); two slips light the right one; the speaker replays the race. At the top she ribbons all five, first to fifth | first or last of 3 → 1st–3rd → 1st–5th of 5 → all five in order | M4 |
| Bead Slider | 2.5+ | Fives and tens, counting to twenty | A counting rack (rekenrek): rows of ten beads, five red and five white. "Show seven!" A tap on a bead slides it and the beads beside it across the gap, or back (each change says the total) and the bell checks: "Five and two make seven!", or "More beads, please!"/"Too many beads!"; two slips mark where to stop. At the top beads are already across and she picks the number (the prompt shows a bead, not the answer) | 1–5 on one row → 3–10 → 11–20 on two rows → read the rack | M4 |
| Fair Share | 2.5+ | Sharing equally, left over | Two or three monsters with empty plates and a tray of cupcakes: "Share the cupcakes so everyone has the same!" A press anywhere on a plate (or its monster) gives it one from the tray and says how many it has, even when the finger slides; a drag from anywhere on a plate carries one of its cupcakes to another plate or back to the tray, one from anywhere on the tray lands where it's dropped, and the plate it would land on glows; one finger at a time; the bell checks: "Three each! Fair and square!"; "Hey! I have fewer!" or "There are more to share!" when it isn't; two slips dot in each plate's share and wiggle the extras. At the top one is left over: "One left over, for later!" | 2 monsters, up to 6 → up to 10 → 3 monsters, up to 12 → one left over | M4 |
| Dice Dash | 2.5+ | Dice patterns, counting on, adding | A winding track of numbered squares to a birthday cake, with ladders up a row and slides down one, and no one to lose to. She taps the big die; it tumbles and lands: "Four! Hop four times!" The next square glows and each tap hops her buddy one square, counted out loud. Later she taps where she'll land first ("Six! Where will you land?") and the buddy hops there counting; at the top two dice add up ("Three and two make five!"). A wrong square wiggles; after two, the right one glows | 1–3 die, 12 squares → 1–6 with ladders and slides → saying where she lands → two dice | M4 |
| Block Tower | 2.5+ | Counting to a number, taller and shorter, one more and one less | "Build a tower five blocks tall!" A tap on the pile drops a block that bounces onto the tower, counted; a tap on the top block takes it off. The bell checks: right, and the giraffe climbs to the star and the tower tumbles down; "Not tall enough yet!" or "Too tall!" when it isn't, and after two the height shows as an outline. Then a red tower to match, or to beat by one | 1–5 with an outline → 3–10 → as tall as the red tower → one taller or shorter | M4 |
| Drum Count | 2.5+ | Counting sounds and actions, listening | A bear plays its big drum and she picks how many beats from number tiles with dots: the voice counts along first, then she counts alone; then her turn ("Play four beats on the drum!"), each beat counted, and when she stops for 2.5 seconds the bear checks ("That was five beats."). At the top a curtain hides the bear: ears only. The 🔊 plays the beats again | 1–3 counted along → 1–5 watched → 1–5 played → 2–6 heard only | M4 |
| Peekaboo Pals | 2.5+ | Parts of a number, the missing part | Friends hop into the meadow counted ("Five friends are playing!"), then some run behind the bush. How many are hiding? A number tile with dots, then "Peekaboo!" and they pop up over the bush ("Three were hiding!"); sometimes they all hide. At the top the total is only a number on a sign | 2–3 friends → 4–5 → 6–10 → a total on a sign | M4 |
| Alphabet Castle | 3+ | The whole alphabet, letter names, letter sounds, first sounds | A castle at dusk with a dark window for each letter, A to Z. "Everyone is asleep! Tap the windows to wake them up!": a tapped window lights up, its picture looks out and the voice says "B. Buh, buh, ball." From level 2 the voice asks ("Find the letter B.", "Which letter does ball start with?") and a few windows glow to choose from; a wrong one wiggles and says its own letter, two slips or a long pause light the right one, and a window that isn't glowing just says who it is. Lit windows stay lit from round to round, whatever the level, and only dark ones are asked for. When all 26 are lit the voice reads the alphabet as each window hops, the rooster crows, the sun and the flags come up ("Good morning, castle!"), and a new castle is dark again. Rows of 6-7-7-6 on a wall, 4 across on an upright phone, 9 on a phone on its side, the gate in the last row | light every window, nothing to get wrong (one castle, then up) → a letter among 3 that don't look alike → small letters among 6 → anywhere on the castle → a picture's first letter among 6 (X, which only ends words, by name) | M4 |
| Caterpillar Count | 3+ | Counting to fifty, what comes next, missing numbers, counting by tens | A hungry caterpillar on a board of one to fifty. "Tap the red apple, and count!": the next number is ripe and glows, the others are green; she taps it, the caterpillar munches it as the voice says it, and it stays as a segment of the body in the color of its ten, so fifty looks like five tens. Any other number says its own name, and is no slip. Ten numbers are a round and the next goes on from there; after five it hangs in a cocoon and flies off as a butterfly with a band for every ten in its wings. From level 2 the numbers ahead are blossoms and she feeds it from three apples in a basket: a wrong one wiggles and says its number, two slips or a long pause light the right one. A level up waits for the next caterpillar, so each level counts from one; a level down doesn't wait. Rows of ten on a wide screen, two fives a ten on an upright one; the basket beside the board or under it | tap the next number, which glows, nothing to get wrong → what comes next, from 3 apples (it eats the one by itself) → it counts along a row and stops where one of three numbers is missing → by tens to fifty, a whole row a bite | M4 |
| Color Mixer | 2.5+ | Color names, what two colors make, guessing and checking | Jars of paint on a shelf, a glass bowl with a spoon, a pale chameleon, and a rainbow with only its red, yellow and blue stripes. "Tap two paints, and see what they make!": a jar she taps, or drags over, pours in as the voice names it; after the second the spoon stirs, the two layers swirl into one and the voice says "Red and yellow make... orange!" The chameleon turns that color and the bowl paints the missing stripe. With all three painted the stripes ripple and the chameleon turns every color in turn ("You painted the whole rainbow!"), and a new rainbow begins. The pill shows the round as a sum of dots: red + yellow = orange. From level 2 the voice asks ("Can you make... green?") and the stripe asked for shows a hint of its color; each color is asked once before any comes again. The wrong two still make their color, by name, then the bowl empties and the voice asks again; after two slips or a long pause the right jars glow. A tap on the bowl empties it after one paint. What's painted stays from round to round, whatever the level. Shelf along the bottom; on a phone on its side the jars stand on the right | any two of red, yellow and blue, nothing to get wrong, a rainbow a round → a color to make, one paint in the bowl already → both paints → with white: a pink and a light blue cloud → what will these two make? from 3 colors, then the spoon stirs | M4 |

### Appendix C: Chores & rewards by age

**Chore library (bundled, editable)**

| Ages | Chores |
|---|---|
| 2–3 | Put toys in the bin · shoes in the basket · clothes in the hamper · help feed the pet · bring your plate to the counter · wipe spills with a cloth · water a plant (with help) · put books on the shelf · brush teeth (with help) |
| 3–4 | Above, plus: set napkins and spoons · match socks · sort laundry by color · make bed (pull up blanket) · tidy art supplies · help unload utensils · fill the pet's water |
| 4–5 | Above, plus: set the table · clear the table · feed the pet independently · dust low surfaces · help put groceries away · get dressed alone · pack daycare bag |
| Routines (any age) | Brush teeth · potty · wash hands · pajamas · story · lights out · morning: dress, breakfast, shoes |

**Reward ideas** (parents curate; the surprise jar draws from these)

| Small | Medium | Big (family goal) |
|---|---|---|
| Extra bedtime story · pick dinner side · special cup · dance party · bubble bath · stamp on hand | Park trip · pancake breakfast · choose a movie · baking together · new book · playdate | Zoo trip · aquarium · camping in the living room · special outing with Grandma |

**Engagement mechanics by stage:** see §10.7.1. Guardrails: FR-KID-21.

### Appendix D: Weather field mapping

| Unified field | WU PWS current | WU 5-day | Open-Meteo | NWS |
|---|---|---|---|---|
| Temperature | `imperial.temp` | — | `temperature_2m` | obs `temperature` |
| Feels like | `heatIndex` / `windChill` | — | `apparent_temperature` | obs `heatIndex`/`windChill` |
| Wind / gust | `windSpeed` / `windGust`, `winddir` | `windSpeed` (daypart) | `wind_speed_10m` / `wind_gusts_10m` | obs |
| Humidity / dewpoint | `humidity` / `dewpt` | — | (optional) | obs |
| Rain so far today | `precipTotal` | — | — | — |
| Rain rate | `precipRate` | — | `precipitation` (hourly) | — |
| Rain chance | — | `precipChance` (daypart) | `precipitation_probability` (hourly), `_max` (daily) | — |
| Rain amount | — | `qpf` (daily/daypart) | `precipitation_sum` (daily) | — |
| Cloud / sun | `solarRadiation`, `uv` (now) | `cloudCover` (daypart), `uvIndex` | `cloud_cover`, **`sunshine_duration`** (hourly/daily), `uv_index` | — |
| High / low | — | `temperatureMax`/`Min` (days 1–5) | `temperature_2m_max`/`min` (days 1–10) | — |
| Narrative | — | `narrative`, daypart narratives | — | alert text |
| Sunrise / sunset | — | `sunriseTimeLocal`/`sunsetTimeLocal` | `sunrise`/`sunset`, `daylight_duration` | — |
| Moon | — | `moonPhase` | — (computed locally) | — |
| Alerts | — | — | — | `alerts/active` |

### Appendix E: Sync wire messages (WebSocket, JSON)

```jsonc
// device → hub
{"type":"hello","device":"dev7","token":"…","schema":3,"since":18234,"scopes":["household","kid_safe"]}
{"type":"push","batch":"b-91","ops":[ /* op objects, §8.4.2 */ ]}

// hub → device
{"type":"welcome","hubTime":"…","seq":18240,"snapshotRequired":false}
{"type":"ack","batch":"b-91","accepted":["op-1","op-2"],"rejected":[{"op":"op-3","reason":"acl:approval_requires_adult"}]}
{"type":"ops","from":18235,"to":18240,"ops":[ /* … */ ]}
{"type":"ephemeral","channel":"ha.state","data":{ /* entity deltas */ }}
{"type":"command","id":"c-12","cmd":"wake"}            // also: sleep, reload, screenshot, chime, announce, timer
 {"type":"error","code":"upgrade_required","minSchema":4}
 ```

### Appendix F: Glossary

| Term | Meaning |
|---|---|
| **Hub** | The Dearth server (Docker) that syncs devices and runs integrations |
| **Device role** | A per-device profile (kitchen, kid room, entry, personal) defining nav, home and scopes |
| **Tier (T1–T3)** | Performance class that sets the effects budget |
| **Display class** | Layout class by logical size (Wall-L, Wall-P, Tablet, Phone) |
| **Op / HLC / LWW** | Sync operation / Hybrid Logical Clock / last-writer-wins (field level) |
| **Scope** | A slice of household data a device is allowed to receive |
| **Grown-up mode** | PIN-unlocked adult mode on shared displays |
| **Toddler lock** | Pins a display to one kid surface |
| **Kid stage** | Little (2–3), Preschool (3–4), Pre-K (4–5): tunes kid UI and rewards |
| **Buddy** | A child's chosen character, used in celebrations and guidance |
| **Planning period** | Date range of meals whose ingredients form one shopping list |
| **Perf gate** | On-device automated performance test that blocks releases |
