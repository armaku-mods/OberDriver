<p align="center"><img src="docs/ober_icon.png" width="256" alt="Ober"></p>

# Ober Driver

**v0.1.3, in development.** A ride-hailing job on the phone: start a shift in the Ober app and drive fares in almost
any vehicle.

This started as a revival of the old taxi job. A ride-hailing app suits today better, so it became Ober.

## Features

- **Ober app** on the phone's home screen: jobs done, earnings, distance, one row to start or quit. No overlay.
- **Only at the wheel** of a road vehicle with a free passenger seat, bikes included. Locked for police, ambulance,
  fire and military vehicles and during missions.
- **1,889 pickup and drop-off points:** 1,204 houses and 685 places (shops, bars, clubs, offices and more), each
  with a kerb stop. Where the game has a door, fares come out of it and walk back to it.
- **Pickups close by,** places more often than houses: most of a shift is spent with a fare aboard.
- **Mixed rides:** mostly 0.8-2 km, some 2-3.5 km, a few 3.5-5.5 km by road. Every pick is checked with the game's
  route planner, ahead of time, so the next destination and pickup are ready at once.
- **Mission style:** route and markers, the game's subtitles, named places and districts.
- **Fares:** wait on the pavement, walk to the car when it slows down beside them, take the rear seat on their
  side, get back in if they leave the car on the way.
- **Voice:** greetings, "let's go" after a stop, thanks that depend on the tip, annoyed words on a cancelled ride.
- **Pay:** base fare plus a price per km, tip up to half the fare for a quick ride, less for damage. Paid to
  your BuckMe account, in cash before the story opens it.
- **Game language:** all shown words are the game's own texts; money and km/miles in the game's format.
- **Stats per save.** Saves stay loadable without the mod.

## How to play

1. At the wheel of a vehicle, open the phone, open **Ober**, press **Start**, close the phone.
2. Drive to the marker, stop beside the fare, then drive to the destination and stop.
3. The next fare follows until you press **Quit**.

A shift ends after 20 s out of the car, on a mission start, a character switch, a save load, or when the car is
destroyed or gone.

## Known issues

- Markers or the route can jump once when a fare appears or the route changes.
- Pathfinding: some fares cannot get into some vans and coupes, get stuck leaving a building, or cannot reach a
  door up a slope or behind a fence and walk off instead. Seats fares cannot reach are remembered per model.
- Fares only appear where other people are around; far from people, pickups go to places, not houses.

## Requirements

- **VISE with the Ober additions** (phone app screens, text labels, mission route, save data, pay, a guard against a
  crash on save load), from [armaku-mods/VISE](https://github.com/armaku-mods/VISE/releases/latest). It is VISE
  0.4.0 plus these additions, so other VISE mods keep working. The additions go to VISE as pull requests; until they are merged, a
  VISE update from elsewhere removes them and Ober stops working. Use 0.4.0-ober.3 or newer: with older ones the Ober
  app does not show up while the phone has one notification or none.
- Game build 1.0.2.1.
- Tested on Windows only.

## Install

1. Install VISE from the link above as its readme describes, or replace an existing VISE with it.
2. Copy this repository's `scripts` folder over VISE's `scripts` folder.

VISE loads at most 8 scripts by default. With other VISE mods installed the Ober app may not show up; raise the
limit in `vise.ini` (a fresh VISE 0.4.0-ober.3 install already has it, an update keeps your old `vise.ini`):

```ini
[luau]
max_scripts = 64
```

Uninstall: delete `scripts/ober_driver.luau`, `scripts/lib/ober_*.luau`, `scripts/media/ober_icon.png` and
`scripts/.data/ober_driver.json`.

## License

[MIT](LICENSE)
