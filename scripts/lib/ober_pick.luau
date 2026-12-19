--!strict
-- Where fares wait and where they go: drop points of the map data (houses and places, each at the kerb of its
-- road), fresh ones first. Every pick has to be reachable by car: the game's route planner (simulated
-- routes, nothing shows on the map) has to find a route that ends at it without a long detour, and the route's
-- length is the ride's length.

local Drops = require("ober_drops")
local U = require("ober_util")

export type Point = { x: number, y: number, z: number }
-- `front`: for a pickup at a place, the place itself (the kerb point is x, y, z); for a drop point its door.
-- `door`: a house's door as the map data gives it, nil when that is only its mailbox (then `front` is a yard
-- point, a guess). `yard`: a house without a door (its fare goes to a spot on the lot or behind it). `name` is for
-- the log only.
export type Yard = Drops.Yard
export type Place = { name: string, x: number, y: number, z: number, front: Point?, door: Point?, home: boolean?,
    area: number?, label: number?, yard: Drops.Yard?, gate: Point?, gate_m: number?, wait: Point?, long: number?,
    traffic: number?, no_way_in: boolean? }

local M = {}

type Call = (string, string, ...any) -> (boolean, ...any)
local call: Call = function(_name: string, _sig: string, ...: any): (boolean, ...any)
    return false
end
local log: (string) -> () = function(_text: string) end

function M.init(c: Call, l: (string) -> ())
    call = c
    log = l
end

-- Node search flags (1 = any road): with 0 the search returned a highway node and none near an airport.
local NODE_FLAGS = 1
local RECENT_KEY = "ober_recent"
-- Freshness, this game and save only, never a lock: each pickup offered and each drop-off marks its spot with the
-- game time. A pickup near a mark (the same spot) and a destination near marks (the same part of town: a hot zone,
-- hotter with each mark) are drawn less often, back to normal over one game day (~2 h of real time), and still
-- drawn when too few others are left. Hard locks ran a town dry (15 x 250 m: 1 of 99 pickups left; a seated fare got
-- off for want of a destination).
local DAY = 24 * 60
local SPOT_RADIUS, SPOT_HEAT = 60, 20
local ZONE_RADIUS, ZONE_HEAT = 250, 3
local AWAY_FROM_PICKUP = 400
local DROP_END_MAX = 50
-- Road distance over straight distance in towns is mostly 1.2-1.5.
local DETOUR_MIN, DETOUR_MAX = 1.05, 1.6

function M.distance(a: Point, b: Point): number
    local dx, dy = a.x - b.x, a.y - b.y
    return math.sqrt(dx * dx + dy * dy)
end
local distance = M.distance

-- GET_CLOSEST_VEHICLE_NODE_WITH_HEADING searches 25 m only (0x18101B0 fills a zero search radius from a table:
-- 25.0 for the closest node, 50.0 for the nth); most points away from a road find nothing.
local function closest_node(p: Point): Point?
    local out, heading = buffer.create(16), buffer.create(4)
    local ok, found = call("PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING", "v3,buf,buf,i32->b", p.x, p.y, p.z, out,
        heading, NODE_FLAGS)
    if not ok or not found then
        return nil
    end
    return { x = buffer.readf32(out, 0), y = buffer.readf32(out, 4), z = buffer.readf32(out, 8) }
end

-- The road node closest to a point (the game's path nodes, so a car can get there), or nil.
function M.road_node(p: Point): Point?
    return closest_node(p)
end

-- Where routes start: the node closest to `from`, then the closest nodes to points on a ring around it, nearest
-- first. A node on a car park or a private link plans only empty routes (all 6 and all 17 from two such starts, none
-- from others), so a choice moves on to the next start, and to a wider ring once a ring is used up (on a mountain
-- every ring point can snap to the one node there).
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
-- No pavement (a country road): a walkable spot this far beyond the kerb toward the entrance, off the road.
local OFF_ROAD_STEP, OFF_ROAD_FAR, OFF_ROAD_MIN = 5, 6, 1

local function safe_coord(aim: Point, flags: number): Point?
    local out = buffer.create(16)
    local ok, found = call("PATH::GET_SAFE_COORD_FOR_PED", "v3,b,buf,i32->b", aim.x, aim.y, aim.z, true, out, flags)
    if not ok or not found then
        return nil
    end
    return { x = buffer.readf32(out, 0), y = buffer.readf32(out, 4), z = buffer.readf32(out, 8) }
end

-- A pavement point near `aim` (else a walkable one), not on the road; nil when there is none.
function M.pavement(aim: Point): Point?
    for _, flags in { PAVEMENT_FLAGS, WALKABLE_FLAGS } do
        local q = safe_coord(aim, flags)
        if q ~= nil then
            local okr, road = call("PATH::IS_POINT_ON_ROAD", "v3->b", q.x, q.y, q.z)
            if not (okr and road == true) then
                return q
            end
        end
    end
    return nil
end

-- The pavement search also returns crossings (a fare spawned on a zebra crossing): those lie on the road.
local function on_road(q: Point): boolean
    local ok, yes = call("PATH::IS_POINT_ON_ROAD", "v3->b", q.x, q.y, q.z)
    return ok and yes == true
end

local function toward(from: Point, to: Point, step: number): Point
    local d = distance(from, to)
    if d <= 1 then
        return { x = from.x, y = from.y, z = from.z }
    end
    local k = math.min(step, d) / d
    return { x = from.x + (to.x - from.x) * k, y = from.y + (to.y - from.y) * k, z = from.z }
end

-- Where the fare waits, at the street: the pavement beside the kerb point, near it and at its height (not under or
-- over a bridge); without pavement (country roads) a walkable spot just past the kerb toward the entrance. Never
-- further toward the place: a yard or a lot may be fenced (a fare stood behind a substation's fence and on a yard
-- fence). The caller checks a walk from the kerb to it and takes the walk's last point. Nil: none at the street.
-- Only the `last` try logs.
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
        -- at the stop's height or at the entrance's (a shop a few steps up from the road)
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
        -- past the kerb on the entrance's side, not back on the road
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

-- 1 far from fresh marks, less the more marks lie within `radius` and the fresher they are; 0 for the very point of
-- a mark within the game day (the same house twice within minutes, where few points fit the ring, 12-14). A search
-- that finds nothing else goes on wider, freshness aside.
local SAME_POINT = 5
-- Also in a wider search, freshness aside (a ride offered to the very place the cab had just dropped its fare at).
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

-- Counts game starts (and script reloads): part of the random seed, so a fresh start does not repeat the last one
-- (scripts have no wall clock).
M.session = 0
local SESSION_KEY = "ober_session"

function M.load_saved()
    -- recent pickups were kept across games before 0.2.1
    pcall(vise.storage.remove, RECENT_KEY)
    local oks, n = pcall(vise.storage.get, SESSION_KEY)
    M.session = (if oks and type(n) == "number" then n else 0) + 1
    pcall(vise.storage.set, SESSION_KEY, M.session)
    -- points without a route were kept across sessions until 12-18 (nothing is locked across sessions; 20 of the 23
    -- kept on a runner were points of lists long gone)
    pcall(vise.storage.remove, "ober_noroute")
end

function M.mark(p: Point)
    table.insert(marks, { x = p.x, y = p.y, z = p.z, t = U.game_minutes })
end

function M.forget_marks()
    marks = {}
end

-- Pickup search rounds, nearest first: the near rounds cover a town, the wide ones only serve a cab where nothing
-- near is reachable (a mountain).
-- `route`: the longest route that fits the round.
type Round = { min: number, max: number, route: number }
local PICKUP_ROUNDS: { Round } = {
    { min = 200, max = 800, route = 1200 },
    { min = 200, max = 1200, route = 1800 },
    { min = 200, max = 1600, route = 2400 },
    { min = 300, max = 3000, route = 4500 },
    { min = 300, max = 5000, route = 7500 },
}
local PICKUPS_PER_ROUND = 8
-- False while no outfit donor is held: no pickups at houses (nobody there to copy an outfit from).
local with_homes = true

-- Many houses have their door in the building model, so the map data gives only the mailbox at the kerb. For those
-- the door is a point in the yard instead: YARD_STEP metres from the kerb, square to the road (the stop's heading),
-- on the mailbox's side; nil when the side is unclear.
local YARD_STEP, YARD_SIDE_MIN = 12, 0.3
local function yard_door(d: Drops.Drop): Point?
    local h = math.rad(d.heading)
    local sx, sy = math.cos(h), math.sin(h)
    local side = (d.door.x - d.x) * sx + (d.door.y - d.y) * sy
    if math.abs(side) < YARD_SIDE_MIN then
        return nil
    end
    local k = if side > 0 then YARD_STEP else -YARD_STEP
    return { x = d.x + sx * k, y = d.y + sy * k, z = d.z }
end

local function door_of(d: Drops.Drop): Point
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
-- A pickup no destination search could start from (its stop plans only empty routes, seen at -4724,4122: drawn four
-- times in two minutes, no offer): not drawn again this session.
function M.skip(p: Point)
    dead[key(p)] = true
end

local function mark_dead(p: Point)
    dead[key(p)] = true
end

-- Drop points (houses and places of the map data, at the kerb of a mainland road) in a ring, not known to have no
-- route, fresh ones first (freshness by marks within `radius`, none with 0), as places of the pick; `away` keeps
-- them off a point (the pickup), `even` weighs points of dense districts less. Also how many lay in the ring and how
-- many were set aside as not fresh.
local function drop_candidates(from: Point, lo: number, hi: number, count: number, radius: number, strength: number,
    away: Point?, place_weight: number, home_weight: number?, with_door: boolean?, even: boolean?): ({ Place }, number, number)
    local drops, total, hot = Drops.sample(from, lo, hi, count, home_weight or 1, place_weight,
        function(d: Drops.Drop): number
            if dead[key(d)] or (away ~= nil and distance(d, away :: Point) <= AWAY_FROM_PICKUP)
                or (with_door and d.pickup_only) then
                return 0
            end
            return if radius > 0 then freshness(d, radius, strength) elseif used_today(d) then 0 else 1
        end, even)
    local out: { Place } = {}
    for _, d in drops do
        table.insert(out, { name = d.name, x = d.x, y = d.y, z = d.z, front = door_of(d),
            door = if d.home and not d.mailbox then d.door else nil, home = d.home, area = d.area, label = d.label,
            yard = d.yard, gate = d.gate, gate_m = d.gate_m, wait = d.wait, long = d.long,
            traffic = d.traffic, no_way_in = d.no_way_in })
    end
    return out, total, hot
end

-- Pickup candidates of one round: places weigh more (walkers there, whose outfit a spawned fare takes).
local function pickups(from: Point, count: number, round: number): { Place }
    local r = PICKUP_ROUNDS[round]
    local out, total, hot = drop_candidates(from, r.min, r.max, count, SPOT_RADIUS, SPOT_HEAT, nil, 3,
        if with_homes then 1 else 0)
    log(string.format("pickup search (%d-%d m): %d of %d (%d drawn not fresh)", r.min, r.max, #out, total, hot))
    return out
end

-- Destination candidates for a ride of about `wish` metres by road: drop points at a straight distance that fits,
-- not near the pickup, fresh parts of town first, never one without a door to go in by (at a mailbox the fare
-- walked off down the street). `wide`: any straight distance from WIDE_MIN on, freshness aside.
local WIDE_MIN, WIDE_MAX = 300, 3000
local function destinations(from: Point, wish: number, pickup: Point?, count: number, skip: { [string]: boolean },
    wide: boolean): { Place }
    local lo, hi = wish / DETOUR_MAX, wish / DETOUR_MIN
    if wide then
        lo, hi = WIDE_MIN, math.max(WIDE_MAX, hi)
    end
    local fit, total, hot = drop_candidates(from, lo, hi, count * 2, if wide then 0 else ZONE_RADIUS, ZONE_HEAT,
        pickup, 1, 1, true, true)
    local out: { Place } = {}
    for _, p in fit do
        local key = string.format("%d,%d", math.floor(p.x), math.floor(p.y))
        if #out < count and not skip[key] then
            skip[key] = true
            table.insert(out, p)
        end
    end
    log(string.format("destination search%s: %d drop points fit %.1f km, %d taken (%d drawn not fresh)",
        if wide then " (wider)" else "", total, wish / 1000, #out, hot))
    return out
end

-- Routes come from the game's simulated routes, as its own scripts use them (_SIMULATED_ROUTE_CREATE from the road
-- beside the start to the goal, SIMULATED_ROUTE_IS_LOADED, points along it): nothing shows on the map, so candidates
-- can be checked without the marker jumping. Signatures from the 1.0.2.1 handlers: create v3,v3->i32 (-1 none);
-- the point at a fraction 0..1 of the route i32,f32,buf,buf-> (fraction clamped to 0..1 in 0x29509D0); ETA i32->f32.
local BATCH = 4
local ROUTE_TIMEOUT = 4.0
local EMPTY_WAIT = 1.5
local SAMPLES = 24
local live: { [number]: boolean } = {}
-- Session state: once a route ever loaded the planner is trusted; if the first ones all fail it is taken as not
-- working and picks go by the road checks alone.
local sim_works = false
local sim_misses = 0
local SIM_GIVE_UP = 6

local function sim_delete(id: number)
    if live[id] then
        live[id] = nil
        call("PATH::_SIMULATED_ROUTE_DELETE", "i32->", id)
    end
end

-- Deletes every route still held (shift end, script unload).
function M.release_routes()
    local ids = {}
    for id in live do
        table.insert(ids, id)
    end
    for _, id in ids do
        sim_delete(id)
    end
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

-- Length along the route from points at even fractions, and how far its far end stays from the goal.
-- The "ETA" is the route's length in metres (4247 for a route measured 4.3 km along its points, 1866 for 1.9 km);
-- the length from points along it only when it reads nothing.
-- `beyond`: the metres between the start's stop and its gate. The route knows neither that stretch nor the one from
-- the goal's gate to its stop (12-17: a pickup offered as 0.2 km lay 850 m of track and 155 m of road away).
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
        -- a stop on a lane or lot: the route ends at its gate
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
    -- the longest route that fits, per round (else `hi` for all)
    hi_of: ((number) -> number)?,
    -- no route outside these is taken, not as the closest one either
    len_min: number?,
    len_max: number?,
    -- a route that does not fit but was found wins over the next round (a near pickup over a wider search), unless
    -- the next round's routes are all shorter than it (`hi_of`)
    best_first: boolean,
    -- when no start plans a route: the unchecked pick, or none (a pickup is searched again from the cab's next spot)
    blind_pick: boolean,
    -- never an unchecked pick: none instead (a destination is searched again, wider)
    checked_only: boolean?,
}

export type Choice = {
    what: string,
    from: Point,
    -- from a stop with a gate: the metres between them
    from_m: number,
    start: Point,
    starts: { Point },
    start_i: number,
    ring_i: number,
    -- a route from this start has loaded with points: empty ones are the goal's fault from then on
    start_ok: boolean,
    -- goals whose route came back empty from a start not yet proven
    start_empty: { Place },
    -- goals planned again from another start after an empty route
    retried: { [string]: boolean },
    o: Options,
    round: number,
    list: { Place },
    next_i: number,
    probes: { Probe },
    best: Place?,
    best_len: number,
    -- every candidate in the order drawn: the unchecked pick when no route fits is the first not dead
    seen: { Place },
    result: Place?,
    length: number?,
    done: boolean,
}

local function choice(what: string, from: Point, o: Options): Choice
    -- from a stop on a lane or lot (no route plans from there): its gate
    local gate = (from :: any).gate
    local starts = start_nodes(gate or from)
    return { what = what, from = from, from_m = if gate ~= nil then (from :: any).gate_m or 0 else 0, start = starts[1], starts = starts, start_i = 1, ring_i = 1, start_ok = false,
        start_empty = {}, retried = {}, o = o, round = 0, list = {}, next_i = 1, probes = {}, best = nil, best_len = 0,
        seen = {}, result = nil, length = nil, done = false }
end

-- A goal whose route came back empty from a proven start (or from two starts) is not reachable: never the unchecked
-- pick.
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
-- unchecked pickup may have no walk for the fare at all).
function M.pickup_choice(from: Point, homes: boolean): Choice
    with_homes = homes
    if not homes then
        log("no outfit donor yet: pickups at places only")
    end
    -- the player drives a pickup's route, so its length alone counts, not how far it strays from the straight line
    local function refill(round: number): { Place }
        return pickups(from, PICKUPS_PER_ROUND, round)
    end
    local function hi_of(round: number): number
        return PICKUP_ROUNDS[round].route
    end
    return choice("pickup", from, { lo = 0, hi = math.huge, wish = 500, ratio_max = math.huge, end_max = 150,
        rounds = #PICKUP_ROUNDS, blind_pick = false, best_first = true, refill = refill, hi_of = hi_of })
end

-- A ride is this long by road, never shorter or longer (user 12-17): the closest route was taken at any length, and
-- one of 0.4 km was offered (12-16).
M.RIDE_MIN, M.RIDE_MAX = 500, 7000

-- The destination: a drop point whose route from `from` is lo..hi long, else the one closest to `wish`; none when no
-- candidate has a route. `wide`: candidates at any distance, freshness aside, and the first round with a route ends it.
function M.destination_choice(from: Point, wish: number, pickup: Point?, lo: number, hi: number, wide: boolean?): Choice
    local skip: { [string]: boolean } = {}
    local w = wide == true
    lo, hi = math.max(lo, M.RIDE_MIN), math.min(hi, M.RIDE_MAX)
    return choice("destination", from, { lo = lo, hi = hi, wish = wish, ratio_max = 2.2, end_max = 250,
        len_min = M.RIDE_MIN, len_max = M.RIDE_MAX,
        rounds = if w then 4 else 3, blind_pick = false, checked_only = true, best_first = w,
        refill = function(_round: number): { Place }
            return destinations(from, wish, pickup, if w then 12 else 8, skip, w)
        end })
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
    -- a route that loads empty goes nowhere (seen for places off the road network: a cell tower, a bank 3 km out)
    if pr.len <= 0 then
        log(string.format("  empty route to %.1f %.1f %.1f from %.1f %.1f %.1f", p.x, p.y, p.z, c.start.x, c.start.y,
            c.start.z))
        return false
    end
    -- a drop point is at the kerb already: a route ending far off it stops at a track the planner cannot take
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

-- Two empty routes in a row from a start not yet proven: the next start, with those goals and the ones in flight
-- planned again. A goal empty from a second start is its own fault (seen: the same two goals empty from four
-- starts while the next goal fit at once). A used-up ring brings the next, wider one; true once the last start
-- planned START_GIVE_UP empties in a row (the empties stay unmarked: the start is to blame, not they).
local START_EMPTY_MAX, START_GIVE_UP = 2, 4
local function empty_route(c: Choice, p: Place): boolean
    if c.start_ok or c.retried[key(p)] then
        mark_dead(p)
        return false
    end
    table.insert(c.start_empty, p)
    if #c.start_empty < START_EMPTY_MAX then
        return false
    end
    while c.start_i >= #c.starts and c.ring_i < #START_RINGS do
        c.ring_i += 1
        local had = #c.starts
        ring_starts(c.starts, c.from, START_RINGS[c.ring_i])
        log(string.format("  starts used up: ring of %d m adds %d", START_RINGS[c.ring_i], #c.starts - had))
    end
    if c.start_i >= #c.starts then
        return #c.start_empty >= START_GIVE_UP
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
    return false
end

-- One tick of a choice: up to BATCH routes are planned at a time, and judged in the list's order.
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
        c.next_i += 1
        if dead[key(p)] then
            continue
        end
        local s = c.start
        local q = p.gate or p
        local ok, id = call("PATH::_SIMULATED_ROUTE_CREATE", "v3,v3->i32", s.x, s.y, s.z, q.x, q.y, q.z)
        local pid: number? = if ok and type(id) == "number" and id ~= -1 then id else nil
        if pid ~= nil then
            live[pid] = true
        end
        table.insert(c.probes, { p = p, id = pid, t = 0, state = if pid ~= nil then "wait" else "none", len = 0,
            eta = -1, end_gap = -1 })
    end
    for _, pr in c.probes do
        if pr.state == "wait" then
            pr.t += dt
            local _, loaded = call("PATH::SIMULATED_ROUTE_IS_LOADED", "i32->b", pr.id)
            if loaded == true then
                measure(pr, c.from, c.from_m)
                -- is a route that loads empty only not filled yet? measured again for a moment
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
            for _, q in c.start_empty do
                mark_dead(q)
            end
            c.start_empty = {}
        end
        if judge(c, pr) then
            finish(c, pr.p, if pr.len > 0 then pr.len else nil, "route fits")
            return
        end
        if pr.state == "ok" and pr.len <= 0 and empty_route(c, pr.p) then
            finish(c, if c.o.blind_pick then fallback(c) else nil, nil,
                if c.o.blind_pick then "no start plans a route, unchecked" else "no start plans a route")
            return
        end
    end
end

return M
