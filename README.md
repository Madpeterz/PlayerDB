# PlayerDB

An ArcheAge Classic addon that logs what your client sees (players, regrades, house sales and your inventory) to data files on disk.

> **Note: this addon is mostly pointless on its own.**
> PlayerDB only writes raw data files. It does not show you anything useful in-game. It is built to work together with the paired sync app, which reads those files and uploads them to the site, and you need API access to that site for any of it to go anywhere. Without the app and API access, you are just filling a folder with `.dat` files.

## Features

Each feature can be switched on or off from the addon manager's settings button. Changes apply right away and are remembered.

| Feature | Default | What it does |
| --- | --- | --- |
| Players | on | Logs targeted players, raid/party members in range, and your own character (self is logged every 3 minutes). Each player has two entries: their info (guild, family, faction, class, gear score, levels), rewritten only when it changes, and their activity (when they were last seen), updated on every sighting: targeting, raid scans, your own 3-minute self log, regrades, and chat. Chat needs the [ChatBus](https://github.com/Madpeterz/ChatBus) addon; without it chat is not watched. Chat and regrade sightings are written every 5 seconds. |
| Regrades | on | Logs every regrade broadcast, with a status light for losses. |
| ForSale | on | Logs house sale events (listing, cancelling, buying, sold), raw for now. Also saves the Land For Sale list: every plot's building, size, price, seller and sextant, read from the list the client loads when you open the Land For Sale window (the first open after a client start sends the whole list). |
| Inventory | off | Saves a snapshot of what your character carries shortly after load, then every 30 minutes. Click the icon to scan right away. |
| DemoOCR | off | Hands a request to the sync app through `Demos/`. Click the icon and the addon writes your location until the sync app marks the request done. If nothing answers within 10 seconds, you get an "Enable sync app" message in chat. Sounds mark each step: a start chime, a tick every 2 seconds while waiting, and different sounds for done and failed. |
| HouseTarget | on | When you target a house (WorldSatNav's demo test, plus the client's own "housing" kind), reads its name, owner and faction and works out where it stands. A building icon shows the state: gray when no house is targeted, blue with a map pin while it needs you to move within 6 m and walk around it, green with a tick once its location is saved. Walking a few metres while it stays targeted lets the addon sight it from several spots, which pins the point the game places the building at; if the camera maths fails, a distance fit to the building's collision shape is used instead. Pinned buildings are saved to `Houses/`. Everything known about the current target goes to `Demos/target.dat`. |
| PackRates | off | Click the trade pack icon to read the current sell percentage of every trade pack on every route. The icon turns into a spinner while it reads, and chat says about how long the update will take; hover for progress, click again to stop. Routes are read one at a time, and the game allows one about every 5 seconds, so a full update of 300+ routes takes about half an hour. The routes of the zone you are in are read first; Shift+click reads only those. Routes read recently are skipped: within Nuia for 10 minutes, within Haranya for 30 minutes, all others (between continents, sea zones) for 60 minutes. After a stop, the next click carries on with the routes still due. While it is reading, looking up rates in the game's own trade window can put a wrong rate on a route until its next read. |
| PackRates browser sync | off | Lets the site's browser sync choose which trade routes you read, so they can be spread over several players. Looks at `packrates/check.dat` every 10 seconds and reads the routes in it when it changes. Needs PackRates on. The recheck times above still apply, except within Nuia: 5 minutes for routes the browser sync asks for. |
| Raid stats | off | Logs the normalized stats of party/raid members in range: melee, ranged and magic attack, healing power, health and ode. Each stat keeps the highest value seen. Scans when the raid changes and every 3 minutes. Needs the [Raid Stats](https://github.com/Draygo-aac/aac-raidstats) addon installed and enabled, which works the stats out; without it nothing is logged. |

The settings window also has a **Reset data** button (click twice to confirm) that empties all logged data files.

## Install

1. Download the latest release from the [releases page](https://github.com/Madpeterz/PlayerDB/releases).
2. Put the `PlayerDB` folder in your ArcheAge Classic addon directory.
3. Enable PlayerDB in the in-game addon manager.

## Where the data goes

The addon writes into its own folder:

| Folder | Contents |
| --- | --- |
| `Players/` | Player info entries: guild, family, faction, side, class, gear score, levels and guild buff, plus `first_seen` and `info_seen` (when any of it last changed). Only rewritten when something changes |
| `Activity/` | Player activity entries, one per player: `name`, `last_seen` and `source` (`target`, `raid`, `self`, `regrade` or `chat`, whatever saw them last). Same file split as `Players/` (first two letters of the name) |
| `Regrades/` | Regrade entries |
| `ForSale/` | `landforsale.dat`, the Land For Sale list (always the whole board, marked `update = "full"`): one entry per plot with `kind` (building), `size` in metres, `price_gold`, `seller` and `sextant`. Raw house sale events go to `forsale_events.dat` in the addon folder, outside `ForSale/`, so the sync app doesn't upload them |
| `Inventory/` | One inventory snapshot per character |
| `Demos/` | `request.dat` and `location.dat`, the hand-over to the sync app; `target.dat`, the house you last targeted |
| `Houses/` | One file per located building, `<sextant hash>_<owner>.dat`, holding `sextent`, `buildingname` and `ownername` |
| `packrates/` | `packrates.dat`: one entry per route with `from`, `to`, their zone ids, the `time` it was read, and `packs` (`name`, `item_type`, `ratio` in percent) |
| `packrates/check.dat` | Written by the browser sync, read by the addon: `{ id = "1", from_id = 1, to_id = 2 }`, or up to 20 routes as `{ id = "2", routes = { { from_id = 1, to_id = 2 }, ... } }`. Use a new `id` for every request, as quoted text. The answer is the route's new `time` in `packrates.dat` |
| `RaidStats/` | Raid members' stats by player name, plus `first_seen` and `info_seen` (when a stat last went up). Same file split as `Players/` |

Every entry is stamped with the addon version it was logged by. These files are generated at runtime and are git-ignored.

## Releases


## Credits

Pushing a version tag (`2.7.1` or `v2.7.1`) publishes a GitHub release through the workflow in `.github/workflows/release.yml`.