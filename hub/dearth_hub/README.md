# dearth_hub

The server a household runs, usually from the Docker image: it orders and relays
changes, pairs devices, keeps photos and backups, talks to outside services and
serves the web app. Solo mode runs the same code inside the app.

| Path | What it does |
|---|---|
| `bin/dearth_hub.dart` | The command: `serve`, `healthcheck`, `enroll`, `approve`, `reset-admin` |
| `lib/src/server.dart` | Puts everything together and starts it |
| `lib/src/kernel.dart` | The sync authority: checks, numbers, applies and sends out every change |
| `lib/src/connections.dart` | Device WebSockets |
| `lib/src/api/` | The HTTP routes, one file per area; admin routes go through `AdminRouter` |
| `lib/src/jobs/` | Weather, ICS, Google, photos, updates and the nightly maintenance |
| `lib/src/blobs.dart`, `backups.dart`, `auth.dart` | Pictures and files; backups; pairing and tokens |

`tool/dev_hub.sh` runs one with demo data. Settings are in the wiki (Hub
configuration), the contract in SPEC §14. Tests: `dart test`.
