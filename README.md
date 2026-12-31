<p align="center"><img src="docs/ober_icon.png" width="256" alt="Ober"></p>

# Ober Driver

**v0.8.1.** A ride-hailing job on the phone: start a shift in the Ober Driver app and drive fares in almost any
vehicle.

This started as a revival of the old taxi job. A ride-hailing app suits today better, so it became Ober.

## Features

- **Own Ober Driver app** on the phone: today's earnings, your totals, one button to start or end a
  shift.
- **Ride offers** with pickup and destination: accept or decline.
- **1,372 pickup and drop-off points** all over the map: 478 houses and 894 places (shops, bars, clubs, offices and
  more).
- **Fares that act like people in the game:** they wait outside, greet you, find their way to your car and back home,
  and react to what happens around them and to how you treat them.
- **Mixed rides** from 0.5 to 7 km with up to three fares, depending on your vehicle, with route, map marks, distance and
  turn indicators above the minimap, like a mission.
- **Getaway rides:** now and then someone needs a pickup. Offered only in a vehicle with two free seats.
- **Rush rides:** now and then a fare is in a hurry. In time the tip is bigger, too late there is none.
- **Pay and tips** for a quick and careful ride, more in an expensive car, to your BuckMe account or in cash.
- **Stats per save:** totals, today's rides, average speed with a fare aboard, most visited area.

## How to play

1. Open the phone, open **Ober Driver**, press **Start**, close the phone. Rides are offered once you are at the wheel.
2. Take or decline the offer. Drive to the marker, stop beside the fare, then drive to the destination.
3. The next offer follows until you end the shift in the app.

Change vehicles between rides or on the way to a fare. With a fare aboard stay near your car: leave it for too
long or walk too far away and you lose the ride. On a rush ride they change vehicles with you while there is time left.
Keep a fare waiting for too long and they leave. Drive off with only some of your fares aboard and you lose the ride.
Wrecking the car or running out of fuel with a fare in it ends the shift, and so does pulling a fare out.

## Requirements

- **VISE 0.9.5 or newer**, from [letilav0/VISE](https://github.com/letilav0/VISE/releases/latest).
- Game build 1.0.2.1.
- Tested on Windows only.

## Install

1. Install VISE from the link above as its readme describes.
2. Copy this repository's `scripts` folder over VISE's `scripts` folder.

Uninstall: delete `scripts/ober_driver.luau`, `scripts/lib/ober_*.luau`, `scripts/media/ober_*.png`,
`scripts/media/Inter-LICENSE.txt`, `scripts/media/NotoSansCJK-LICENSE.txt` and `scripts/.data/ober_driver.json`.

## Known issues

- **One slow frame whenever a save loads.**
- **On a getaway ride, police who are already nearby can be at the pickup long before you, and sometimes they arrive far too late.**

## Credits and licenses

- Code: [MIT](LICENSE).
- Drop point list (`scripts/lib/ober_drops_*.luau`): [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). You may
  use it in your own mods, but credit "Ober Driver by armaku" with a link to this page on your mod page or in your
  README.
- The app's lettering and the icon use the **Inter** typeface by The Inter Project Authors
  ([rsms/inter](https://github.com/rsms/inter)), under the SIL Open Font License 1.1
  ([scripts/media/Inter-LICENSE.txt](scripts/media/Inter-LICENSE.txt)).
- Chinese, Japanese and Korean text uses **Noto Sans CJK**, under the SIL Open Font License 1.1
  ([scripts/media/NotoSansCJK-LICENSE.txt](scripts/media/NotoSansCJK-LICENSE.txt)).
- Some place positions: [gtadb.org](https://gtadb.org) and all contributors,
  [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- Drawing into the phone's own display follows the way Sylvester404's
  [VICEHUSTLING](https://github.com/Sylvester404/VICEHUSTLING) showed.
- Runs on [VISE](https://github.com/letilav0/VISE) by letilav0.
