--!strict
-- Ober Driver's drop point list, (c) 2026 armaku. Licence: CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/), not MIT
-- like the code. Use it, changed or not, but credit "Ober Driver by armaku" with a link to
-- https://github.com/armaku-mods/OberDriver on your mod page or in your README, and keep these lines.
-- Some positions: gtadb.org and all contributors, CC BY 4.0.
-- Drop points 4/4 of Ober, generated from the game's map data: by 500 m cell,
-- {kind (0 place, 1 house, 2 house with only a mailbox, 3 place and 4 house without a door near enough,
-- 5 house without a door; 2-4 pickups only), stop x, y, z, heading, door x, y, z, area[, name label (0 for
-- a house)[, gate {x, y, z, metres to the stop} or 0[, back {x, y, z}, {{spot x, y, z, heading, scenario}}, 1 when the back
-- point was set by hand (kind 5)[, where a fare waits at a pickup {x, y, z}[, label of the longer name[, the
-- stop's traffic + 1: 1 car park or lane, 3 main road, else a street[, 1 when the nav mesh does not lead through
-- the door: the fare does something outside]]]]]]]
-- (decimetres, degrees). The gate: for a stop on a lane or lot the street node Ober's ride search plans from
-- and to (simulated routes know no lanes); the GPS route on the map goes to the stop itself.
return {
    [300004] = {{1,15606,20441,37,190,15293,20313,81,17,0,0,0,0,0,{15583,20427,38},0,3},{0,15288,20958,49,304,15392,20881,54,17,0x21029D22,0,0,0,0,{15306,20939,49},0,3},{0,17246,21372,34,51,17307,21529,38,35,0x74BF29E2,{17098,21126,24,35},0,0,0,{17265,21389,35},0,1},{0,16500,23742,23,190,16642,23808,32,35,0x1272F40C,{16336,23489,18,31},0,0,0,{16521,23766,25},0,1},{0,16847,22724,80,4,16916,22728,81,35,0x560EC869,{16638,22419,25,71},0,0,0,{16872,22727,80},0,1}},
    [400001] = {{0,20261,9547,25,0,20382,9646,32,49,0xEDA4FE3E,{20280,9335,22,22},0,0,0,{20273,9618,31},0,1}},
    [400002] = {{5,20989,10017,23,270,21240,10020,24,49,0x2625203A,{20280,9335,22,144},{21240,10020,24},{{21358,10005,23,242,0xC6315488},{21133,10136,23,163,0xA98783F1},{21107,9970,23,233,0xA98783F1}},1,{21028,10039,23}}},
} :: { [number]: { { any } } }
