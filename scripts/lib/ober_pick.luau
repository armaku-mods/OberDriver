--!strict
-- Where fares wait and where they go: drop points that the game's route planner reaches by car.

local Drops = require("ober_drops")
local U = require("ober_util")

export type Point = { x: number, y: number, z: number }
export type Yard = Drops.Yard
export type Door = Drops.Door
export type Place = { name: string, x: number, y: number, z: number, front: Door?, door: Door?, home: boolean?,
    area: number?, label: number?, yard: Drops.Yard?, gate: Point?, gate_m: number?, wait: Point?, long: number?,
    traffic: number?, no_way_in: boolean?, rush: number?, hangs: boolean?, heading: number?, inside: Drops.Inside?,
    hideouts: { [string]: boolean }? }

local M = {}

local call, log, distance = U.call, U.log, U.distance

-- 1 = any road; with 0 the search kept to main roads.
local NODE_FLAGS = 1
local RECENT_KEY = "ober_recent"
-- Freshness is soft, never a lock: hard locks run a town dry.
local DAY = 24 * 60
local SPOT_RADIUS, SPOT_HEAT = 60, 20
local ZONE_RADIUS, ZONE_HEAT = 250, 3
local AWAY_FROM_PICKUP = 400
local DROP_END_MAX = 50
local DETOUR_MIN, DETOUR_MAX = 1.05, 1.6

-- GET_CLOSEST_VEHICLE_NODE_WITH_HEADING searches 25 m only: most points away from a road find nothing.
local function closest_node(p: Point): Point?
    local out, heading = buffer.create(16), buffer.create(4)
    local ok, found = call("PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING", "v3,buf,buf,i32->b", p.x, p.y, p.z, out,
        heading, NODE_FLAGS)
    if not ok or not found then
        return nil
    end
    return { x = buffer.readf32(out, 0), y = buffer.readf32(out, 4), z = buffer.readf32(out, 8) }
end

-- A node on a car park or a private link plans only empty routes: a choice moves on to the next start.
local START_RINGS, START_DIRS, START_APART = { 40, 120, 300 }, 8, 10
local function add_start(out: { Point }, q: Point?)
    if q == nil then
        return
    end
    for _, o in out do
        if distance(o, q) < START_APART then
            return
        end
    end
    table.insert(out, q)
end

local function ring_starts(out: { Point }, from: Point, radius: number)
    local ring: { Point } = {}
    for i = 0, START_DIRS - 1 do
        local a = i / START_DIRS * 2 * math.pi
        local q = closest_node({ x = from.x + radius * math.cos(a), y = from.y + radius * math.sin(a), z = from.z })
        if q ~= nil then
            table.insert(ring, q)
        end
    end
    table.sort(ring, function(a: Point, b: Point): boolean
        return distance(a, from) < distance(b, from)
    end)
    for _, q in ring do
        add_start(out, q)
    end
end

function M.on_roads(from: Point): boolean
    return closest_node(from) ~= nil
end

local function start_nodes(from: Point): { Point }
    local out: { Point } = {}
    add_start(out, closest_node(from))
    ring_starts(out, from, START_RINGS[1])
    if #out == 0 then
        table.insert(out, from)
    end
    return out
end

local SPOT_FAR, SPOT_RISE = 25, 2
-- GET_SAFE_COORD_FOR_PED flags: only pavement 1, not interior 4, not water 8.
local PAVEMENT_FLAGS = 1 + 4 + 8
local WALKABLE_FLAGS = 4 + 8
local OFF_ROAD_STEP, OFF_ROAD_FAR, OFF_ROAD_MIN = 5, 6, 1

local function safe_coord(aim: Point, flags: number): Point?
    local out = buffer.create(16)
    local ok, found = call("PATH::GET_SAFE_COORD_FOR_PED", "v3,b,buf,i32->b", aim.x, aim.y, aim.z, true, out, flags)
    if not ok or not found then
        return nil
    end
    return { x = buffer.readf32(out, 0), y = buffer.readf32(out, 4), z = buffer.readf32(out, 8) }
end

-- The pavement search also returns zebra crossings, which lie on the road.
local function on_road(q: Point): boolean
    local ok, yes = call("PATH::IS_POINT_ON_ROAD", "v3->b", q.x, q.y, q.z)
    return ok and yes == true
end

function M.pavement(aim: Point): Point?
    for _, flags in { PAVEMENT_FLAGS, WALKABLE_FLAGS } do
        local q = safe_coord(aim, flags)
        if q ~= nil then
            if not on_road(q) then
                return q
            end
        end
    end
    return nil
end

local function toward(from: Point, to: Point, step: number): Point
    local d = distance(from, to)
    if d <= 1 then
        return { x = from.x, y = from.y, z = from.z }
    end
    local k = math.min(step, d) / d
    return { x = from.x + (to.x - from.x) * k, y = from.y + (to.y - from.y) * k, z = from.z }
end

-- Never past the kerb toward the place: yards and lots may be fenced.
function M.fare_spot(p: Place, last: boolean): Point?
    local function note(text: string)
        if last then
            log(text)
        end
    end
    local front = p.front
    local aim: Point = { x = p.x, y = p.y, z = p.z }
    local c = safe_coord(aim, PAVEMENT_FLAGS)
    if c ~= nil then
        local q = c :: Point
        -- At the stop's height or at the entrance's (a shop a few steps up from the road).
        local level = math.abs(q.z - p.z) <= SPOT_RISE or (front ~= nil and math.abs(q.z - (front :: Point).z) <= SPOT_RISE)
        local road = on_road(q)
        if distance(q, p) <= SPOT_FAR and level and not road then
            return q
        end
        note(string.format("pavement %.1f %.1f %.1f %s", q.x, q.y, q.z,
            if road then "on the road (a crossing)" else "too far from the kerb point"))
    end
    if front == nil then
        note("no pavement at the pickup")
        return nil
    end
    local f = front :: Point
    local step = math.min(OFF_ROAD_STEP, distance(p, f) * 0.5)
    local off = toward(p, f, step)
    local w = safe_coord(off, WALKABLE_FLAGS)
    if w ~= nil then
        local q = w :: Point
        local dx, dy = f.x - p.x, f.y - p.y
        local len = math.sqrt(dx * dx + dy * dy)
        local ahead = if len > 0 then ((q.x - p.x) * dx + (q.y - p.y) * dy) / len else 0
        if distance(q, off) <= OFF_ROAD_FAR and ahead >= OFF_ROAD_MIN and math.abs(q.z - p.z) <= SPOT_RISE + 1 then
            log(string.format("no pavement: the fare waits toward the entrance at %.1f %.1f %.1f", q.x, q.y, q.z))
            return q
        end
        note(string.format("no pavement, walkable spot %.1f %.1f %.1f unfit (%.1f m past the kerb)", q.x, q.y, q.z, ahead))
    else
        note("no pavement and no walkable spot toward the entrance")
    end
    return nil
end

type Mark = { x: number, y: number, z: number, t: number }
local marks: { Mark } = {}

local SAME_POINT = 5
-- Also in a wider search: else a ride goes to the place just dropped at.
local function used_today(p: Point): boolean
    for _, m in marks do
        if U.game_minutes - m.t < DAY and distance(p, m) < SAME_POINT then
            return true
        end
    end
    return false
end

local function freshness(p: Point, radius: number, strength: number): number
    local heat = 0
    for _, m in marks do
        local age = U.game_minutes - m.t
        if age < DAY then
            local d = distance(p, m)
            if d < SAME_POINT then
                return 0
            end
            if d < radius then
                heat += 1 - age / DAY
            end
        end
    end
    return 1 / (1 + strength * heat)
end

-- Part of the random seed: scripts have no wall clock.
M.session = 0
local SESSION_KEY = "ober_session"

function M.load_saved()
    -- A key older versions left behind.
    pcall(vise.storage.remove, RECENT_KEY)
    local oks, n = pcall(vise.storage.get, SESSION_KEY)
    M.session = (if oks and type(n) == "number" then n else 0) + 1
    pcall(vise.storage.set, SESSION_KEY, M.session)
    -- A key older versions left behind.
    pcall(vise.storage.remove, "ober_noroute")
end

function M.mark(p: Point)
    table.insert(marks, { x = p.x, y = p.y, z = p.z, t = U.game_minutes })
end

function M.forget_marks()
    marks = {}
end

type Round = { min: number, max: number, route: number }
local PICKUP_ROUNDS: { Round } = {
    { min = 200, max = 800, route = 1000 },
    { min = 200, max = 1200, route = 1800 },
    { min = 200, max = 1600, route = 2400 },
    { min = 300, max = 3000, route = 4500 },
    { min = 300, max = 5000, route = 7500 },
}
M.PICKUP_MIN = PICKUP_ROUNDS[1].min
local PICKUPS_PER_ROUND = 8
local POOL_MIN = 6
local with_homes = true

-- Many houses have their door in the building model: the data gives only the mailbox, so a yard point stands in.
local YARD_STEP, YARD_SIDE_MIN = 12, 0.3
local function yard_door(d: Drops.Drop): Door?
    local h = math.rad(d.heading)
    local sx, sy = math.cos(h), math.sin(h)
    local side = (d.door.x - d.x) * sx + (d.door.y - d.y) * sy
    if math.abs(side) < YARD_SIDE_MIN then
        return nil
    end
    local k = if side > 0 then YARD_STEP else -YARD_STEP
    return { x = d.x + sx * k, y = d.y + sy * k, z = d.z }
end

local function door_of(d: Drops.Drop): Door
    if d.mailbox then
        return yard_door(d) or d.door
    end
    return d.door
end

-- Points whose route loaded empty (none ever filled later): skipped for the rest of the session.
local dead: { [string]: boolean } = {}
local function key(p: Point): string
    return string.format("%.0f,%.0f", p.x, p.y)
end
function M.skip(p: Point)
    dead[key(p)] = true
end

-- Drop points (houses and places of the map data, at the kerb of a mainland road) in a ring, not known to have no
-- route, fresh ones first (freshness by marks within `radius`, none with 0), as places of the pick; `away` keeps
-- them off a point (the pickup). Also how many lay in the ring and how many were set aside as not fresh. `rush`: only
-- the places a rush ride goes to; `only`: only the rows it is true for.
local function drop_candidates(from: Point, lo: number, hi: number, count: number, radius: number, strength: number,
    away: Point?, place_weight: number, home_weight: number?, with_door: boolean?, rush: boolean?, only: Drops.Only?,
    few: boolean?): ({ Place }, number, number)
    local drops, total, hot = Drops.sample(from, lo, hi, count, home_weight or 1, place_weight,
        function(d: Drops.Drop): number
            if dead[key(d)] and not few or (away ~= nil and distance(d, away :: Point) <= AWAY_FROM_PICKUP)
                or (with_door and d.pickup_only) then
                return 0
            end
            return if radius > 0 then freshness(d, radius, strength) elseif used_today(d) then 0 else 1
        end, rush, only)
    local out: { Place } = {}
    for _, d in drops do
        table.insert(out, { name = d.name, x = d.x, y = d.y, z = d.z, front = door_of(d),
            door = if d.home and not d.mailbox then d.door else nil, home = d.home, area = d.area, label = d.label,
            yard = d.yard, gate = d.gate, gate_m = d.gate_m, wait = d.wait, long = d.long,
            traffic = d.traffic, no_way_in = d.no_way_in, rush = d.rush, hangs = d.hangs, heading = d.heading,
            inside = d.inside, hideouts = d.hideouts })
    end
    return out, total, hot
end

-- Pickup candidates of one round: places weigh more (walkers there, whose outfit a spawned fare takes). `hangs`: only places where
-- people stand about together; they are few, so a round with a single one counts.
local function pickups(from: Point, count: number, round: number, hangs: boolean): { Place }
    local r = PICKUP_ROUNDS[round]
    local out, total, hot = drop_candidates(from, r.min, r.max, count, SPOT_RADIUS, SPOT_HEAT, nil, 3,
        if with_homes then 1 else 0, nil, nil, if hangs then Drops.hangs else nil)
    if hangs then
        log(string.format("pickup search where people stand about (%d-%d m): %d of %d (%d drawn not fresh)", r.min, r.max, #out, total, hot))
        return out
    end
    if total < POOL_MIN and round < #PICKUP_ROUNDS then
        log(string.format("pickup search (%d-%d m): %d points, under %d: the next round", r.min, r.max, total, POOL_MIN))
        return {}
    end
    log(string.format("pickup search (%d-%d m): %d of %d (%d drawn not fresh)", r.min, r.max, #out, total, hot))
    return out
end

-- `rush`: the places are few, so every straight distance a rush ride's route can have, not a ring for one length.
local WIDE_MIN, WIDE_MAX = 300, 3000
local function destinations(from: Point, wish: number, pickup: Point?, count: number, skip: { [string]: boolean },
    wide: boolean, rush: boolean): { Place }
    local lo, hi = wish / DETOUR_MAX, wish / DETOUR_MIN
    if rush then
        lo, hi = M.RUSH_MIN / DETOUR_MAX, M.RIDE_MAX / DETOUR_MIN
    elseif wide then
        lo, hi = WIDE_MIN, math.max(WIDE_MAX, hi)
    end
    local fit, total, hot = drop_candidates(from, lo, hi, count * 2, if wide then 0 else ZONE_RADIUS, ZONE_HEAT,
        pickup, 1, 1, true, rush)
    local out: { Place } = {}
    for _, p in fit do
        local key = string.format("%d,%d", math.floor(p.x), math.floor(p.y))
        if #out < count and not skip[key] then
            skip[key] = true
            table.insert(out, p)
        end
    end
    if rush then
        log(string.format("destination search for a rush ride: %d places within %.1f to %.1f km, %d taken (%d drawn not fresh)",
            total, lo / 1000, hi / 1000, #out, hot))
    else
        log(string.format("destination search%s: %d drop points fit %.1f km, %d taken (%d drawn not fresh)",
            if wide then " (wider)" else "", total, wish / 1000, #out, hot))
    end
    return out
end

-- The game's simulated routes, as its scripts use them: nothing shows on the map while candidates are checked.
local BATCH = 4
local ROUTE_TIMEOUT = 4.0
local EMPTY_WAIT = 1.5
local SAMPLES = 24
local live: { [number]: boolean } = {}
local sim_works = false
local sim_misses = 0
local SIM_GIVE_UP = 6

local function sim_delete(id: number)
    if live[id] then
        live[id] = nil
        call("PATH::_SIMULATED_ROUTE_DELETE", "i32->", id)
    end
end

function M.release_routes()
    local ids = {}
    for id in live do
        table.insert(ids, id)
    end
    for _, id in ids do
        sim_delete(id)
    end
end

local refused_at: number? = nil
local function sim_create(s: Point, q: Point): (number?, boolean)
    local ok, id = call("PATH::_SIMULATED_ROUTE_CREATE", "v3,v3->i32", s.x, s.y, s.z, q.x, q.y, q.z)
    if not ok or type(id) ~= "number" then
        return nil, false
    end
    if id == -1 then
        if refused_at == nil and next(live) == nil then
            refused_at = U.clock
            log("no place for a route: the game's are all taken, asked again every tick")
        end
        return nil, true
    end
    if refused_at ~= nil then
        log(string.format("a place for a route again after %.1f s", U.clock - (refused_at :: number)))
        refused_at = nil
    end
    live[id] = true
    return id, false
end

local function sim_point(id: number, t: number): Point?
    local at, dir = buffer.create(16), buffer.create(16)
    local ok = call("PATH::_SIMULATED_ROUTE_GET_COORD_AND_DIRECTION", "i32,f32,buf,buf->", id, t, at, dir)
    if not ok then
        return nil
    end
    local q = { x = buffer.readf32(at, 0), y = buffer.readf32(at, 4), z = buffer.readf32(at, 8) }
    if q.x == 0 and q.y == 0 then
        return nil
    end
    return q
end

type Probe = { p: Place, id: number?, t: number, state: string, len: number, eta: number, end_gap: number,
    loaded_at: number? }

-- The "ETA" is the route's length in metres. The route ends at the gates: the lanes to the stops are added.
local function measure(pr: Probe, from: Point, beyond: number)
    local id = pr.id :: number
    local ok, eta = call("PATH::SIMULATED_ROUTE_GET_ETA", "i32->f32", id)
    pr.eta = if ok and type(eta) == "number" then eta else -1
    local steps = if pr.eta > 0 then 1 else SAMPLES
    local pts: { Point } = {}
    for i = 0, steps do
        local q = sim_point(id, i / steps)
        if q ~= nil then
            table.insert(pts, q)
        end
    end
    local len = 0
    for i = 2, #pts do
        local a, b = pts[i - 1], pts[i]
        len += math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2)
    end
    pr.len = if pr.eta > 0 then pr.eta else len
    if pr.len > 0 then
        pr.len += beyond + (pr.p.gate_m or 0)
    end
    pr.end_gap = -1
    if #pts >= 2 then
        local a, b = pts[1], pts[#pts]
        local e = if distance(a, from) > distance(b, from) then a else b
        -- A stop on a lane or lot: the route ends at its gate.
        pr.end_gap = distance(e, pr.p.gate or pr.p)
    end
end

export type Options = {
    lo: number,
    hi: number,
    wish: number,
    ratio_max: number,
    end_max: number,
    rounds: number,
    refill: (number) -> { Place },
    hi_of: ((number) -> number)?,
    few: boolean?,
    len_min: number?,
    len_max: number?,
    best_first: boolean,
    checked_only: boolean?,
}

export type Choice = {
    what: string,
    from: Point,
    from_m: number,
    start: Point,
    starts: { Point },
    start_i: number,
    ring_i: number,
    -- Once a route from this start has loaded with points, empty ones are the goal's fault.
    start_ok: boolean,
    start_empty: { Place },
    retried: { [string]: boolean },
    o: Options,
    round: number,
    list: { Place },
    next_i: number,
    probes: { Probe },
    best: Place?,
    best_len: number,
    seen: { Place },
    result: Place?,
    length: number?,
    done: boolean,
}

local function choice(what: string, from: Point, o: Options): Choice
    -- No route plans from a lane or lot: its gate.
    local gate = (from :: any).gate
    local starts = start_nodes(gate or from)
    return { what = what, from = from, from_m = if gate ~= nil then (from :: any).gate_m or 0 else 0, start = starts[1], starts = starts, start_i = 1, ring_i = 1, start_ok = false,
        start_empty = {}, retried = {}, o = o, round = 0, list = {}, next_i = 1, probes = {}, best = nil, best_len = 0,
        seen = {}, result = nil, length = nil, done = false }
end

local function fallback(c: Choice): Place?
    for _, p in c.seen do
        if not dead[key(p)] then
            return p
        end
    end
    return nil
end

local function finish(c: Choice, p: Place?, len: number?, why: string)
    for _, pr in c.probes do
        if pr.id ~= nil then
            sim_delete(pr.id :: number)
        end
    end
    c.probes = {}
    c.result, c.length, c.done = p, len, true
    log(string.format("%s: %s (%s)", c.what, if p ~= nil then p.name else "none", why))
end

function M.cancel(c: Choice?)
    if c ~= nil and not c.done then
        finish(c, nil, nil, "cancelled")
    end
end

-- The pickup: the first candidate, nearest rounds first, whose route ends at it without a long detour (a highway
-- or the far side of water); none when no drop point lies within 5 km or no start around the cab plans a route (an
-- unchecked pickup may have no walk for the fare at all). `hangs`: a place where people stand about together, in the first two
-- rounds only and never over a longer route than theirs (1.8 km).
local HANGS_ROUNDS = 2
function M.pickup_choice(from: Point, homes: boolean, hangs: boolean?): Choice
    with_homes = homes
    if not homes then
        log("no outfit donor yet: pickups at places only")
    end
    -- The player drives a pickup's route: its length alone counts, not how far it strays from the straight line.
    local function refill(round: number): { Place }
        return pickups(from, PICKUPS_PER_ROUND, round, hangs == true)
    end
    local function hi_of(round: number): number
        return PICKUP_ROUNDS[round].route
    end
    return choice("pickup", from, { lo = 0, hi = math.huge, wish = 500, ratio_max = math.huge, end_max = 150,
        rounds = if hangs then HANGS_ROUNDS else #PICKUP_ROUNDS, len_max = if hangs then PICKUP_ROUNDS[HANGS_ROUNDS].route else nil,
        checked_only = hangs, best_first = true, refill = refill, hi_of = hi_of })
end

M.RIDE_MIN, M.RIDE_MAX = 500, 7000
M.RUSH_MIN = 3000

function M.destination_choice(from: Point, wish: number, pickup: Point?, lo: number, hi: number, wide: boolean?,
    floor: number?, rush: boolean?): Choice
    local skip: { [string]: boolean } = {}
    local w, r = wide == true, rush == true
    local shortest = if r then M.RUSH_MIN else M.RIDE_MIN
    lo, hi = math.max(lo, shortest), math.min(hi, M.RIDE_MAX)
    return choice(if r then "rush destination" else "destination", from, { lo = lo, hi = hi, wish = wish, ratio_max = 2.2,
        end_max = 250, len_min = math.max(shortest, floor or 0), len_max = M.RIDE_MAX,
        rounds = if w then 4 else 3, checked_only = true, best_first = w,
        refill = function(_round: number): { Place }
            return destinations(from, wish, pickup, if w then 12 else 8, skip, w, r)
        end })
end

-- A stop of a ride with several (ober_stops): a house one can go in at whose route from `from` is lo..hi long, never another length,
-- and whose place `fits`.
local STOPS_PER_ROUND, STOP_ROUNDS = 6, 2
function M.stop_choice(from: Point, lo: number, hi: number, fits: (Point) -> boolean): Choice
    local had: { [string]: boolean } = {}
    local function only(row: { any }): boolean
        if not Drops.home_with_door(row) then
            return false
        end
        local p = { x = row[2] / 10, y = row[3] / 10, z = row[4] / 10 }
        return not had[key(p)] and fits(p)
    end
    return choice("stop", from, { lo = lo, hi = hi, wish = (lo + hi) / 2, ratio_max = 2.2, end_max = 250, len_min = lo, len_max = hi,
        rounds = STOP_ROUNDS, checked_only = true, best_first = false,
        refill = function(_round: number): { Place }
            local out, total, hot = drop_candidates(from, lo / DETOUR_MAX, hi / DETOUR_MIN, STOPS_PER_ROUND, ZONE_RADIUS, ZONE_HEAT, nil, 0, 1,
                true, nil, only)
            for _, p in out do
                had[key(p)] = true
            end
            log(string.format("stop search: %d houses fit %.1f to %.1f km, %d taken (%d drawn not fresh)", total, lo / 1000, hi / 1000, #out, hot))
            return out
        end })
end

local SHOP_ROUNDS: { Round } = {
    { min = 600, max = 1600, route = 2400 },
    { min = 600, max = 3000, route = 4500 },
    { min = 200, max = 3000, route = 4500 },
}
local last_shop: string? = nil
function M.shop_done(p: Point?)
    last_shop = if p ~= nil then key(p) else nil
end

function M.shop_choice(from: Point): Choice
    local function only(row: { any }): boolean
        return Drops.robbed(row) and key({ x = row[2] / 10, y = row[3] / 10, z = 0 }) ~= last_shop
    end
    return choice("shop", from, { lo = 0, hi = math.huge, wish = 500, ratio_max = math.huge, end_max = 150, rounds = #SHOP_ROUNDS, checked_only = true,
        best_first = true, few = true,
        hi_of = function(round: number): number
            return SHOP_ROUNDS[round].route
        end,
        refill = function(round: number): { Place }
            local r = SHOP_ROUNDS[round]
            local out, total, hot = drop_candidates(from, r.min, r.max, PICKUPS_PER_ROUND, SPOT_RADIUS, SPOT_HEAT, nil, 1, 1, nil, nil, only, true)
            log(string.format("shop search (%d-%d m): %d of %d (%d drawn not fresh)", r.min, r.max, #out, total, hot))
            return out
        end })
end

local HOUSE_WISH, HOUSE_MOST = 4000, 5000
local HOUSES: { { lo: number, hi: number, least: number } } = { { lo = 3500, hi = 4500, least = 3000 }, { lo = 3000, hi = 5000, least = 2500 },
    { lo = 2000, hi = 5000, least = 2000 }, { lo = 1000, hi = 5000, least = 1000 } }
local ELSEWHERE, OWN = 2, 3
function M.house_choice(from: Point, try: number, area: number, own: { [string]: boolean }?): Choice
    local band = HOUSES[math.min(try, #HOUSES)]
    local had: { [string]: boolean } = {}
    local function only(row: { any }): boolean
        return Drops.hideout(row) and (own == nil or try > OWN or own[Drops.key(row)] == true) and not had[key({ x = row[2] / 10, y = row[3] / 10, z = 0 })] and (try > ELSEWHERE or area == 0 or row[9] ~= area)
    end
    return choice("house", from, { lo = band.lo, hi = band.hi, wish = HOUSE_WISH, ratio_max = 2.2, end_max = 250, len_min = band.least, len_max = HOUSE_MOST, rounds = 3,
        checked_only = true, best_first = false, few = true,
        refill = function(_round: number): { Place }
            local out, total, hot = drop_candidates(from, band.lo / DETOUR_MAX, band.hi / DETOUR_MIN, PICKUPS_PER_ROUND, ZONE_RADIUS, ZONE_HEAT, nil, 0, 1,
                true, nil, only, true)
            for _, p in out do
                had[key(p)] = true
            end
            log(string.format("house search %d: %d fit %.1f to %.1f km, %d taken (%d drawn not fresh)", try, total, band.lo / 1000, band.hi / 1000, #out, hot))
            return out
        end })
end

local ABOUT, ABOUT_LO, ABOUT_HI = 2900, 1800, 3500
local NEAREST_LO, NEAREST_HI, ALL = 1000, 30000, 200
function M.house_about(from: Point, own: { [string]: boolean }?): Place?
    local function mine(row: { any }): boolean
        return Drops.hideout(row) and own ~= nil and own[Drops.key(row)] == true
    end
    for _, r in { { lo = ABOUT_LO, hi = ABOUT_HI, wish = ABOUT, only = mine }, { lo = ABOUT_LO, hi = ABOUT_HI, wish = ABOUT, only = Drops.hideout },
        { lo = NEAREST_LO, hi = NEAREST_HI, wish = 0, only = Drops.hideout } } do
        local best: Place?, off = nil, math.huge
        for _, p in drop_candidates(from, r.lo, r.hi, ALL, 0, 0, nil, 0, 1, true, nil, r.only) do
            local d = math.abs(distance(p, from) - r.wish)
            if d < off then
                best, off = p, d
            end
        end
        if best ~= nil then
            return best
        end
    end
    return nil
end

local function judge(c: Choice, pr: Probe): boolean
    local p = pr.p
    local straight = distance(p, c.from)
    if pr.state ~= "ok" then
        log(string.format("%s candidate %s at %.0f %.0f: no route (%.1f km straight)", c.what, p.name, p.x, p.y,
            straight / 1000))
        return false
    end
    local lanes = if pr.len > 0 then c.from_m + (p.gate_m or 0) else 0
    log(string.format("%s candidate %s at %.0f %.0f: route %.1f km (straight %.1f km, ends %.0f m from it%s)", c.what,
        p.name, p.x, p.y, pr.len / 1000, straight / 1000, pr.end_gap,
        if lanes > 0 then string.format(", %.0f m of it off the planner's roads", lanes) else ""))
    -- A route that loads empty goes nowhere (places off the road network).
    if pr.len <= 0 then
        log(string.format("  empty route to %.1f %.1f %.1f from %.1f %.1f %.1f", p.x, p.y, p.z, c.start.x, c.start.y,
            c.start.z))
        return false
    end
    -- A drop point is at the kerb: a route ending far off it stops at a track the planner cannot take.
    local end_max = math.min(c.o.end_max, DROP_END_MAX)
    if pr.end_gap < 0 or pr.end_gap > end_max then
        return false
    end
    if straight > 200 and pr.len / straight > c.o.ratio_max then
        return false
    end
    if pr.len >= c.o.lo and pr.len <= c.o.hi then
        return true
    end
    if pr.len < (c.o.len_min or 0) or pr.len > (c.o.len_max or math.huge) then
        return false
    end
    if c.best == nil or math.abs(pr.len - c.o.wish) < math.abs(c.best_len - c.o.wish) then
        c.best, c.best_len = p, pr.len
    end
    return false
end

-- Empties from a start not yet proven are the start's fault: the next start plans those goals again.
local START_EMPTY_MAX, START_GIVE_UP, FEW_STARTS = 2, 4, 5

local function next_start(c: Choice): boolean
    while c.start_i >= #c.starts and c.ring_i < #START_RINGS do
        c.ring_i += 1
        local had = #c.starts
        ring_starts(c.starts, c.from, START_RINGS[c.ring_i])
        log(string.format("  starts used up: ring of %d m adds %d", START_RINGS[c.ring_i], #c.starts - had))
    end
    if c.start_i >= #c.starts then
        return false
    end
    local again = c.start_empty
    for _, q in again do
        c.retried[key(q)] = true
    end
    for _, pr in c.probes do
        if pr.id ~= nil then
            sim_delete(pr.id :: number)
        end
        table.insert(again, pr.p)
    end
    for i = c.next_i, #c.list do
        table.insert(again, c.list[i])
    end
    c.probes, c.list, c.next_i, c.start_empty = {}, again, 1, {}
    c.start_i += 1
    local s = c.starts[c.start_i]
    log(string.format("  start %.1f %.1f %.1f plans only empty routes: next start %.1f %.1f %.1f (%.0f m away)",
        c.start.x, c.start.y, c.start.z, s.x, s.y, s.z, distance(s, c.from)))
    c.start = s
    return true
end

local function empty_route(c: Choice, p: Place): boolean
    if c.o.few then
        if c.start_ok then
            return false
        end
        table.insert(c.start_empty, p)
        if #c.probes > 0 or c.next_i <= #c.list then
            return false
        end
        return c.start_i >= FEW_STARTS or not next_start(c)
    end
    if c.start_ok or c.retried[key(p)] then
        M.skip(p)
        return false
    end
    table.insert(c.start_empty, p)
    if #c.start_empty < START_EMPTY_MAX or next_start(c) then
        return false
    end
    return #c.start_empty >= START_GIVE_UP
end

function M.choose_tick(c: Choice, dt: number)
    if c.done then
        return
    end
    if c.next_i > #c.list and #c.probes == 0 then
        local hi_of = c.o.hi_of
        if c.round >= c.o.rounds or (c.o.best_first and c.best ~= nil
            and (hi_of == nil or c.best_len <= (hi_of :: (number) -> number)(c.round + 1))) then
            if c.best ~= nil then
                finish(c, c.best, c.best_len, string.format("closest route %.1f km", c.best_len / 1000))
            else
                if c.o.checked_only then
                    finish(c, nil, nil, "no candidate has a route")
                else
                    finish(c, fallback(c), nil, "no route fits, unchecked")
                end
            end
            return
        end
        c.round += 1
        c.list, c.next_i = c.o.refill(c.round), 1
        if c.o.hi_of ~= nil then
            c.o.hi = (c.o.hi_of :: (number) -> number)(c.round)
        end
        for _, p in c.list do
            table.insert(c.seen, p)
        end
        return
    end
    if not sim_works and sim_misses >= SIM_GIVE_UP then
        local p = c.list[c.next_i] or fallback(c)
        finish(c, p, nil, "route planner off this session")
        return
    end
    while #c.probes < BATCH and c.next_i <= #c.list do
        local p = c.list[c.next_i]
        if dead[key(p)] and not c.o.few then
            c.next_i += 1
            continue
        end
        local id, refused = sim_create(c.start, p.gate or p)
        if refused then
            break
        end
        c.next_i += 1
        table.insert(c.probes, { p = p, id = id, t = 0, state = if id ~= nil then "wait" else "none", len = 0,
            eta = -1, end_gap = -1 })
    end
    for _, pr in c.probes do
        if pr.state == "wait" then
            pr.t += dt
            local _, loaded = call("PATH::SIMULATED_ROUTE_IS_LOADED", "i32->b", pr.id)
            if loaded == true then
                measure(pr, c.from, c.from_m)
                -- Loaded but empty: given EMPTY_WAIT to fill.
                pr.loaded_at = pr.loaded_at or pr.t
                if pr.len > 0 or pr.t - (pr.loaded_at :: number) > EMPTY_WAIT then
                    if pr.len > 0 and pr.t - (pr.loaded_at :: number) > 0 then
                        log(string.format("route to %s filled %.1f s after it loaded", pr.p.name,
                            pr.t - (pr.loaded_at :: number)))
                    end
                    pr.state = "ok"
                    sim_works = true
                end
            elseif pr.t > ROUTE_TIMEOUT then
                pr.state = "none"
                sim_misses += 1
            end
        end
    end
    while #c.probes > 0 and c.probes[1].state ~= "wait" do
        local pr = table.remove(c.probes, 1) :: Probe
        if pr.id ~= nil then
            sim_delete(pr.id :: number)
        end
        if pr.state == "none" and pr.id == nil then
            sim_misses += 1
        end
        if pr.state == "ok" and pr.len > 0 and not c.start_ok then
            c.start_ok = true
            for _, q in if c.o.few then {} else c.start_empty do
                M.skip(q)
            end
            c.start_empty = {}
        end
        if judge(c, pr) then
            finish(c, pr.p, if pr.len > 0 then pr.len else nil, "route fits")
            return
        end
        if pr.state == "ok" and pr.len <= 0 and empty_route(c, pr.p) then
            finish(c, nil, nil, "no start plans a route")
            return
        end
    end
end

return M
