<p align="center"><img src="tool/icons/dearth_icon.svg" width="96" height="96" alt=""></p>

<h1 align="center">Dearth</h1>

<p align="center">
A family command center for wall-mounted touchscreens.<br>
Self-hosted, private, and fast on inexpensive hardware.
</p>

<p align="center">
<a href="https://github.com/robertzas/dearth/actions/workflows/build.yml"><img src="https://github.com/robertzas/dearth/actions/workflows/build.yml/badge.svg?branch=main" alt="Build &amp; release"></a>
<a href="https://github.com/robertzas/dearth/releases/latest"><img src="https://img.shields.io/github/v/release/robertzas/dearth?label=release" alt="Latest release"></a>
<a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-blue" alt="AGPL-3.0"></a>
</p>

![Home on a 27-inch landscape wall display](docs/images/home-wall-l.png)

Dearth puts the household calendar, the weather, lists, dinner, chores and a
photo frame on one screen in the kitchen. Every other screen in the house
stays in sync with it: portrait hallway displays, tablets, phones, desktops
and the browser.

Everything runs on your own network. A small server, the **Hub**, keeps the
data, syncs the devices and talks to outside services. The displays keep
working when the Hub or the internet is down, and catch up when they come
back. Built-in outbound calls are limited to GitHub update checks, the
bundled recipe catalog's TheMealDB photos, and Google Fonts fallback for
scripts the bundled fonts lack; everything else talks only to services you
configure. No subscription, no vendor cloud, and it stays fast on a cheap
32-bit Android photo frame.

**[Read the guide in the wiki](https://github.com/robertzas/dearth/wiki)** for setup, configuration,
backups, updates and integrations.

## What it does

- **Home.** The five-second glance: clock, weather and alerts, today's
  agenda with a live "now" line, what's next, the week ahead, dinner, the
  kids' chores and the shopping list, laid out for each display.
- **Calendar.** Day, 3-day, week, month, agenda and a People view with a
  lane per person. Recurring events, drag to move or resize, plain-language
  quick add (*"Swim Saturday 9am Ava"*), the forecast on outdoor events,
  reminders that chime on the wall, birthdays and holidays, and a picture
  timeline for kids who can't read yet. Syncs both ways with Google
  Calendar and subscribes to ICS feeds.
- **Meals.** A week planner, recipes that scale and switch units, cook mode
  with step timers, a face rating from each person, one-tap shopping lists,
  pairing suggestions, the family's own recipes, and one search across
  TheMealDB, the Wikibooks Cookbook, Racion and (with free keys)
  RecipeAPI.io, Tasty and Spoonacular.
- **Kids.** A chore chart a toddler can run, with a celebration for every
  "I did it!", morning and bedtime routines with a visual timer, spoken
  "First, then" and "You choose" picture boards, and rewards that fit each
  stage: a reward jar, a star bank and a sticker book.
- **Toybox.** 62 games for ages 2 to 5, with no ads, no links and no network
  needed. Every one speaks to a child who can't read yet, adapts its level,
  and never says "wrong". Grown-ups set time limits, opening hours and
  volume, and see each kid's week and skills.
- **Weather, lists, timers and photos.** A 36-hour weather chart merged from
  Open-Meteo, NWS and Weather Underground; shared lists synced with Google
  Tasks; kitchen timers that ring on every screen; a photo-frame
  screensaver from Hub folders, Amazon Photos albums or Google Photos, and
  a night clock.
- **Doorbell.** With Home Assistant connected, a ring wakes the displays
  and shows the door camera.
- **Kid-safe by default.** A grown-up PIN guards anything destructive.
- **Every screen.** 27″ walls in landscape or portrait, tablets, phones,
  Linux, Windows, macOS and the web.

The [feature tour](https://github.com/robertzas/dearth/wiki/Features) in the wiki goes screen by screen.

<table>
<tr>
<td width="50%"><img src="docs/images/calendar-wall-l.png" alt="Week view"></td>
<td width="50%"><img src="docs/images/weather-wall-l.png" alt="Weather"></td>
</tr>
<tr>
<td><img src="docs/images/meals-wall-l.png" alt="Meal planner"></td>
<td><img src="docs/images/discover-wall-l.png" alt="Recipe discovery"></td>
</tr>
<tr>
<td><img src="docs/images/kids-wall-l.png" alt="A toddler's chore chart"></td>
<td><img src="docs/images/stickers-wall-l.png" alt="Sticker book"></td>
</tr>
<tr>
<td><img src="docs/images/toybox-wall-l.png" alt="The Toybox"></td>
<td><img src="docs/images/coloring-wall-l.png" alt="Magic Coloring"></td>
</tr>
<tr>
<td><img src="docs/images/home-tablet.png" alt="Home on a tablet"></td>
<td><img src="docs/images/photos-wall-l.png" alt="Photo frame curation"></td>
</tr>
</table>

<p align="center">
<img src="docs/images/home-wall-p.png" height="420" alt="Portrait wall display">
&nbsp;
<img src="docs/images/home-phone.png" height="420" alt="Phone: Today">
&nbsp;
<img src="docs/images/calendar-phone.png" height="420" alt="Phone: calendar">
</p>

<details>
<summary>The Toybox's 62 games</summary>

🎈 Bubble Pop · 🎨 Paint Studio · 🖍️ Magic Coloring · 🐮 Animal Farm · 🔺 Shape Sorter · 🎵 Xylophone & Drums · 🧩 Jigsaw · 🃏 Memory Match · 👾 Feed the Monster · 🌻 Counting Garden · 🔁 Patterns · 🔍 Odd One Out · 👤 Shadow Match · 📏 Small to Big · 🧭 Finger Mazes · 🎞️ What Happens Next · 🧮 Picture Sudoku · 🔎 Spot the Difference · 🔤 Letter Sounds · 🎩 Rhyme Time · 👀 I Spy · ✏️ Letter & Name Tracing · 🔢 Number Tracing · 🌬️ Breathing Buddy · 🦕 Build-a-Creature · ⭐ Dot-to-Dot · 🔠 Big & Little Letters · 🐸 Frog Hop · 🔡 Word Builder · 👂 Hear the Sound · 🚏 Sight Words · 🍌 Banana Balance · 🥁 Music Sequencer · 🕺 Freeze Dance · 👪 Who's That? · 📖 Story Time · 🧥 Weather Dress-Up · 💯 Hundred Square · 🐇 Tallies · 🦒 Name Zoo · 🚌 Who Has More? · 🍪 Cookie Count · 😋 Letter Monster · 🚍 Bus Stop · 💬 Word Pop · 🚀 Rocket Countdown · 🚂 Alphabet Train · 🎣 Number Fishing · 🐲 Letter Creatures · 🐙 Creature Count · 🥨 Snack Snap · 🖐️ Finger Count · 🏁 Animal Race · 🔴 Bead Slider · 🧁 Fair Share · 🎲 Dice Dash · 🧱 Block Tower · 🐻 Drum Count · 🙈 Peekaboo Pals · 🏰 Alphabet Castle · 🐛 Caterpillar Count · 🌈 Color Mixer

</details>

Still to come: spoken prompts on the kids' chart and routines, a music box,
and meal-plan templates. [`ROADMAP.md`](ROADMAP.md) lists what's next,
[`PROGRESS.md`](PROGRESS.md) where the build is, and [`SPEC.md`](SPEC.md) is the
full product specification.

## Get started

**Try it on one device.** Download a build from the
[latest release](https://github.com/robertzas/dearth/releases/latest) and
choose **Explore the demo** on the welcome screen. **Just the Toybox** turns
a tablet into one child's offline Toybox, and **Run it on this device**
runs a whole household on that one device, with no server, and moves to a
Hub later ([Try Dearth](https://github.com/robertzas/dearth/wiki/Try-Dearth)).

| Platform | File |
|---|---|
| Android tablets and phones | `dearth-…-android-arm64-v8a.apk` |
| 32-bit Android frames | `dearth-…-android-armeabi-v7a.apk` |
| Linux | `dearth-…-linux-x64.tar.gz` (run `./dearth`) |
| Windows | `dearth-…-windows-x64.zip` (run `dearth.exe`) |
| macOS | `dearth-…-macos.zip` (unsigned: right-click → **Open** the first time) |
| Web | `dearth-…-web.zip` (serve the folder and open `/?demo=1`) |
| iOS | Signed builds are built on Apple's side; CI's unsigned `.ipa` is sideload-only and Apple builds are currently paused (`SKIP_APPLE=1`). iPhones normally use the web app. |

**Run it for the whole house.** The Hub is one Docker container:

```bash
mkdir dearth && cd dearth
curl -fsSLO https://raw.githubusercontent.com/robertzas/dearth/main/compose.yml
(umask 077 && curl -fsSL -o .env https://raw.githubusercontent.com/robertzas/dearth/main/.env.example)
$EDITOR .env                                  # admin password, time zone, folders
(umask 077 && openssl rand -hex 32 > dearth_key && openssl rand -hex 32 > dearth_update_token)
sudo chown 10001:10001 dearth_key dearth_update_token  # the Hub runs as UID 10001
docker compose up -d
```

Keep a copy of `dearth_key` in a password manager: backups do not contain it,
and without it encrypted integration secrets and the admin password cannot be
restored. Keep `.env` private too (the command above creates it mode 0600): it
holds the admin password.

Open `http://<hub>:8080` and pair each display with **Connect to a Hub**.

## The guide

| | |
|---|---|
| [Install the Hub](https://github.com/robertzas/dearth/wiki/Install-the-Hub) | Docker or a plain binary, and pairing displays |
| [Hub configuration](https://github.com/robertzas/dearth/wiki/Hub-configuration) | Every setting in `.env` |
| [Backups](https://github.com/robertzas/dearth/wiki/Backups) | Nightly backups, a copy off the Hub's disk, restoring |
| [Updating](https://github.com/robertzas/dearth/wiki/Updating) | How the Hub and the apps update themselves |
| [Google Calendar](https://github.com/robertzas/dearth/wiki/Google-Calendar) | Calendar, Tasks and Photos, with nothing opened to the internet |
| [Home Assistant doorbell](https://github.com/robertzas/dearth/wiki/Home-Assistant-doorbell) | The door camera on every display |
| [Wall display](https://github.com/robertzas/dearth/wiki/Wall-display) | Turn an Android tablet or photo frame into a kiosk |
| [Building from source](https://github.com/robertzas/dearth/wiki/Building-from-source) | Tools, commands, CI releases and Android signing |

## Development

You need **Flutter 3.50.3** (Dart 3.14), **Git LFS**, and Node.js 26 LTS with
Chrome for the end-to-end suite.

```bash
git lfs install && git clone https://github.com/robertzas/dearth && cd dearth
tool/check.sh                                  # pub get, codegen, analyze, every unit test
tool/dev_hub.sh                                # a local Hub with demo data
cd apps/dearth_app && flutter run -d chrome    # or -d linux, or an Android device
```

Every push to `main` runs the checks and the E2E suite, builds every
platform and the Hub image, and publishes a release
([workflow](.github/workflows/build.yml)); a push of documentation alone
does none of it. Read [`AGENTS.md`](AGENTS.md)
before changing code, [`docs/development.md`](docs/development.md) for the tools and tests, and [`SPEC.md`](SPEC.md) for the product contract.
[Building from source](https://github.com/robertzas/dearth/wiki/Building-from-source) has the rest.

### Architecture

```
            ┌──────────── Hub (Dart, Docker) ────────────┐
            │ sync authority · pairing · blobs · jobs    │
 Google ────┤ integrations: weather, calendars, photos   │
 Open-Meteo─┤ admin API · serves the web app             │
            └───────▲───────────────▲───────────────▲────┘
       WebSocket ops│               │               │
            ┌───────┴──────┐ ┌──────┴─────┐ ┌───────┴──────┐
            │ wall display │ │   tablet   │ │ phone / web  │
            │  (Android)   │ │            │ │              │
            │ SQLite + ops │ │SQLite + ops│ │ SQLite (wasm)│
            └──────────────┘ └────────────┘ └──────────────┘
```

Each device keeps the whole household in a local SQLite database, so
screens render from local data and keep working offline. Writes become
field-level operations stamped with a hybrid logical clock. The Hub orders
and relays them, and conflicts resolve as last-writer-wins per field
(SPEC §8).

| Package | Role |
|---|---|
| `packages/dearth_core` | Pure Dart: schema, sync engine, calendar, recipes, kids, weather and solar logic |
| `packages/dearth_integrations` | Provider adapters (weather, Google, ICS, photos, recipes, music) tested against fixtures |
| `packages/dearth_ui` | The design system: tokens, themes, display classes, scaling, components and charts |
| `hub/dearth_hub` | The Hub server |
| `apps/dearth_app` | The Flutter app for every platform |
| `e2e/` | The Playwright suite |

## Credits

The bundled recipes show photos of similar dishes from
[TheMealDB](https://www.themealdb.com), loaded when the display is online.
Recipes from the [Wikibooks Cookbook](https://en.wikibooks.org/wiki/Cookbook:Table_of_Contents)
are shared under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/);
each one links back to its page.

The Toybox's farm animals are recordings by Joseph Sardin from
[BigSoundBank.com](https://bigsoundbank.com), released under CC0
(`tool/sounds/animals.py` rebuilds them). Its voice is
[Chatterbox](https://github.com/resemble-ai/chatterbox) (MIT) speaking in a
voice that [Maya-1](https://huggingface.co/maya-research/maya1) (Apache-2.0)
*designed* from a written description (a sunny, unhurried music teacher); no real
person's voice was cloned. `tool/sounds/voice.py` makes the clips from the
lines in `dearth_core`. Every other sound is
synthesized in the app.

## License

[GNU AGPL-3.0](LICENSE). If you run a modified Hub for others, share the
changes.
