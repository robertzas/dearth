# dearth_integrations

Adapters for outside services, in pure Dart. They run on the Hub (in Solo mode,
the Hub built into the app), never in a widget (AGENTS rule 7).

| Folder | Services |
|---|---|
| `calendar/` | Google Calendar, ICS feeds, Google and Spotify sign-in |
| `home/` | Home Assistant's WebSocket |
| `lists/` | Google Tasks |
| `music/` | YouTube and Spotify links (the Music box is deferred) |
| `photos/` | Amazon shared albums, Google's photo picker, Immich |
| `recipes/` | TheMealDB, Wikibooks, Racion, RecipeAPI.io, Tasty, Spoonacular, import from a page, the bundled catalog |
| `weather/` | Open-Meteo, NWS, Weather Underground, and the merge |
| `http/` | `Fetcher`: timeouts, retries and errors for all of them |

Each adapter is tested against recorded answers in `test/fixtures/`; tests never
use the network. The contract is SPEC §13. Tests: `dart test`.
