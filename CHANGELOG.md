# Changelog

## 0.8.1

Changes
- On a rush ride your fare changes vehicles with you while there is time left.
- Debloated the ride offers after the last update.
- Switch to a smaller vehicle on the way to a pickup and fewer fares come along.
- Running out of fuel with a fare aboard ends the shift, like wrecking the vehicle.

Fixes
- On a getaway ride, police no longer react to your passengers once you have lost them.

## 0.8.0

New
- New ride type: getaway driver. Someone needs a pickup. Offered only in a vehicle with two free seats.
- Start a shift in the app at any time, on foot too. It is no longer tied to one car: change vehicles on the way to a fare without starting the shift again.
- On a getaway ride you can even change vehicles during the escape.

Changes
- Rides with several stops are gone.
- Rush and getaway rides come up more often. Decline one and the next offer is an ordinary ride.
- Fares behave better again, from getting in to finding their way at the destination.
- The app has a picture for every one of your most visited locations.
- A fare that does not fit your BuckMe account is paid in cash.

Fixes
- The Ober tile no longer opens the phone's settings. Thanks to neocromicon for reporting it.

## 0.7.0

New
- Normal rides now bring up to three fares to the same destination, depending on your vehicle.
- New ride type: group rides with several stops. Your fares get out at different places, and you get paid at each one.
- Fares pay more in an expensive car, your own or a stolen one.

Changes
- Rush rides give you less time.

Fixes
- Larger daily earnings no longer overlap the decorative route in the app.
- Fares walk straight to the door of their seat.
- New fares no longer look like the one you just dropped off.
- Fares find their way into buildings more often.

## 0.6.0

New
- Rush rides: now and then a fare is in a hurry. The clock runs from the moment you accept. In time the tip is bigger, too late there is none.
- The distance to your target now shows on the compass and at the marker in the world. Thanks to albert79711 for reporting that it was missing.
- Your own waypoint and the ride's route now show side by side.

Fixes
- Fares get into the car more smoothly, also when it rolls on.

## 0.5.1

New
- The app's Winning Streak card is now your average speed. It counts every finished ride from the moment the fare sits to the stop, waiting at lights included.

Changes
- Needs VISE 0.9.5 or newer.

Fixes
- Fares only use real, free seats. Without one no shift starts, and a running shift ends.
- A fare who reaches your car while you refuel waits at the door and gets in afterwards.
- Accepting a ride is no longer overridden by other prompts, such as eating.
- The app could stay on the phone over another screen.
- The app's splash screen is shorter and takes no input while it shows.
- The driver thanks only for a real tip.

## 0.5.0

New
- The Ober Driver app opens anywhere. A shift still starts at the wheel of the car you want to drive.
- Livelier fares, with a little more small talk.
- Fares lose patience when you keep them waiting.

Changes
- Better offers: loading a save no longer brings up the same ones every time.
- More room on foot while a fare is aboard.
- 1,372 points: removed unneeded ones and made others easier to reach.

Fixes
- Loading a save during a shift.
- Fares on their way to the door.

## 0.4.1

New
- The app in a new look: dark cards, grey icons and the photo of your most visited area.
- Fares greet you as they walk up to the car, some with a wave, and say goodbye once they are out.
- Pull a fare out of the car and the ride is over: they run, face you or fight you for the car.
- A fare whose ride breaks off takes out the phone and walks away.

Changes
- Needs VISE 0.9.0 or newer.
- Better performance.
- You have to stay closer to your car than before.
- A destroyed or lost car ends the shift. So does pulling a fare out.
- Only shots, explosions and fights scare a fare away. People running past no longer do.
- 1,375 points: one behind a guarded gate is out.
- The drop point list is now under CC BY 4.0: free to use, with credit. The code stays MIT.

Fixes
- The Ober Driver tile sometimes opened the plain Settings screen.
- Fares stood still when things blocked their way to the door.
- Fares stopped in a shop's doorway instead of going in.
- The route did not come back after setting and removing a waypoint in one look at the map.
- Some rides were shorter or longer than 0.5 to 7 km.

## 0.4.0

New
- 1,376 pickup and drop-off points, all set anew and spread over the whole map. They replace the old ones.
- Fares in the back slide over and get out on the side of their goal.
- More variety in what fares do where you drop them off.

Changes
- Rides from 0.5 to 7 km, and more of them lead out of town.
- Stop closer to the marker: within 9 m, before 15.
- A fare left too far behind costs you the ride, not the shift.
- Offers only come up while you sit in the car.

Fixes
- Opening the map no longer accepts an offer.
- At a petrol pump the offer waits until you are done.
- Fares no longer get in through the driver's door.
- Rides from some car parks found no destination.

## 0.3.0

New
- Own Ober Driver app, drawn into the phone: today's earnings, totals, records and one button for the shift.
- Ride offers with pickup and destination. Decline one, and the next follows.
- Turn indicators above the minimap on the way to the fare and to the destination (with the game's GPS Turn
  Indicators setting on).
- Fares act more like people in the game: better pathfinding to the car and back to the door, natural reactions to
  what happens around them.
- New stats: today, best run of rides in a row, most visited area.

Changes
- 2,280 pickup and drop-off points, all reachable from the street.
- Places and areas you just visited come up less often.
- Needs VISE 0.6.0 or newer.

Fixes
- Nothing happens to a ride while the game is paused.
- The route comes back once you remove your own map waypoint.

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
