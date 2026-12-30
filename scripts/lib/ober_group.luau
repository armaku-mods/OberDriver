--!strict
-- Several people as one fare. The ride (ober_ride) is about one of them, the lead; the others here are made one after
-- another, stand in a round with the lead, get in with seats given out beforehand, get out, and leave with the lead.

local H = require("vise_helpers")
local U = require("ober_util")
local Peds = require("ober_peds")
local Passers = require("ober_passers")
local Person = require("ober_person")
local Donor = require("ober_donor")
local Walk = require("ober_walk")
local Board = require("ober_board")
local Cabs = require("ober_cabs")
local Scen = require("ober_scen")
local Drops = require("ober_drops")
local Clear = require("ober_clear")
local Nav = require("ober_nav")
local Fare = require("ober_fare")
local Exit = require("ober_exit")
local Bench = require("ober_bench")
local call, log, distance, position, exists, model_of, handle_buffer = U.call, U.log, U.distance, U.position, U.exists, U.model_of,
    U.handle_buffer

local M = {}

type Point = { x: number, y: number, z: number }
-- Where someone stands in a round, and the way they face (radians).
export type Place = { x: number, y: number, z: number, h: number, kind: number? }
-- Someone in a round: `phase` "ahead" (the action is loaded), "starting", "going", "idle" (nothing would start).
type Stander = { ped: string, place: Place, phase: string, since: number, at: number, does: number, name: string, tries: number,
    failed: { [number]: boolean }, look: string?, look_until: number, way: Fare.Way?, there_at: number?, turn_at: number?, turned: boolean?, rest: number,
    waits: boolean? }
type Ring = { Stander }
-- The search for a round's place: `base` is a point people get to, `q` the round's middle tried from there.
type Round = { n: number, people: { string }, face: Point, cands: { { base: Point, q: Point } }, i: number, why: { [string]: number },
    kerb: Point?, spare: { Place }?, spare_free: number?, spare_said: string? }
type Leg = { f: number, r: number }
type Mate = { ped: string, place: Place, phase: string, since: number, at: number, start_at: number, seat: number?,
    tries: number, barred: { [number]: boolean }, held_at: number?, limit: number, unseated: number, across: boolean?,
    unseen: boolean? }
type Make = { phase: string, wait: number, t: number, tries: number, donor: string?, model: string?, born: Point, before: { [string]: boolean },
    tired: { [string]: boolean }, alone: boolean? }
export type Group = { cab: string, n: number, mates: { Mate }, ring: Ring, places: { Place }?, round: Round?, from: Point?, make: Make?, near: boolean,
    given: boolean, standing: { [string]: Point }, ways: { [string]: (Leg) -> { Leg } }, off: { [string]: boolean },
    turn: { [string]: number }, doors: { [string]: Leg }, round_at: { [string]: number }, over: { [string]: string }, stood: number?,
    lead_seat: number?, lead_in: boolean?, lead_out: { ped: string, at: number }?, used: { [string]: boolean }, worn: { [string]: boolean } }

M.BUSY = "in the round, doing something"

local yes = U.yes

local function toward(from: Point, to: Point): number
    return math.atan2(-(to.x - from.x), to.y - from.y)
end

local function face(ped: string, other: string?)
    if other ~= nil then
        call("TASK::TASK_TURN_PED_TO_FACE_ENTITY", "h,h,i32,f32,f32,f32->", ped, other, -1, -1.0, -1.0, -1.0)
    end
end

-- How many come, never more than there are free seats. `several`: not one alone, the others in the same proportion.
M.SHARES = { 0.40, 0.35, 0.25 }
function M.draw(free: number, several: boolean?): number
    local u = if several then M.SHARES[1] + math.random() * (1 - M.SHARES[1]) else math.random()
    local n = if u < M.SHARES[1] then 1 elseif u < M.SHARES[1] + M.SHARES[2] then 2 else 3
    return math.clamp(n, 1, math.max(1, free))
end

function M.new(n: number, cab: string): Group
    return { cab = cab, n = n, mates = {}, ring = {}, near = false, given = false, standing = {}, ways = {}, off = {}, turn = {}, doors = {},
        round_at = {}, over = {}, used = {}, worn = {} }
end

-- Fewer free seats than people on the way there: fewer come.
function M.fits(g: Group, free: number)
    if free < g.n and g.n > #g.mates + 1 then
        g.n = math.max(1, free, #g.mates + 1)
        log(string.format("%d seats are free by now: %d people", free, g.n))
    end
end

-- A round: 1.1 m to the next one, as the map's own rounds stand, facing its middle more or less. The first place is the
-- one across from `far_from`: who is there first takes the far one, and nobody has to pass them.
local APART, BEYOND = 1.1, 0.45
local OFF_MIDDLE = math.rad(26)
local function radius(n: number): number
    return if n >= 3 then APART / math.sqrt(3) else APART / 2
end

local function round_at(c: Point, n: number, far_from: Point): { Place }
    local base = math.atan2(c.y - far_from.y, c.x - far_from.x)
    local out: { Place } = {}
    for i = 1, n do
        local a = base + (i - 1) * 2 * math.pi / n
        local p: Place = { x = c.x + radius(n) * math.cos(a), y = c.y + radius(n) * math.sin(a), z = c.z, h = 0 }
        p.h = toward(p, c) + (math.random() - 0.5) * OFF_MIDDLE
        table.insert(out, p)
    end
    return out
end

local MAP, VEHICLES, OBJECTS = 1, 2, 16
local KNEE_CHEST = { 0.45, 1.1 }
local function blocked(a: Point, b: Point, heights: { number }?, what: number?): boolean
    for _, up in heights or KNEE_CHEST do
        local ok, id = call("SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE", "v3,v3,i32,h,i32->i32", a.x, a.y, a.z + up,
            b.x, b.y, b.z + up, what or MAP + VEHICLES + OBJECTS, H.player_ped(), 4)
        if ok and type(id) == "number" and id ~= 0 then
            local hit = buffer.create(16)
            local okr, state = call("SHAPETEST::GET_SHAPE_TEST_RESULT", "i32,buf,buf,buf,buf,b->i32", id, hit, buffer.create(16),
                buffer.create(16), buffer.create(16), false)
            if okr and state == 2 and buffer.readi32(hit, 0) ~= 0 then
                return true
            end
        end
    end
    return false
end

local function unfit(base: Point, q: Point, places: { Place }, people: { string }): string?
    if not Nav.off_road(q) then
        return "on the road"
    elseif distance(base, q) > 0.1 and blocked(base, q) then
        return "no way there"
    end
    for _, p in places do
        local len = math.max(0.01, distance(p, q))
        local far = (len + BEYOND) / len
        if not Nav.off_road(p) then
            return "on the road"
        elseif blocked(q, { x = q.x + (p.x - q.x) * far, y = q.y + (p.y - q.y) * far, z = q.z }) then
            return "no room"
        end
    end
    return if Scen.taken("", q, people) then "somebody there" else nil
end

local ROOM, HALF_BODY = 0.6, 0.3
local HEIGHTS = { { 0.3, 0.6, 0.9 }, { 0.45, 0.75, 1.1 } }
local function snag(places: { Place }, kerb: Point): (string?, number)
    for _, p in places do
        for k = 0, 5 do
            local x, y = ROOM * math.cos(k * math.pi / 6), ROOM * math.sin(k * math.pi / 6)
            if blocked({ x = p.x - x, y = p.y - y, z = p.z }, { x = p.x + x, y = p.y + y, z = p.z }, HEIGHTS[k % 2 + 1]) then
                return "beside something", 0
            end
        end
    end
    for _, p in places do
        local dx, dy = kerb.x - p.x, kerb.y - p.y
        local len = math.max(0.01, math.sqrt(dx * dx + dy * dy))
        for k, s in { HALF_BODY, -HALF_BODY } do
            local x, y = -dy / len * s, dx / len * s
            if blocked({ x = p.x + x, y = p.y + y, z = p.z }, { x = kerb.x + x, y = kerb.y + y, z = kerb.z }, HEIGHTS[k], MAP + OBJECTS) then
                return "no free way to the kerb", 1
            end
        end
    end
    return nil, 2
end

-- One candidate a tick: "busy", "found" with the places, or "none".
local function round_tick(r: Round): (string, { Place }?)
    r.i += 1
    local c = r.cands[r.i]
    local said = {}
    for k, v in r.why do
        table.insert(said, string.format("%s %d", k, v))
    end
    if c == nil and r.spare ~= nil then
        log(string.format("%s, the best of %d places (%s)", r.spare_said or "", #r.cands, table.concat(said, ", ")))
        return "found", r.spare
    elseif c == nil then
        log(string.format("no room for a round of %d: %d places tried (%s)", r.n, #r.cands, table.concat(said, ", ")))
        return "none", nil
    end
    local places = round_at(c.q, r.n, r.face)
    local why = unfit(c.base, c.q, places, r.people)
    if why ~= nil then
        r.why[why :: string] = (r.why[why :: string] or 0) + 1
        return "busy", nil
    end
    local found = string.format("a round of %d at %.1f %.1f %.1f, %.1f m from the point they get to (place %d tried)", r.n, c.q.x, c.q.y, c.q.z,
        distance(c.base, c.q), r.i)
    if r.kerb ~= nil then
        local at, free = snag(places, r.kerb :: Point)
        if at ~= nil then
            r.why[at :: string] = (r.why[at :: string] or 0) + 1
            if r.spare == nil or free > (r.spare_free :: number) then
                r.spare, r.spare_free, r.spare_said = places, free, found .. ", " .. at
            end
            return "busy", nil
        end
    end
    log(found .. if #said > 0 then ", before it: " .. table.concat(said, ", ") else "")
    return "found", places
end

-- What someone in a round does: at most one is on the phone, no two do the same. Arms crossed stands for just talking.
-- An action takes 2.7 to 7.5 s to start; one that has not by START_LIMIT hardly ever does: another one then.
local LOADED_LIMIT, START_LIMIT, START_TRIES, STILL_ON = 2, 8, 3, 3

local function begins(s: Stander, ring: Ring)
    s.name = ""
    local all = if s.waits then Scen.waiting() else Scen.actions(s.place.kind or 0)
    local list: { Scen.Action } = {}
    for _, a in all do
        local free = not s.failed[a.does]
        for _, o in ring do
            free = free and o.name ~= a.name
        end
        if free then
            table.insert(list, a)
        end
    end
    local a = if #list > 0 then list[math.random(#list)] else all[#all]
    s.does, s.name = a.does, a.name
    s.phase, s.since, s.at = "ahead", 0, 0
    Scen.ahead(s.ped, s.does)
end

local function adds(ring: Ring, ped: string, place: Place, waits: boolean?): Stander
    local s: Stander = { waits = waits, ped = ped, place = place, phase = "", since = 0, at = 0, does = 0, name = "", tries = 0, failed = {}, look_until = 0,
        rest = 0 }
    table.insert(ring, s)
    begins(s, ring)
    return s
end

local function joins(ring: Ring, ped: string, place: Place)
    call("TASK::TASK_STAND_STILL", "h,i32->", ped, -1)
    adds(ring, ped, place, true)
end

local function drops_out(ring: Ring, ped: string)
    for i = #ring, 1, -1 do
        if ring[i].ped == ped then
            table.remove(ring, i)
        end
    end
end

-- Heads turn to one another, a new look every few seconds.
local HEAD_UP = 0.6
local function looks(s: Stander, ring: Ring)
    if s.look == nil then
        call("PED::SET_PED_CAN_HEAD_IK", "h,b->", s.ped, true)
    end
    if s.look == nil or U.clock >= s.look_until or not exists(s.look) then
        local k = math.random(#ring - 1)
        local at = table.find(ring, s) or 1
        s.look = ring[if k >= at then k + 1 else k].ped
        s.look_until = U.clock + 2.5 + math.random() * 4
    end
    call("PED::SET_IK_TARGET", "h,i32,h,i32,v3,i32,i32,i32->", s.ped, 1, s.look, -1, 0, 0, HEAD_UP, 0, 250, 250)
end

local STEPS_MIN, STEPS_MAX, NEXT_MIN, NEXT_MAX = 0.6, 0.9, 0.3, 0.6
local TURN_TIME, SPREAD, WAITS_FOR = 1.2, 0.8, 5
local PAST = math.rad(100)

local function first_there(s: Stander, ring: Ring): Stander?
    local first: Stander? = nil
    for _, o in ring do
        if o ~= s and o.turn_at ~= nil and (first == nil or (o.turn_at :: number) < ((first :: Stander).turn_at :: number)) then
            first = o
        end
    end
    return first
end

local function gets_there(s: Stander, ring: Ring)
    local first = first_there(s, ring)
    s.phase, s.there_at = "there", U.clock
    s.turn_at = U.clock + STEPS_MIN + math.random() * (STEPS_MAX - STEPS_MIN)
    if first ~= nil then
        s.turn_at = math.max(s.turn_at :: number, (first.turn_at :: number) + NEXT_MIN + math.random() * (NEXT_MAX - NEXT_MIN))
    end
    s.rest = TURN_TIME + math.random() * SPREAD
end

local function turn_between(a: number, b: number): number
    return math.abs((a - b + math.pi) % (2 * math.pi) - math.pi)
end

local function turn_tick(ring: Ring)
    for _, s in ring do
        if s.phase ~= "there" or #ring < 2 then
            continue
        end
        if not s.turned and U.clock >= (s.turn_at :: number) then
            s.turned = true
            local at, to = position(s.ped), first_there(s, ring)
            if to == nil or (to.turn_at :: number) > (s.turn_at :: number) then
                local near = math.huge
                for _, o in ring do
                    local q = if o ~= s then position(o.ped) else nil
                    if at ~= nil and q ~= nil and distance(at, q) < near then
                        to, near = o, distance(at, q)
                    end
                end
            end
            local q = if to ~= nil then position(to.ped) else nil
            if at ~= nil and q ~= nil and turn_between(s.place.h, toward(s.place, (to :: Stander).place)) < PAST then
                local okh, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", s.ped)
                log(string.format("in the round: turns to the others %.1f s after getting there, by %.0f deg", U.clock - (s.there_at :: number),
                    if okh and type(h) == "number" then math.deg(turn_between(h, toward(at, q))) else -1))
                face(s.ped, (to :: Stander).ped)
                s.look, s.look_until = (to :: Stander).ped, U.clock + 3
                call("PED::SET_PED_CAN_HEAD_IK", "h,b->", s.ped, true)
            end
        end
        if s.turned then
            looks(s, ring)
        end
    end
end

local function on_place(s: Stander): string
    local p = position(s.ped)
    local okh, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", s.ped)
    return string.format("%.1f m from the place, facing %.0f of %.0f deg", if p ~= nil then distance(p, s.place) else -1,
        if okh and type(h) == "number" then math.deg(h) % 360 else -1, math.deg(s.place.h) % 360)
end

local function ring_tick(ring: Ring, dt: number)
    for i = #ring, 1, -1 do
        if not exists(ring[i].ped) then
            table.remove(ring, i)
        end
    end
    turn_tick(ring)
    local all = true
    for _, s in ring do
        all = all and s.phase ~= "walks"
    end
    for _, s in ring do
        s.since += dt
        s.at += dt
        if s.phase == "there" then
            if (s.turned or #ring < 2) and U.clock - (s.turn_at :: number) > s.rest and (all or U.clock - (s.there_at :: number) > WAITS_FOR) then
                s.phase, s.since, s.at = "ahead", 0, 0
            end
        elseif s.phase == "ahead" then
            if s.since > LOADED_LIMIT or Scen.loaded(s.ped, s.does) then
                Scen.at(s.ped, s.does, s.place, s.place.h)
                s.phase, s.since, s.at = "starting", 0, 0
            end
        elseif s.phase == "starting" and s.at >= 0.25 then
            s.at = 0
            if Scen.running(s.ped) then
                log(string.format("in the round: %s after %.1f s, %s", s.name, s.since, on_place(s)))
                s.phase = "going"
            elseif s.since > START_LIMIT then
                s.failed[s.does] = true
                s.tries += 1
                log(string.format("in the round: %s did not start in %d s, %s", s.name, START_LIMIT,
                    if s.tries < START_TRIES then "something else" else "stands there"))
                if s.tries < START_TRIES then
                    begins(s, ring)
                else
                    call("TASK::CLEAR_PED_TASKS", "h,b->", s.ped, false)
                    call("TASK::TASK_STAND_STILL", "h,i32->", s.ped, -1)
                    s.phase, s.name = "idle", ""
                end
            end
        elseif s.phase == "going" and s.at >= STILL_ON then
            s.at = 0
            if not Scen.running(s.ped) then
                begins(s, ring)
            end
        end
        if #ring > 1 and (s.phase == "going" or s.phase == "idle") then
            looks(s, ring)
        end
    end
end

-- At the pickup. The round's middle: the spot the ride found (its way from the kerb is proven), else a little beside it.
local STEPS = { 0.9, 1.7, 2.5 }
local function beside_spot(spot: Point): { { base: Point, q: Point } }
    local out = { { base = spot, q = spot } }
    for _, r in STEPS do
        local turn = math.random() * math.pi / 4
        for k = 0, 7 do
            local a = turn + k * math.pi / 4
            table.insert(out, { base = spot, q = { x = spot.x + r * math.cos(a), y = spot.y + r * math.sin(a), z = spot.z } })
        end
    end
    return out
end

-- No room for a round: loosely beside each other along the kerb, as many as fit.
local function row(spot: Point, kerb: Point, heading: number, n: number): { Place }
    local dx, dy = kerb.x - spot.x, kerb.y - spot.y
    local d = math.sqrt(dx * dx + dy * dy)
    if d < 1 then
        -- the kerb itself: the stop's heading is the road's
        dx, dy, d = -math.cos(heading), -math.sin(heading), 1
    end
    local ax, ay = -dy / d, dx / d
    local street = math.atan2(-dx, dy)
    local out: { Place } = { { x = spot.x, y = spot.y, z = spot.z, h = street } }
    local off = Nav.off_road(spot)
    for _, s in { 1, -1, 2, -2 } do
        if #out >= n then
            break
        end
        local q = { x = spot.x + ax * s * APART, y = spot.y + ay * s * APART, z = spot.z }
        local far = { x = q.x + ax * math.sign(s) * BEYOND, y = q.y + ay * math.sign(s) * BEYOND, z = q.z }
        if (Nav.off_road(q) or not off) and not blocked(spot, far) then
            table.insert(out, { x = q.x, y = q.y, z = q.z, h = street + math.sign(s) * math.rad(15 + math.random() * 25) })
        end
    end
    return out
end

-- The places at the pickup, settled before anybody is made. True once done.
function M.settle(g: Group, spot: Point, kerb: Point, heading: number): boolean
    if g.places ~= nil then
        return true
    end
    local r: Round = g.round or { n = g.n, people = {}, face = kerb, cands = beside_spot(spot), i = 0, why = {}, kerb = kerb }
    g.round = r
    local state, places = round_tick(r)
    if state == "busy" then
        return false
    end
    if places == nil then
        places = row(spot, kerb, heading, g.n)
        log(string.format("%d of %d stand beside each other", #(places :: { Place }), g.n))
        g.n = #(places :: { Place })
    end
    g.places, g.round = places, nil
    return true
end

-- Where the lead stands.
function M.lead_place(g: Group): Place?
    return if g.places ~= nil then g.places[1] else nil
end

-- They come from `from` and not at their places: the far places first.
function M.comes_from(g: Group, from: Point)
    g.from = from
    if g.places ~= nil then
        table.sort(g.places, function(a: Place, b: Place): boolean
            return distance(a, from) > distance(b, from)
        end)
    end
end

-- The lead at their place: in the round, or, called (the cab is near), facing the driver.
function M.waits(g: Group, lead: string, called: boolean?): string
    drops_out(g.ring, lead)
    local place = M.lead_place(g)
    if called or g.near or place == nil then
        face(lead, H.player_ped())
        return "faces the player"
    end
    joins(g.ring, lead, place :: Place)
    return M.BUSY
end

-- The lead takes no more part in the round (the ride has them put away what they have).
function M.lead_off(g: Group, lead: string)
    drops_out(g.ring, lead)
end

-- Making them, one spawn at a time: each is a long frame.
local MAKE_GAP, FIND_LIMIT, MAKE_TRIES, LOOK_AGAIN = 0.5, 5, 4, 2
local BORN_CLEAR = 1.3
-- Nobody appears this near the cab.
local SPAWN_GAP = 35

-- Whose clothes the next one gets: the nearest passer-by of a model the group does not have yet, else someone held on the way,
-- else a passer-by of a model it has, but never the same person twice.
local function donor(g: Group, at: Point, tired: { [string]: boolean }): string?
    local same: string? = nil
    for _, r in { 40, 120 } do
        local list: { { ped: string, d: number } } = {}
        for _, ped in Peds.scan(at.x, at.y, at.z, r, Peds.PED_TYPE).handles do
            local p = position(ped)
            if p ~= nil then
                table.insert(list, { ped = ped, d = distance(p, at) })
            end
        end
        table.sort(list, function(a: { ped: string, d: number }, b: { ped: string, d: number }): boolean
            return a.d < b.d
        end)
        for _, e in list do
            local model = model_of(e.ped)
            if model ~= nil and Passers[model] and not tired[e.ped] and not g.worn[e.ped] and not Peds.served(e.ped) and (not g.used[model] or same == nil) and Peds.ordinary(e.ped, true) then
                if not g.used[model] then
                    return e.ped
                end
                same = e.ped
            end
        end
    end
    return Donor.get(g.used) or same
end

-- `ped`'s clothes are on one of them now.
function M.wears(g: Group, ped: string?)
    if ped ~= nil then
        g.worn[ped] = true
    end
end

-- Asked for and not there yet when the ride ended or the cab came: deleted once they appear.
type Stray = { model: string, born: Point, before: { [string]: boolean }, t: number }
local strays: { Stray } = {}

local function delete(ped: string)
    call("ENTITY::DELETE_ENTITY", "buf->", handle_buffer(ped))
end

local function made(model: string, born: Point, before: { [string]: boolean }): string?
    for _, p in Peds.of_model(born.x, born.y, born.z, 8, model) do
        if not before[p] and Peds.ours(p) then
            return p
        end
    end
    return nil
end

function M.tick(dt: number)
    for i = #strays, 1, -1 do
        local s = strays[i]
        s.t += dt
        local p = made(s.model, s.born, s.before)
        if p ~= nil then
            delete(p)
        end
        if p ~= nil or s.t > FIND_LIMIT then
            table.remove(strays, i)
        end
    end
end

local function no_more(g: Group, why: string)
    local m = g.make
    if m ~= nil and m.phase == "find" then
        table.insert(strays, { model = m.model :: string, born = m.born, before = m.before, t = m.t })
    end
    g.make = nil
    if #g.mates + 1 < g.n then
        log(string.format("%d instead of %d people: %s", #g.mates + 1, g.n, why))
        g.n = #g.mates + 1
    end
end

local function mate_phase(m: Mate, name: string)
    m.phase, m.since, m.at = name, 0, 0
end

local function make_tick(g: Group, lead: string, dt: number)
    if #g.mates + 1 >= g.n then
        g.make = nil
        return
    end
    local place = (g.places :: { Place })[#g.mates + 2]
    if place == nil then
        no_more(g, "no place for them")
        return
    end
    local m: Make = g.make or { phase = "ask", wait = U.clock + MAKE_GAP, t = 0, tries = 0, born = g.from or place, before = {}, tired = {} }
    if g.make == nil then
        g.make = m
        local lead_model = model_of(lead)
        if lead_model ~= nil then
            g.used[lead_model] = true
        end
    end
    m.t += dt
    if m.tries >= MAKE_TRIES then
        no_more(g, string.format("%d tries", m.tries))
    elseif m.phase == "ask" then
        if U.clock < m.wait then
            return
        end
        m.born = g.from or place
        local at = position(g.cab)
        if at == nil or distance(at, m.born) < SPAWN_GAP then
            no_more(g, "the cab is too near")
            return
        elseif g.from ~= nil and Nav.visible(m.born, 1.5) and distance(at, m.born) < 80 then
            no_more(g, "where they come from is in view")
            return
        end
        local ahead = if #g.mates > 0 then g.mates[#g.mates].ped else lead
        local ap = position(ahead)
        if ap ~= nil and distance(ap, m.born) < BORN_CLEAR and g.from ~= nil then
            return
        end
        local from = donor(g, m.born, m.tired)
        local model = if from ~= nil then model_of(from) else nil
        if from == nil or model == nil then
            if not m.alone then
                m.alone = true
                log("nobody near or held whose clothes the next one could have: looked for until the cab is near")
            end
            m.wait = U.clock + LOOK_AGAIN
            return
        end
        m.donor, m.model, m.before = from, model, {}
        for _, p in Peds.of_model(m.born.x, m.born.y, m.born.z, 8, model) do
            m.before[p] = true
        end
        local ok, queued = call("VISE::_CREATE_PED", "u64,v3,f32->i32", model, m.born.x, m.born.y, m.born.z,
            math.deg(if g.from ~= nil then toward(m.born, place) else place.h) % 360)
        m.t = 0
        if ok and queued == 1 then
            m.phase = "find"
        else
            m.tries += 1
            m.wait = U.clock + 1
        end
    else
        local model = m.model :: string
        local p = made(model, m.born, m.before)
        if p ~= nil then
            m.phase, m.wait = "ask", U.clock + MAKE_GAP
            if not Person.dress(p, model, m.donor, m.born) then
                m.tired[m.donor :: string] = true
                m.tries += 1
                delete(p)
                return
            end
            g.used[model] = true
            M.wears(g, m.donor)
            Donor.release(m.donor)
            m.tries, m.alone = 0, nil
            Person.take(p)
            local mate: Mate = { ped = p, place = place, phase = "", since = 0, at = 0, start_at = 0, tries = 0, barred = {}, limit = 0,
                unseated = 0 }
            table.insert(g.mates, mate)
            log(string.format("person %d of %d is there: model %s, %s", #g.mates + 1, g.n, model, Peds.describe(p)))
            if g.from ~= nil and Walk.start(p, place, 0.3) then
                mate_phase(mate, "walk")
            else
                mate_phase(mate, "ring")
                joins(g.ring, p, place)
            end
        elseif m.t > FIND_LIMIT then
            m.phase = "ask"
            m.tries += 1
        end
    end
end

-- Whatever one of them walks or gets into: over, and they face the driver.
local function halts(m: Mate)
    Walk.forget(m.ped)
    Board.forget(m.ped)
    Bench.forget(m.ped)
    call("TASK::CLEAR_PED_TASKS", "h,b->", m.ped, false)
    face(m.ped, H.player_ped())
    mate_phase(m, "calm")
end

-- Every tick while the lead waits. `near`: the cab comes, they put away what they have and turn to it, not all at once.
local CALL_SPREAD = 1.0
function M.wait_tick(g: Group, lead: string, near: boolean, dt: number)
    if near and not g.near then
        g.near = true
        for _, m in g.mates do
            m.start_at = U.clock + math.random() * CALL_SPREAD
        end
    end
    make_tick(g, lead, dt)
    for _, m in g.mates do
        m.since += dt
        if m.phase == "walk" then
            if Walk.tick(m.ped, dt) ~= "walking" then
                if g.near then
                    halts(m)
                else
                    mate_phase(m, "ring")
                    joins(g.ring, m.ped, m.place)
                end
            end
        elseif m.phase == "ring" and g.near and U.clock >= m.start_at then
            drops_out(g.ring, m.ped)
            mate_phase(m, "called")
        elseif m.phase == "called" then
            if Fare.unwait(m.ped) then
                face(m.ped, H.player_ped())
                mate_phase(m, "calm")
            end
        elseif m.phase == "seated" then
            Person.keep_seated(m.ped)
        end
    end
    ring_tick(g.ring, dt)
end

local function nobody_sent(g: Group)
    g.standing, g.ways, g.off, g.turn, g.doors, g.round_at, g.over, g.stood = {}, {}, {}, {}, {}, {}, {}, nil
end

local ON_THE_WAY = { hold = true, unwait = true, approach = true, behind = true, around = true, enter = true }
function M.stays(g: Group)
    g.given = false
    nobody_sent(g)
    for _, m in g.mates do
        if ON_THE_WAY[m.phase] and not Board.on_seat(m.ped, g.cab) then
            if m.phase == "hold" or m.phase == "unwait" then
                mate_phase(m, "called")
            else
                halts(m)
            end
        end
    end
end

-- Getting in. The seats are given out before anybody moves: the shortest ways in all, the front one only when it saves some.
-- Who has to walk round the cab sets out first, the one for the front last. Of two who come to one side the same way, the one for the
-- farther door goes first: else one waits at the near door in the other's way.
local OUT, END = 1.9, 3.2
local FRONT_COSTS = 3
local CORNER = 0.8
local AROUND_AT, AROUND_NEXT, REAR_AT, FRONT_AT = 0, 1.0, 0.7, 2.0
local NEXT = 0.3
local DOOR_FRONT, DOOR_REAR = -0.3, -1.2
local ENTER_SECONDS, ENTER_A_METRE, SEAT_TRIES, AROUND_RANGE = 12, 0.9, 4, 8
local LEFT_THERE = 60

-- The cheapest way to give `n` people `m` seats.
local function assign(n: number, m: number, cost: (number, number) -> number): { number }
    local best: { number }, least = {}, math.huge
    local used: { [number]: boolean }, now: { number } = {}, {}
    local function go(i: number, sum: number)
        if i > n then
            if sum < least then
                best, least = table.clone(now), sum
            end
            return
        end
        for k = 1, m do
            if not used[k] then
                used[k], now[i] = true, k
                go(i + 1, sum + cost(i, k))
                used[k] = false
            end
        end
    end
    go(1, 0)
    return best
end

local function door_of(cab: string, seat: number): number
    return Cabs.door_of_seat(cab, seat) or (if seat == 0 then DOOR_FRONT else DOOR_REAR)
end

-- How far it is to a seat, and by which end of the cab (1 the front, -1 the back; nil: they are on its side).
local function way_to(at: { f: number, r: number }, side: string?, door: number): (number, number?)
    local s = if side == "left" then -1 else 1
    if at.r * s > 0.5 then
        return math.sqrt((at.f - door) ^ 2 + (at.r - s * OUT) ^ 2), nil
    end
    local least, by = math.huge, 1
    for _, e in { 1, -1 } do
        local d = math.sqrt((at.f - e * END) ^ 2 + (at.r + s * OUT) ^ 2) + 2 * OUT + math.abs(e * END - door)
        if d < least then
            least, by = d, e
        end
    end
    return least, by
end

local function legs(at: Leg, side: string?, door: number, by: number?): { Leg }
    local s = if side == "left" then -1 else 1
    local list: { Leg } = {}
    if by ~= nil and at.r * s < OUT - CORNER then
        if at.f * by < END - CORNER and at.r * s < 0 then
            table.insert(list, { f = by * END, r = -s * OUT })
        end
        table.insert(list, { f = by * END, r = s * OUT })
    end
    table.insert(list, { f = door, r = s * OUT })
    return list
end

local function apart(a: Leg, b: Leg): number
    return math.sqrt((a.f - b.f) ^ 2 + (a.r - b.r) ^ 2)
end

local WALK, MEET, STEP = 1.4, 0.8, 0.3
local function meet(a: Leg, to_a: { Leg }, b: Leg, to_b: { Leg }): boolean
    if apart(b, to_b[#to_b]) < CORNER then
        return false
    end
    local i, k = 1, 1
    local function on(p: Leg, list: { Leg }, n: number): (Leg, number)
        local left = STEP * WALK
        while list[n] ~= nil do
            local d = apart(p, list[n])
            if d > left then
                return { f = p.f + (list[n].f - p.f) * left / d, r = p.r + (list[n].r - p.r) * left / d }, n
            end
            p, left, n = list[n], left - d, n + 1
        end
        return p, n
    end
    while to_a[i] ~= nil and to_b[k] ~= nil do
        if apart(a, b) < MEET then
            return true
        end
        a, i = on(a, to_a, i)
        b, k = on(b, to_b, k)
    end
    return false
end

local function outside(g: Group): { Mate }
    local out: { Mate } = {}
    for _, m in g.mates do
        if m.phase ~= "seated" and not Board.on_seat(m.ped, g.cab) then
            table.insert(out, m)
        end
    end
    return out
end

-- The ride goes on without them.
local function left_behind(g: Group, m: Mate, why: string)
    log(string.format("one of %d stays behind: %s", #g.mates + 1, why))
    drops_out(g.ring, m.ped)
    Walk.forget(m.ped)
    Board.forget(m.ped)
    Bench.forget(m.ped)
    call("TASK::CLEAR_PED_TASKS", "h,b->", m.ped, false)
    Fare.release(m.ped, nil, nil, nil, nil, nil, true)
    table.remove(g.mates, table.find(g.mates, m) :: number)
end

local LEAF_AT, LEAF_OUT = 0.5, OUT + 0.6
local function past_door(at: Leg, way: { Leg }, door: Leg): boolean
    local s, edge, from = math.sign(door.r), door.f + LEAF_AT, at
    for _, to in way do
        if (from.f - edge) * (to.f - edge) < 0 then
            local r = (from.r + (to.r - from.r) * (edge - from.f) / (to.f - from.f)) * s
            if r > 0 and r < LEAF_OUT then
                return true
            end
        end
        from = to
    end
    return false
end

local BEHIND, IN_THE_WAY, WAITS_BEHIND = 0.3, 0.8, 3
local function between(px: number, py: number, tx: number, ty: number, qx: number, qy: number): boolean
    local dx, dy = tx - px, ty - py
    local d = math.max(0.01, math.sqrt(dx * dx + dy * dy))
    local ahead = ((qx - px) * dx + (qy - py) * dy) / d
    return ahead > BEHIND and ahead < d and math.abs((qx - px) * dy - (qy - py) * dx) / d < IN_THE_WAY
end

-- Who stands behind another sets out after them, at the latest WAITS_BEHIND seconds on.
function M.sets_out(g: Group, ped: string, since: number): boolean
    local wait = g.round_at[ped]
    if wait ~= nil then
        g.stood = g.stood or (if Board.stands(g.cab) then U.clock else nil)
        if g.stood == nil or U.clock < g.stood + wait then
            return false
        end
        since = math.max(since, g.stood + wait)
    end
    local to, p = g.standing[ped], position(ped)
    if to ~= nil and p ~= nil and U.clock - since < WAITS_BEHIND then
        for o in g.standing do
            local q = if o ~= ped then position(o) else nil
            if q ~= nil and between(p.x, p.y, to.x, to.y, q.x, q.y) then
                return false
            end
        end
        local mine, a = g.ways[ped], Board.seen_from(g.cab, p)
        for o in g.off do
            local q = position(o)
            local b = if q ~= nil and not Board.on_seat(o, g.cab) then Board.seen_from(g.cab, q) else nil
            if a ~= nil and b ~= nil and meet(a, mine(a), b, g.ways[o](b)) then
                return false
            end
        end
        if g.standing[g.over[ped] or ""] ~= nil then
            return false
        end
        for o, turn in g.turn do
            local q = if turn < (g.turn[ped] or 0) and not Board.on_seat(o, g.cab) then position(o) else nil
            local b = if q ~= nil then Board.seen_from(g.cab, q) else nil
            if b ~= nil and past_door(b, g.ways[o](b), g.doors[ped]) then
                return false
            end
        end
    end
    g.standing[ped], g.off[ped] = nil, if g.ways[ped] ~= nil then true else nil
    return true
end

local function order(cab: string, seats: { number }, got: { number }, at: { { f: number, r: number } }): ({ number }, { number? })
    local after: { number }, ends: { number? } = {}, {}
    for i, k in got do
        local seat = seats[k]
        local _, by = way_to(at[i], Cabs.side_of_seat(cab, seat), door_of(cab, seat))
        ends[i], after[i] = by, if by ~= nil then AROUND_AT elseif seat == 0 then FRONT_AT else REAR_AT
    end
    local f = table.find(got, table.find(seats, 0) or -1)
    for r, k in got do
        local rear = seats[k]
        if f == nil or r == f or Cabs.side_of_seat(cab, rear) ~= Cabs.side_of_seat(cab, 0) or ends[r] ~= ends[f] then
            continue
        end
        local front_first = if ends[f] ~= nil then ends[f] == -1 else at[f].f < door_of(cab, rear)
        local one, two = if ends[f] ~= nil then AROUND_AT else REAR_AT, if ends[f] ~= nil then AROUND_NEXT else FRONT_AT
        after[f], after[r] = if front_first then one else two, if front_first then two else one
    end
    return after, ends
end

local function first_goal(cab: string, seat: number, by: number?): (number, number)
    local s = if Cabs.side_of_seat(cab, seat) == "left" then -1 else 1
    if by ~= nil then
        return by * END, -s * OUT
    end
    return door_of(cab, seat), s * OUT
end

-- The cab stands for them. `lead`: the lead when outside too, whose seat and when they set out are answered, and the seats nobody got.
function M.board(g: Group, lead: string?): (number?, { number }, number)
    no_more(g, "the cab is here")
    g.given = true
    nobody_sent(g)
    local seats = Cabs.free_seats(g.cab, nil)
    local out = outside(g)
    local first = if lead ~= nil then 1 else 0
    while #out > 0 and #out + first > #seats do
        left_behind(g, table.remove(out) :: Mate, "no seat is free for them")
    end
    local people: { string } = {}
    if lead ~= nil then
        table.insert(people, lead)
    end
    for _, m in out do
        table.insert(people, m.ped)
    end
    local at: { { f: number, r: number } } = {}
    for i, ped in people do
        local p = position(ped)
        at[i] = (if p ~= nil then Board.seen_from(g.cab, p) else nil) or { f = 0, r = OUT }
    end
    local got = assign(#people, #seats, function(i: number, k: number): number
        local d = way_to(at[i], Cabs.side_of_seat(g.cab, seats[k]), door_of(g.cab, seats[k]))
        -- the square: of two sums alike, the one where who is ahead goes to the farther door
        return d + d * d * 0.001 + (if seats[k] == 0 then FRONT_COSTS else 0)
    end)
    local after, ends = order(g.cab, seats, got, at)
    local function to_corner(i: number): number
        local way, sum, from = legs(at[i], Cabs.side_of_seat(g.cab, seats[got[i]]), 0, ends[i]), 0, at[i]
        for n = 1, #way - 1 do
            sum, from = sum + apart(from, way[n]), way[n]
        end
        return sum
    end
    local function door(i: number): Leg
        local seat = seats[got[i]]
        return { f = door_of(g.cab, seat), r = if Cabs.side_of_seat(g.cab, seat) == "left" then -OUT else OUT }
    end
    local changed: { [number]: boolean } = {}
    for _ = 1, #people + 1 do
        local a, b = 0, 0
        for i in people do
            local x, y = first_goal(g.cab, seats[got[i]], ends[i])
            for k in people do
                if after[k] > after[i] and (between(at[i].f, at[i].r, x, y, at[k].f, at[k].r)
                    or ends[i] ~= nil and ends[k] == ends[i] and to_corner(k) < to_corner(i)) then
                    a, b = i, k
                end
            end
        end
        if a == 0 then
            break
        end
        local pair = math.min(a, b) * 10 + math.max(a, b)
        if changed[pair] then
            if past_door(at[a], legs(at[a], Cabs.side_of_seat(g.cab, seats[got[a]]), door(a).f, ends[a]), door(b)) then
                got[a], got[b] = got[b], got[a]
                after, ends = order(g.cab, seats, got, at)
            end
            after[a], after[b] = math.max(after[a], after[b]), math.min(after[a], after[b])
            log(string.format("person %d is nearer than person %d with either seat: person %d goes first", b, a, b))
            break
        end
        changed[pair] = true
        log(string.format("person %d is nearer than person %d, who goes first: they change seats", b, a))
        got[a], got[b] = got[b], got[a]
        after, ends = order(g.cab, seats, got, at)
    end
    local turns: { number }, straight = {}, 0
    for i in people do
        table.insert(turns, i)
    end
    table.sort(turns, function(a: number, b: number): boolean
        return after[a] < after[b] or (after[a] == after[b] and a < b)
    end)
    for turn, i in turns do
        g.turn[people[i]], g.doors[people[i]] = turn, door(i)
        if ends[i] ~= nil then
            g.round_at[people[i]] = after[i]
            local far = Cabs.side_of_seat(g.cab, seats[got[i]]) or "right"
            local over = table.find(got, table.find(seats, Cabs.rear_seat(g.cab, if far == "left" then "right" else "left") or -1) or -1)
            if over ~= nil and seats[got[i]] ~= 0 and Board.no_way_round(people[i], g.cab, far, door(i).f) then
                g.over[people[over]] = people[i]
            end
        else
            after[i] = straight * NEXT
            straight += 1
        end
    end
    local lead_seat: number?, lead_after = nil, 0
    local rest = table.clone(seats)
    for i, ped in people do
        local seat = seats[got[i]]
        if seat == nil then
            continue
        end
        table.remove(rest, table.find(rest, seat) :: number)
        local side = Cabs.side_of_seat(g.cab, seat)
        local by = ends[i]
        g.ways[ped] = function(from: Leg): { Leg }
            return legs(from, side, door_of(g.cab, seat), by)
        end
        g.standing[ped] = if by ~= nil then Board.beside(g.cab, if side == "left" then "right" else "left", by * END)
            else Board.beside(g.cab, side or "right", door_of(g.cab, seat))
        log(string.format("seat %d on the %s for person %d: %s, %.1f m, sets out after %.1f s%s", seat, tostring(side), i,
            if by ~= nil then "round the cab" else "straight to it", (way_to(at[i], side, door_of(g.cab, seat))), after[i],
            if by ~= nil then " of standing" else ""))
        after[i] = if by ~= nil then 0 else after[i]
        if i <= first then
            lead_seat, lead_after = seat, after[i]
        else
            local m = out[i - first]
            drops_out(g.ring, m.ped)
            m.seat, m.start_at, m.tries, m.barred, m.held_at, m.across = seat, U.clock + after[i], 0, {}, nil, nil
            mate_phase(m, "hold")
        end
    end
    g.lead_seat = lead_seat
    return lead_seat, rest, lead_after
end

local go_in: (Group, Mate) -> () = nil :: any

-- Somebody else got into the seat meanwhile.
local function taken(g: Group, m: Mate): boolean
    local ok, who = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", g.cab, m.seat)
    return ok and who ~= m.ped and exists(who)
end

-- Not in by this seat: another free one nobody of theirs has and they have not tried, else they stay behind.
local function other_seat(g: Group, m: Mate, why: string)
    m.barred[m.seat :: number] = true
    for _, s in Cabs.free_seats(g.cab, nil) do
        local free = not m.barred[s] and (s ~= g.lead_seat or g.lead_in)
        for _, o in g.mates do
            free = free and (o.seat ~= s or o.phase == "seated")
        end
        if free then
            log(string.format("seat %d: %s, seat %d instead", m.seat or -1, why, s))
            m.seat, m.tries = s, 0
            go_in(g, m)
            return
        end
    end
    left_behind(g, m, why)
end

-- On the seat's side the game's own enter task, else round the cab first (ober_board).
go_in = function(g: Group, m: Mate)
    local seat = m.seat :: number
    if Bench.passing(m.ped, seat) then
        mate_phase(m, "behind")
        return
    end
    if taken(g, m) then
        other_seat(g, m, "somebody else sits there")
        return
    end
    if Cabs.locked(g.cab) then
        -- a task given now does nothing and is gone
        m.start_at = U.clock + 0.5
        mate_phase(m, "hold")
        return
    end
    m.tries += 1
    if m.tries > SEAT_TRIES then
        other_seat(g, m, string.format("%d tries", SEAT_TRIES))
        return
    end
    local at, p = position(g.cab), position(m.ped)
    local d = if at ~= nil and p ~= nil then distance(at, p) else 0
    local wants = Cabs.side_of_seat(g.cab, seat)
    local side, clear = Board.side_of(g.cab, m.ped)
    if wants ~= nil and side ~= nil and (side ~= wants or not clear) then
        local near = if d > AROUND_RANGE then Board.near(g.cab, m.ped) else nil
        if near ~= nil and Walk.start(m.ped, near :: Point, 0.5) then
            mate_phase(m, "approach")
        elseif Board.around(m.ped, g.cab, wants, Cabs.door_of_seat(g.cab, seat)) then
            mate_phase(m, "around")
        elseif not m.across and Bench.across(m.ped, g.cab, seat, 1.0) then
            m.across = true
            m.limit = ENTER_SECONDS + d * ENTER_A_METRE
            mate_phase(m, "enter")
        else
            local door = Board.beside(g.cab, wants, Cabs.door_of_seat(g.cab, seat))
            if door ~= nil and Walk.start(m.ped, door :: Point, 0.3) then
                mate_phase(m, "approach")
            else
                other_seat(g, m, "no way round the cab")
            end
        end
        return
    end
    m.limit = ENTER_SECONDS + d * ENTER_A_METRE
    Bench.enter(m.ped, g.cab, seat, 1.0)
    mate_phase(m, "enter")
end

local function sits(g: Group, m: Mate): boolean
    return yes("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", m.ped, g.cab)
end

local function clear(ped: string)
    Walk.forget(ped)
    Board.forget(ped)
    Bench.forget(ped)
    call("TASK::CLEAR_PED_TASKS", "h,b->", ped, false)
end

local ON_SEAT_SECONDS = 2
local function board_mate(g: Group, m: Mate, dt: number)
    m.since += dt
    m.at += dt
    if m.phase == "hold" then
        if U.clock >= m.start_at then
            mate_phase(m, "unwait")
        end
    elseif m.phase == "called" then
        if Fare.unwait(m.ped) then
            face(m.ped, H.player_ped())
            mate_phase(m, "calm")
        end
    elseif m.phase == "unwait" then
        if Fare.unwait(m.ped) and M.sets_out(g, m.ped, m.start_at) then
            -- the walk task outlives the enter task: once seated they got out again to finish the walk
            clear(m.ped)
            go_in(g, m)
        end
    elseif m.phase == "approach" then
        if Walk.tick(m.ped, dt) ~= "walking" then
            clear(m.ped)
            go_in(g, m)
        end
    elseif m.phase == "behind" then
        if not Bench.passing(m.ped, m.seat :: number) then
            go_in(g, m)
        end
    elseif m.phase == "around" then
        if Board.tick(m.ped, dt) ~= "walking" then
            go_in(g, m)
        end
    elseif m.phase == "enter" and m.at >= 0.1 then
        m.at = 0
        local held = Board.on_seat(m.ped, g.cab)
        m.held_at = if held then m.held_at or U.clock else nil
        local sitting = sits(g, m)
        if sitting or (held and U.clock - (m.held_at :: number) > ON_SEAT_SECONDS + 1) then
            m.unseen = not sitting
            local ok, seat = call("PED::GET_SEAT_PED_IS_USING", "h->i32", m.ped)
            log(string.format("person sits in seat %s, given %d, %.1f s after the enter task", tostring(ok and seat), m.seat or -1, m.since))
            -- no ragdoll while riding: a crash would throw them out of the car
            call("PED::SET_PED_CAN_RAGDOLL", "h,b->", m.ped, false)
            mate_phase(m, "seated")
        elseif not held and Cabs.locked(g.cab) then
            m.start_at, m.tries = U.clock + 0.5, m.tries - 1
            mate_phase(m, "hold")
        elseif not held and (m.since > m.limit or taken(g, m)) then
            clear(m.ped)
            go_in(g, m)
        end
    end
end

-- Every tick from the word on. True once all of them sit; else, second, why the ride is off. `lead_in`: the lead sits, so the cab
-- waits for the others only; moved meanwhile, they stand and set out anew once it stands again.
function M.boards(g: Group, lead_in: boolean, dt: number): (boolean, string?)
    local at = position(g.cab)
    if at == nil then
        return false, nil
    end
    g.lead_in = lead_in
    if Board.too_fast(U.speed(g.cab)) and g.given then
        M.stays(g)
    end
    local out = outside(g)
    if lead_in and not g.given and #out > 0 and Board.stands(g.cab) then
        M.board(g, nil)
    end
    for _, m in out do
        local p = position(m.ped)
        if p ~= nil and distance(at, p) > LEFT_THERE then
            return false, "the cab drove off without one of them"
        end
    end
    for _, m in table.clone(g.mates) do
        if m.phase == "seated" then
            Person.keep_seated(m.ped)
        else
            board_mate(g, m, dt)
        end
    end
    for _, m in g.mates do
        if m.phase ~= "seated" then
            return false, nil
        end
    end
    return true, nil
end

function M.aboard(g: Group): boolean
    return #g.mates > #outside(g)
end

-- The cab is off without `lead`, one of the others aboard.
function M.gone_with(g: Group, d: number): boolean
    return d > LEFT_THERE and M.aboard(g)
end

-- On the way. The one who has been out of the seat for `limit` seconds, once.
function M.ride_tick(g: Group, limit: number, dt: number): string?
    for _, m in g.mates do
        if m.phase == "seated" then
            Person.keep_seated(m.ped)
            m.unseated = if sits(g, m) or (m.unseen and yes("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", m.ped, g.cab, false, false, false)) then 0
                else m.unseated + dt
            if m.unseated > limit then
                m.unseated = 0
                mate_phase(m, "calm")
                g.given = false
                return m.ped
            end
        end
    end
    return nil
end

-- One of the others who is dead or gone ("dead"), or is dragged out of the cab ("dragged"). `also`: those getting out at a stop on the way.
function M.hurt(g: Group, also: { string }?): (string?, string)
    for _, list in { M.others(g), also or {} } do
        for _, ped in list do
            if not exists(ped) or yes("PED::IS_PED_DEAD_OR_DYING", "h,b->b", ped, true) then
                return ped, "dead"
            elseif yes("PED::IS_PED_BEING_JACKED", "h->b", ped) then
                return ped, "dragged"
            end
        end
    end
    return nil, ""
end

function M.remove(g: Group, ped: string)
    drops_out(g.ring, ped)
    for i, m in g.mates do
        if m.ped == ped then
            Walk.forget(ped)
            Board.forget(ped)
            Exit.forget(ped)
            Bench.forget(ped)
            table.remove(g.mates, i)
            return
        end
    end
end

-- The other people themselves, those outside the cab only when `out`.
function M.others(g: Group, out: boolean?): { string }
    local list: { string } = {}
    for _, m in if out then outside(g) else g.mates do
        table.insert(list, m.ped)
    end
    return list
end

-- One of them all, by chance: who greets, who says goodbye.
function M.someone(g: Group?, lead: string): string
    local n = if g ~= nil then #g.mates else 0
    local k = math.random(0, n)
    return if g ~= nil and k > 0 then g.mates[k].ped else lead
end

local function words(cab: string, people: { string }, goal: Point?, first: string?): { [string]: number }
    local line, after = table.clone(people), {}
    first = first or Exit.behind_front(cab, people, goal)
    if first ~= nil then
        table.insert(line, 1, table.remove(line, table.find(line, first) :: number) :: string)
    end
    for i, ped in line do
        after[ped] = Exit.GAP * (i - 1)
    end
    return after
end

function M.lead_waits(g: Group, lead: string): number
    local people = M.others(g)
    table.insert(people, 1, lead)
    return words(g.cab, people)[lead]
end

-- Who gets out at a stop on the way: `n` of the others, never the lead, first who sits on the side of `goal`: each by their own door, and
-- nobody has to make room.
function M.first_out(g: Group, n: number, goal: Point?): { string }
    local at = if goal ~= nil then Board.seen_from(g.cab, goal :: Point) else nil
    local side = if at == nil then nil elseif at.r < 0 then "left" else "right"
    local list: { string }, far: { string } = {}, {}
    for _, m in g.mates do
        table.insert(if m.seat ~= nil and Cabs.side_of_seat(g.cab, m.seat :: number) == side then list else far, m.ped)
    end
    table.move(far, 1, #far, #list + 1, list)
    while #list > n do
        table.remove(list)
    end
    local behind = Exit.behind_front(g.cab, list, nil)
    if behind ~= nil then
        table.insert(list, 1, table.remove(list, table.find(list, behind) :: number) :: string)
    end
    return list
end

-- They leave the ride at a stop on the way: a group of their own from here on, without the first of them (`part` leads by that one).
function M.apart(g: Group, people: { string }): Group
    local few = M.new(#people, g.cab)
    for i = #g.mates, 1, -1 do
        local at = table.find(people, g.mates[i].ped)
        if at ~= nil then
            local m = table.remove(g.mates, i) :: Mate
            if at > 1 then
                table.insert(few.mates, 1, m)
            end
        end
    end
    g.n = #g.mates + 1
    return few
end

-- At the stop: out one after another behind the lead, each on the side of the goal where the bench lets them.
function M.gets_out(g: Group, lead: string, goal: Point?, traffic: number?)
    local people = M.others(g)
    table.insert(people, 1, lead)
    local after = words(g.cab, people, goal, Exit.pair(g.cab, people, goal, traffic))
    if after[lead] == 0 then
        Exit.start(lead, g.cab, goal, traffic)
    else
        g.lead_out = { ped = lead, at = U.clock + after[lead] }
    end
    for _, m in g.mates do
        m.start_at = U.clock + after[m.ped]
        mate_phase(m, if m.phase == "seated" then "sits" else "out")
    end
end

function M.all_out(g: Group, goal: Point?, traffic: number?, stands: boolean, dt: number): (boolean, boolean)
    local all, slides = true, false
    local l = g.lead_out
    if l ~= nil then
        if U.clock >= l.at and not Exit.waits_for_door(l.ped, g.cab) then
            g.lead_out = nil
            Exit.start(l.ped, g.cab, goal, traffic)
        else
            all = false
        end
    end
    for _, m in g.mates do
        if m.phase == "sits" and U.clock >= m.start_at and not Exit.waits_for_door(m.ped, g.cab) then
            Exit.start(m.ped, g.cab, goal, traffic)
            mate_phase(m, "leave")
        elseif m.phase == "leave" then
            if Exit.sliding(m.ped, dt, stands) then
                slides = true
            elseif not sits(g, m) then
                mate_phase(m, "out")
            end
        end
        all = all and m.phase == "out"
    end
    return all, slides
end

-- After the ride. They are ober_fare's from here on, each held (`Fare.Hold`) by what they do together: "out" (until all are out
-- of the cab and have put away what they had), "look" (for a round's place on the lead's way), "gather", "stand", then "go":
-- the lead first, the others where the lead goes.
type Party = { people: { string }, all: { string }, head: string, cab: string?, clock: number, st: number, stage: string, hangs: boolean,
    round: Round?, ring: Ring, said: { [string]: string }, faced: { [string]: boolean }, stay: number,
    off_at: number?, yard: Drops.Yard?, lot: Drops.Lot?, things: number, look_at: number, lot_looks: number, why: string,
    fall: boolean }

-- A group stands about first in this share of the places made for it (a bar, a park), so long.
M.HANGS = 0.6
local STAY_MIN, STAY_MAX = 15, 30
local OUT_LIMIT, LOOK_LIMIT, GO_LIMIT = 8, 6, 12
local FOLLOW_AT, FOLLOW_GAP = 0.4, 0.5
local LOT_EVERY, LOT_LOOKS, LOT_NEAR, LOT_SHORT = 0.5, 2, 10, 2
local FRONT = 0.6
-- Where on the lead's way, metres before its end, and how far beside it: clear of the door.
local BEFORE_DOOR = { 5, 7, 9, 12, 4, 15 }
local BESIDE = { 1.5, -1.5, 2.4, -2.4, 3.3, -3.3 }

local function along(path: { Point }): { { base: Point, q: Point } }
    local out: { { base: Point, q: Point } } = {}
    for _, back in BEFORE_DOOR do
        local left = back
        for i = #path, 2, -1 do
            local a, b = path[i], path[i - 1]
            local d = distance(a, b)
            if d >= left and d > 0.01 then
                local s = left / d
                local p = { x = a.x + (b.x - a.x) * s, y = a.y + (b.y - a.y) * s, z = a.z + (b.z - a.z) * s }
                local ux, uy = (b.x - a.x) / d, (b.y - a.y) / d
                for _, o in BESIDE do
                    table.insert(out, { base = p, q = { x = p.x - uy * o, y = p.y + ux * o, z = p.z } })
                end
                break
            end
            left -= d
        end
    end
    return out
end

local function stage(p: Party, name: string)
    p.stage, p.st = name, 0
end

-- Who is nearest is there first and takes the far place; the others the one nearest to them.
local function gather(p: Party, places: { Place })
    local near: { { ped: string, at: Point, d: number } } = {}
    for _, ped in p.people do
        local at = position(ped) or places[1]
        table.insert(near, { ped = ped, at = at, d = distance(at, places[1]) })
    end
    table.sort(near, function(a: { ped: string, at: Point, d: number }, b: { ped: string, at: Point, d: number }): boolean
        return a.d < b.d
    end)
    for i, e in near do
        local best = 1
        for k, q in places do
            if i > 1 and distance(q, e.at) < distance(places[best], e.at) then
                best = k
            end
        end
        local place = table.remove(places, best) :: Place
        adds(p.ring, e.ped, place).phase = "walks"
        Walk.start(e.ped, place, 0.3)
    end
end

local PLANS = { plan = true, yard_plan = true, ready = true, yard_ready = true, no_way = true, held = true }

local function off(p: Party, why: string, fall: boolean)
    p.why, p.fall = why, fall
    stage(p, "off")
end

local function moves_on(p: Party)
    if p.yard == nil or #p.people < 2 then
        stage(p, "go")
    elseif p.stage == "stand" then
        off(p, "after a round by the stop", false)
    else
        stage(p, "choose")
    end
    p.head = if p.yard ~= nil then p.people[1] or p.head else p.head
end

local function in_the_way(q: Drops.Place): string?
    local on = if Scen.stands(q.kind) then Clear.stands_on(q) else nil
    if on ~= nil then
        return on .. " stands on one"
    end
    local fx, fy = -math.sin(math.rad(q.heading)), math.cos(math.rad(q.heading))
    return if q.kind == 0 and blocked({ x = q.x + fx * FRONT, y = q.y + fy * FRONT, z = q.z }, { x = q.x - fx * BEYOND, y = q.y - fy * BEYOND, z = q.z })
        then "no room at one" else nil
end

local function lot_taken(p: Party, lot: Drops.Lot): boolean
    if p.st < p.look_at then
        return false
    end
    p.look_at = p.st + LOT_EVERY
    local there = false
    for _, q in lot do
        there = there or Scen.taken("", q, p.all, true)
    end
    p.lot_looks = if there then p.lot_looks + 1 else 0
    return p.lot_looks >= LOT_LOOKS
end

local function choose_tick(p: Party)
    local lot, ways, more = Fare.lot(p.head)
    if not more then
        local had = #Drops.lots(p.yard :: Drops.Yard, #p.people) > 0
        off(p, string.format("no places for %d %s", #p.people, if not had then "here" elseif p.why == "" then "within reach" else "left, " .. p.why), had)
        return
    elseif lot == nil then
        return
    end
    local l = lot :: Drops.Lot
    local why: string? = nil
    if p.lot ~= l then
        p.lot, p.things, p.look_at, p.lot_looks = l, 0, 0, 0
    end
    if p.things < #l then
        p.things += 1
        why = in_the_way(l[p.things])
        if why == nil then
            return
        end
    elseif lot_taken(p, l) then
        why = "somebody stands there"
    end
    if why ~= nil then
        log(string.format("the places for %d at %.1f %.1f: %s", #p.people, l[1].x, l[1].y, why))
        p.why = why :: string
        Fare.next_lot(p.head)
    elseif p.lot_looks == 0 then
        for k, ped in p.people do
            local q = l[k]
            local s = adds(p.ring, ped, { x = q.x, y = q.y, z = q.z, h = math.rad(q.heading), kind = q.kind })
            s.phase, s.way = "waits", ways[k]
        end
        log(string.format("%d to places beside each other at %.1f %.1f (%s), %.0f m", #p.people, l[1].x, l[1].y,
            if l[2].kind == 0 then "round a spot" else "the map's", distance(position(p.head) or l[1], l[1])))
        p.look_at = 0
        stage(p, "walk")
    end
end

local function walk_tick(p: Party, dt: number)
    local all, near = true, false
    for k, s in p.ring do
        local at = position(s.ped)
        local short = if at ~= nil then distance(at :: Point, s.place) else math.huge
        near = near or short < LOT_NEAR
        if s.phase == "waits" then
            all = false
            if k == 1 or p.st >= FOLLOW_AT + FOLLOW_GAP * (k - 1) then
                Fare.to_place(s.ped, s.way :: Fare.Way, s.place, s.place.h, s.does)
                s.phase = "walks"
            end
        elseif s.phase == "walks" then
            local state = Walk.tick(s.ped, dt)
            if state == "walking" then
                all = false
            elseif state == "there" or short < LOT_SHORT then
                gets_there(s, p.ring)
            else
                off(p, string.format("a walk to their places ended %.0f m short", short), true)
                return
            end
        end
    end
    turn_tick(p.ring)
    if near and lot_taken(p, p.lot :: Drops.Lot) then
        off(p, "somebody stands at their places", true)
    elseif all and p.lot_looks == 0 then
        log(string.format("%d are at their places after %.1f s", #p.ring, p.st))
        stage(p, "places")
    end
end

local function party_tick(p: Party, dt: number)
    p.st += dt
    for i = #p.people, 1, -1 do
        local ped = p.people[i]
        if not exists(ped) or Fare.phase(ped) == nil or (p.stage ~= "go" and not Fare.held(ped)) then
            drops_out(p.ring, ped)
            table.remove(p.people, i)
            p.off_at = if ped == p.head then U.clock else p.off_at
        end
    end
    if p.yard ~= nil and p.people[1] ~= nil and (p.stage == "out" or p.stage == "look" or p.stage == "choose") then
        p.head = p.people[1]
        if #p.people > 1 then
            Fare.plan_for(p.head, #p.people)
        else
            stage(p, "go")
        end
    end
    if p.stage == "out" then
        local all = true
        for i, ped in p.people do
            local _, out = Fare.phase(ped)
            local free = out and Fare.unwait(ped)
            if free and not p.faced[ped] then
                p.faced[ped] = true
                face(ped, p.people[if i > 1 then 1 else 2])
            end
            all = all and free
        end
        if all or p.st > OUT_LIMIT then
            if p.cab ~= nil and exists(p.cab) then
                Fare.shut_doors(p.cab :: string)
            end
            if p.hangs and #p.people > 1 then
                stage(p, "look")
            else
                moves_on(p)
            end
        end
    elseif p.stage == "look" then
        local path = Fare.path(p.head)
        if path == nil then
            if p.st > LOOK_LIMIT or Fare.phase(p.head) == "no_way" then
                moves_on(p)
            end
            return
        end
        local r: Round = p.round or { n = #p.people, people = p.people, face = position(p.head) or path[1], cands = along(path), i = 0, why = {} }
        p.round = r
        local state, places = round_tick(r)
        if state == "none" then
            moves_on(p)
        elseif places ~= nil then
            gather(p, places)
            stage(p, "gather")
        end
    elseif p.stage == "gather" then
        local all = true
        for _, s in p.ring do
            if s.phase == "walks" then
                if Walk.tick(s.ped, dt) == "walking" then
                    all = false
                else
                    gets_there(s, p.ring)
                end
            end
        end
        ring_tick(p.ring, dt)
        if all then
            p.stay = STAY_MIN + math.random() * (STAY_MAX - STAY_MIN)
            log(string.format("%d stand together after %.1f s, for %.0f s", #p.ring, p.st, p.stay))
            stage(p, "stand")
        end
    elseif p.stage == "stand" then
        ring_tick(p.ring, dt)
        if p.st > p.stay or #p.people < 2 then
            p.ring = {}
            moves_on(p)
        end
    elseif p.stage == "choose" then
        choose_tick(p)
    elseif p.stage == "walk" then
        walk_tick(p, dt)
    elseif p.stage == "places" then
        ring_tick(p.ring, dt)
        for _, s in p.ring do
            Fare.at_place(s.ped, s.does)
        end
    elseif p.stage == "off" then
        Fare.off(p.people, p.why, p.fall)
    elseif p.stage == "go" then
        local phase = Fare.phase(p.head)
        for k, ped in p.people do
            if p.said[ped] ~= nil or not Fare.unwait(ped) then
                continue
            end
            if ped == p.head then
                p.said[ped], p.off_at = "go", U.clock
            elseif phase == nil or p.st > GO_LIMIT
                or (p.off_at ~= nil and not PLANS[phase] and U.clock - (p.off_at :: number) >= FOLLOW_AT + FOLLOW_GAP * (k - 1)) then
                p.said[ped] = "with"
            end
        end
    end
end

-- The ride is over for all of them. `lead`: the one ober_ride has just released (nil: they have gone another way). `how`:
-- "release", or "flee" and "own" for those outside the cab (Fare.flee, Fare.own).
function M.part(g: Group, lead: string?, how: string, to: Fare.Goal_of, hangs: boolean)
    no_more(g, "the ride is over")
    g.ring = {}
    local people: { string } = {}
    if lead ~= nil and Fare.phase(lead) ~= nil then
        table.insert(people, lead)
    end
    for _, m in g.mates do
        Walk.forget(m.ped)
        Board.forget(m.ped)
        Exit.forget(m.ped)
        Bench.forget(m.ped)
        local inside = yes("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", m.ped, g.cab, false, false, false)
        if how == "flee" and not inside then
            Fare.flee(m.ped)
        elseif how == "own" and not inside then
            Fare.own(m.ped)
        else
            table.insert(people, m.ped)
        end
    end
    g.mates = {}
    local head = people[1]
    if head == nil then
        return
    elseif #people == 1 then
        if head ~= lead then
            Fare.release(head, g.cab, to.door, to.yard, to.home, to.no_way_in, to.stranded)
        end
        return
    end
    local p: Party = { people = people, all = table.clone(people), head = head, cab = g.cab, clock = 0, st = 0, stage = "out",
        hangs = hangs and math.random() < M.HANGS, ring = {}, said = {}, faced = {}, stay = 0,
        yard = if to.door == nil then to.yard else nil, things = 0, look_at = 0, lot_looks = 0, why = "", fall = false }
    local function hold(ped: string): Fare.Hold
        return function(dt: number): string
            if p.clock ~= U.clock then
                p.clock = U.clock
                party_tick(p, dt)
            end
            return p.said[ped] or "stay"
        end
    end
    local after = words(g.cab, people)
    for k, ped in people do
        if ped == lead then
            Fare.lead(ped, hold(ped))
        else
            Fare.join(ped, g.cab, head, k - 1, hold(ped), to, after[ped])
        end
    end
    log(string.format("%d people leave together%s", #people, if p.hangs then ", standing about first" else ""))
end

return M
