# Changelog

## 0.2.0

Ober now runs on the official VISE: no special VISE build any more.

Changes
- Needs VISE 0.5.0 or newer from letilav0/VISE: everything Ober took from the VISE 0.4.0-ober builds is in the
  official VISE since 0.5.0. Install it over the ober build.

Fixes
- A seated fare no longer gets off for want of a destination: the search goes on, wider, until one has a route.
- Destinations keep off only the last few, and only until the game or a save is loaded.
- Places the game has no route to are no longer drawn as destinations or pickups.

## 0.1.3

Fixes
- Fares at a house with only a mailbox walk off, also where the mailbox stands back from the street; before, they
  vanished at it or got stuck walking to it.
- Pickups: the shortest drive wins, so a fare close by behind a detour comes before one farther out.
- Bikes: a fare holding the seat for 2 seconds counts as seated.

## 0.1.2

Improvements
- Pickups close by: within 800 m first, 1.6 km at most in town.
- No waiting: the destination is chosen while you drive to the fare, the next pickup while you drive the fare;
  its route follows right after the drop-off.
- Fares wait where the game finds a walk to the street; fares at a house may come out of its door.
- Fares wait facing the street.
- Paid in cash before the story opens your BuckMe account.

Fixes
- Pickup and drop-off stops no longer lie in crossings.
- No more destinations or pickups without a road to them, and no long route search on a mountain.
- Fares find doors up stairs and round fences.
- Fares no longer vanish at a mailbox.
- Bikes: the fare mounts from their own side instead of walking round the bike.
- After a crash the fare waits until you are back on.

## 0.1.1

- Faster destination and pickup choice: a place the route planner cannot reach no longer makes the search try
  other starting points around the car again and again.
- Needs VISE 0.4.0-ober.2 (quieter log).

## 0.1.0

- First release: the Ober app, shifts in any road vehicle, fares at houses and places, pay and tips, voice lines,
  totals per save.
