--!strict
-- Getting in. Sent to a seat across the cab the game walks through the driver's door and pulls the player out:
-- the fare walks round first.

local U = require("ober_util")
local Text = require("ober_text")
local Line = require("ober_line")
local Walk = require("ober_walk")
local Doors = require("ober_doors")
local call, log, distance, position = U.call, U.log, U.distance, U.position

local M = {}

type Point = { x: number, y: number, z: number }
type Leg = { f: number, r: number }
type Way = { name: string, legs: { Leg }, length: number, shut: boolean }
type Around = { cab: string, to: number, door: number, legs: { Leg }, at: number, t: number, limit: number, goal: Point, name: string,
    tried: { [string]: boolean }, pace: number?, mark: Point, moved_at: number, hung: boolean? }

local walks: { [string]: Around } = {}
local LEG_DONE, LEG_SECONDS = 1.2, 4
-- A runner gets the next leg before the corner: at LEG_DONE they brake for it.
local LEG_DONE_RUN = 2.0
-- Off the cab's ends and sides, and where one stands for a door when the game does not say.
local GAP, OUT, DOOR = 0.8, 0.95, -0.3
-- The walk round ends this far past the door of the seat: LEG_DONE before that they are just short of it, from either
-- end of the cab.
local PAST_DOOR = 0.6
-- Without the model's box: a saloon.
local LENGTH, WIDTH = 2.4, 0.95
local SHIFTED = 0.7
local FARTHER, HANGS, STARTS = 0.3, 1.5, 0.5

M.GETS_IN = 3.5
local TOO_FAST = 0.75
local fast_since: number? = nil
function M.too_fast(v: number): boolean
    if v < M.GETS_IN then
        fast_since = nil
        return false
    end
    fast_since = fast_since or U.clock
    return U.clock - (fast_since :: number) >= TOO_FAST
end

function M.stands(cab: string): boolean
    local ok, yes = call("VEHICLE::IS_VEHICLE_STOPPED", "h->b", cab)
    return ok and yes == true
end

local ROLLS, STANDS = 1.0, 0.3
local rolls = false
function M.stop_line(wanted: boolean, v: number, stands: boolean?)
    if not rolls then
        rolls = v >= ROLLS
    elseif stands ~= nil then
        rolls = not stands
    else
        rolls = v > STANDS
    end
    if wanted and rolls then
        Line.set("stop", Text.marked(Text.STOP_VEHICLE))
    else
        Line.off("stop")
    end
end

-- Held by the cab from the animation onto the seat on, door still open (asked with 1, 0, 1 as the game's scripts
-- do), well before IS_PED_SITTING_IN_VEHICLE.
function M.on_seat(ped: string, cab: string): boolean
    local ok, yes = call("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", ped, cab, true, false, true)
    return ok and yes == true
end

local function size(cab: string): (number, number, number, number)
    local model = U.model_of(cab)
    local box = if model ~= nil then Doors.dimensions(model) else nil
    if type(box) ~= "table" or #box < 6 or box[5] - box[2] < 1 then
        return LENGTH, LENGTH, WIDTH, -0.5
    end
    return box[5], -box[2], (box[4] - box[1]) / 2, box[3]
end

local function seen_from(cab: string, p: Point): Leg?
    local c = position(cab)
    local ok, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", cab)
    if c == nil or not ok or type(fx) ~= "number" or type(fy) ~= "number" then
        return nil
    end
    local dx, dy = p.x - c.x, p.y - c.y
    return { f = dx * fx + dy * fy, r = dx * fy - dy * fx }
end

local function in_world(cab: string, leg: Leg, up: number?): Point?
    return Doors.offset(cab, leg.r, leg.f, up or 0)
end

local BODY = 0.3
function M.side_of(cab: string, fare: string): (string?, boolean, boolean)
    local p = position(fare)
    local at = if p ~= nil then seen_from(cab, p :: Point) else nil
    if at == nil then
        return nil, false, false
    end
    local _, _, half = size(cab)
    return if at.r < 0 then "left" else "right", math.abs(at.r) > half * 0.6, math.abs(at.r) > half + BODY
end

M.seen_from = seen_from

-- A point beside the cab on that side, at the door `door` metres ahead of its middle.
function M.beside(cab: string, side: string, door: number?): Point?
    local _, _, half = size(cab)
    return in_world(cab, { f = door or 0, r = (if side == "right" then 1 else -1) * (half + 0.85) })
end

function M.near(cab: string, fare: string): Point?
    local p = position(fare)
    local at = if p ~= nil then seen_from(cab, p :: Point) else nil
    if at == nil then
        return nil
    end
    local front, back, half = size(cab)
    return in_world(cab, { f = math.clamp(at.f, -back - GAP, front + GAP), r = (if at.r < 0 then -1 else 1) * (half + OUT) })
end

-- The game's line test at knee and chest height; unknown counts as free.
local WHAT = 1 + 2 + 16 -- map, vehicles, objects; no people
local KNEE, CHEST = 0.45, 1.1
local function shut(cab: string, a: Leg, b: Leg, floor: number): boolean
    for _, up in { floor + KNEE, floor + CHEST } do
        local p, q = in_world(cab, a, up), in_world(cab, b, up)
        if p ~= nil and q ~= nil then
            local ok, id = call("SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE", "v3,v3,i32,h,i32->i32", p.x, p.y, p.z,
                q.x, q.y, q.z, WHAT, cab, 4)
            if ok and type(id) == "number" and id ~= 0 then
                local hit = buffer.create(16)
                local okr, state = call("SHAPETEST::GET_SHAPE_TEST_RESULT", "i32,buf,buf,buf,buf,b->i32", id, hit, buffer.create(16),
                    buffer.create(16), buffer.create(16), false)
                if okr and state == 2 and buffer.readi32(hit, 0) ~= 0 then
                    return true
                end
            end
        end
    end
    return false
end

-- The ways from where the fare is to the door on side `to` (1 right, -1 left), `door` metres ahead of the cab's middle, the free ones
-- first, the short one first.
local function ways(cab: string, from: Leg, to: number, door: number, tried: { [string]: boolean }): { Way }
    local front, back, half, floor = size(cab)
    local out = half + OUT
    local list: { Way } = {}
    for _, sign in { 1, -1 } do
        local name = if sign > 0 then "front" else "back"
        if tried[name] then
            continue
        end
        local long = if sign > 0 then front else back
        local f = sign * (long + GAP)
        local legs: { Leg } = {}
        if from.f * sign < long then
            table.insert(legs, { f = f, r = -to * out })
        end
        table.insert(legs, { f = f, r = to * out })
        table.insert(legs, { f = door - sign * PAST_DOOR, r = to * out })
        local w: Way = { name = name, legs = legs, length = 0, shut = false }
        local a = from
        for _, b in legs do
            w.length += math.sqrt((b.f - a.f) ^ 2 + (b.r - a.r) ^ 2)
            w.shut = w.shut or shut(cab, a, b, floor)
            a = b
        end
        local wide = sign * 0.35
        w.shut = w.shut or shut(cab, { f = f + wide, r = -out }, { f = f + wide, r = out }, floor)
        table.insert(list, w)
    end
    table.sort(list, function(a: Way, b: Way): boolean
        if a.shut ~= b.shut then
            return b.shut
        end
        return a.length < b.length
    end)
    return list
end

local function give_leg(fare: string, w: Around): boolean
    local goal = in_world(w.cab, w.legs[w.at])
    local p = position(fare)
    if goal == nil or p == nil then
        return false
    end
    w.goal, w.t, w.limit = goal :: Point, 0, LEG_SECONDS + distance(p :: Point, goal :: Point)
    w.pace = Walk.pace(fare, w.pace)
    return Walk.straight(fare, goal :: Point, math.floor((w.limit + 2) * 1000), w.pace)
end

-- The next way round that is free; false when none is left.
local function set_out(fare: string, cab: string, to: number, door: number, tried: { [string]: boolean }, pace: number?): boolean
    local p = position(fare)
    local from = if p ~= nil then seen_from(cab, p :: Point) else nil
    if from == nil then
        return false
    end
    local list = ways(cab, from :: Leg, to, door, tried)
    local w = list[1]
    local said = {}
    for _, o in list do
        table.insert(said, string.format("%s %.0f m%s", o.name, o.length, if o.shut then " shut" else ""))
    end
    log("round the cab: " .. (if #said > 0 then table.concat(said, ", ") else "no way left"))
    if w == nil or w.shut then
        return false
    end
    tried[w.name] = true
    local a: Around = { cab = cab, to = to, door = door, legs = w.legs, at = 1, t = 0, limit = 0, goal = p :: Point, name = w.name, tried = tried,
        pace = pace, mark = p :: Point, moved_at = U.clock + STARTS }
    walks[fare] = a
    return give_leg(fare, a)
end

function M.no_way_round(fare: string, cab: string, side: string, door: number): boolean
    local p = position(fare)
    local from = if p ~= nil then seen_from(cab, p :: Point) else nil
    local w = if from ~= nil then ways(cab, from :: Leg, if side == "right" then 1 else -1, door, {})[1] else nil
    return w == nil or w.shut
end

-- Starts the walk round the cab to its side `side`, to the door `door` metres ahead of its middle; false when no way round is free.
-- `pace`: 1 a walk (default), 2 a run.
function M.around(fare: string, cab: string, side: string, door: number?, pace: number?): boolean
    walks[fare] = nil
    return set_out(fare, cab, if side == "right" then 1 else -1, door or DOOR, {}, pace)
end

-- The go-straight task outlives a later enter task: cleared before they get in.
local function clear(fare: string)
    call("TASK::CLEAR_PED_TASKS", "h,b->", fare, false)
end

function M.tick(fare: string, dt: number): string
    local w = walks[fare]
    if w == nil then
        return "there"
    end
    w.t += dt
    local p = position(fare)
    local goal = in_world(w.cab, w.legs[w.at])
    if p == nil or goal == nil then
        return "walking"
    end
    if distance(p :: Point, w.mark) > FARTHER then
        w.mark, w.moved_at = p :: Point, U.clock
    end
    if distance(p :: Point, goal :: Point) < (if (w.pace or 1) >= 2 and w.at < #w.legs then LEG_DONE_RUN else LEG_DONE) then
        w.at += 1
        if w.at > #w.legs then
            walks[fare] = nil
            clear(fare)
            return "there"
        end
        give_leg(fare, w)
    elseif not w.hung and U.clock - w.moved_at > HANGS then
        w.hung = true
        log(string.format("stands still on the way round the cab's %s, %.1f m short", w.name, distance(p :: Point, goal :: Point)))
        set_out(fare, w.cab, w.to, w.door, w.tried, w.pace)
    elseif w.t > w.limit then
        log(string.format("caught at the cab's %s, %.1f m short", w.name, distance(p :: Point, goal :: Point)))
        walks[fare] = nil
        if not set_out(fare, w.cab, w.to, w.door, w.tried, w.pace) then
            clear(fare)
            return "stuck"
        end
    elseif distance(w.goal, goal :: Point) > SHIFTED then
        give_leg(fare, w)
    end
    return "walking"
end

function M.hurry(fare: string)
    local w = walks[fare]
    if w ~= nil then
        give_leg(fare, w)
    end
end

function M.forget(fare: string)
    if walks[fare] ~= nil then
        walks[fare] = nil
        clear(fare)
    end
end

return M
