--!strict
-- Getting out on the goal's side: a fare in the back slides over the bench first.

local U = require("ober_util")
local Board = require("ober_board")
local Cabs = require("ober_cabs")
local Doors = require("ober_doors")
local Walk = require("ober_walk")
local call, log, exists, position = U.call, U.log, U.exists, U.position

local M = {}

type Point = { x: number, y: number, z: number }
type Out = { cab: string, from: number?, over: number?, side: string?, step: string, t: number, at: number, told: number?, up: number?,
    slid: number?, doors: { [number]: number } }

M.SHARE = { [0] = 0.3, [1] = 0.7, [2] = 0.95 } :: { [number]: number }
local MAIN_ROAD = 2
local SECONDS, PATIENCE = 5, 2.5
local ASIDE, ALONG = 1.5, 0.4
local ROOM = 1.5
local WATCHED = 12
M.GAP = 0.45
local PCF_DONT_CLOSE_VEHICLE_DOOR = 546

local outs: { [string]: Out } = {}
local after: { [string]: boolean }, first: { [string]: boolean } = {}, {}

local yes = U.yes

local function seat_of(fare: string): number?
    local ok, s = call("PED::GET_SEAT_PED_IS_USING", "h->i32", fare)
    return if ok and type(s) == "number" then s else nil
end

local function in_seat(cab: string, seat: number?): string?
    if seat == nil then
        return nil
    end
    local ok, who = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", cab, seat)
    return if ok and exists(who) then who else nil
end

local function goal_side(cab: string, goal: Point?): string?
    local at = if goal ~= nil then Board.seen_from(cab, goal :: Point) else nil
    if at == nil or math.abs(at.r) < math.max(ASIDE, ALONG * math.abs(at.f)) then
        return nil
    end
    return if at.r < 0 then "left" else "right"
end

local function leave(fare: string, o: Out, side: string?)
    o.told = U.clock
    call("TASK::TASK_LEAVE_VEHICLE", "h,h,i32,u64,u64,u64,i32->", fare, o.cab, if side ~= nil then Cabs.BY_SIDE[side] else 0, 0, 0, 0, 0)
end

function M.pair(cab: string, people: { string }, goal: Point?, traffic: number?): string?
    local side = if traffic == MAIN_ROAD then goal_side(cab, goal) else nil
    if side == nil then
        return nil
    end
    local near = in_seat(cab, Cabs.rear_seat(cab, side))
    local far = in_seat(cab, Cabs.rear_seat(cab, if side == "left" then "right" else "left"))
    if near == nil or far == nil or not table.find(people, near) or not table.find(people, far) then
        return nil
    end
    local does = math.random() < M.SHARE[MAIN_ROAD]
    log(string.format("two in the back on a main road, the goal on the %s: %s", side, if does then "both out there, one after the other"
        else "each by their own door"))
    if not does then
        return nil
    end
    after[far], first[near] = true, true
    call("PED::SET_PED_CONFIG_FLAG", "h,i32,b->", near, PCF_DONT_CLOSE_VEHICLE_DOOR, true)
    return near
end

function M.behind_front(cab: string, people: { string }, goal: Point?): string?
    local front, side = in_seat(cab, 0), Cabs.side_of_seat(cab, 0)
    if front == nil or side == nil or not table.find(people, front) then
        return nil
    end
    local who = in_seat(cab, Cabs.rear_seat(cab, side))
    if who == nil and goal_side(cab, goal) == side then
        who = in_seat(cab, Cabs.rear_seat(cab, if side == "left" then "right" else "left"))
    end
    return if who ~= nil and table.find(people, who) then who else nil
end

local OPENS = 1.0
function M.waits_for_door(fare: string, cab: string): boolean
    if seat_of(fare) ~= 0 then
        return false
    end
    local side = Cabs.side_of_seat(cab, 0)
    for who, o in outs do
        if o.cab == cab and o.over ~= nil and o.side == side and not after[who] and (o.slid == nil or U.clock - o.at - o.slid < OPENS) then
            return true
        end
    end
    return false
end

function M.start(fare: string, cab: string, goal: Point?, traffic: number?)
    local seat, side = seat_of(fare), goal_side(cab, goal)
    local over = if side ~= nil and seat ~= nil and seat ~= 0 then Cabs.rear_seat(cab, side) else nil
    local o: Out = { cab = cab, from = seat, step = "leaves", t = 0, at = U.clock, doors = {} }
    outs[fare] = o
    if over ~= nil and over ~= seat and Cabs.side_of_seat(cab, seat :: number) ~= nil then
        local free, follows = Cabs.is_free(cab, over), after[fare] == true
        if free or follows then
            local does = follows or math.random() < (M.SHARE[traffic or 1] or M.SHARE[1])
            log(string.format("the goal is on the cab's %s, the fare sits on the other side: %s (traffic %d)", side :: string,
                if not does then "gets out there" elseif free then "slides over" else "slides over once the seat is free", traffic or 1))
            if does then
                o.over, o.side = over, side
                o.step = if free then "told" else "waits"
                if free then
                    leave(fare, o, side)
                end
                return
            end
        end
    end
    leave(fare, o, nil)
end

function M.sliding(fare: string, dt: number, stands: boolean): boolean
    local o = outs[fare]
    if o == nil or o.over == nil then
        return false
    end
    o.t = if stands then o.t + dt else 0
    local seat, sits = seat_of(fare), yes("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", fare, o.cab)
    if o.step == "waits" then
        local free = Cabs.is_free(o.cab, o.over :: number)
        if stands and free then
            log(string.format("seat %d is free after %.1f s: slides over", o.over :: number, U.clock - o.at))
            o.step, o.t = "told", 0
            leave(fare, o, o.side)
        elseif o.t > PATIENCE then
            log(string.format("seat %d is not free after %.1f s: out by their own door", o.over :: number, o.t))
            o.step, o.over = "leaves", nil
            leave(fare, o, nil)
            return false
        end
        return true
    end
    if o.step == "told" and seat == o.from then
        if sits and o.t > PATIENCE then
            log(string.format("still in seat %s %.1f s after the order to get out over there: an order for the slide alone", tostring(seat), o.t))
            o.step, o.t = "slides", 0
            call("TASK::TASK_SHUFFLE_TO_NEXT_VEHICLE_SEAT", "h,h,i32->", fare, o.cab, o.over)
        end
        return sits or o.t < SECONDS
    end
    if o.step == "slides" then
        local there = seat == o.over and sits
        if (not there and o.t < SECONDS) or not stands then
            return true
        end
        log(string.format("slid over from seat %s to %d: %s after %.1f s (in seat %s)", tostring(o.from), o.over :: number,
            if there then "yes" else "no", o.t, tostring(seat)))
        o.step, o.over = "leaves", nil
        leave(fare, o, nil)
        return false
    end
    if not yes("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", fare, o.cab, false, false, false) then
        o.over = nil
        return false
    end
    if o.step == "told" then
        o.step, o.t = "over there", 0
    end
    if sits and o.t > PATIENCE then
        log(string.format("over in seat %s, still there after %.1f s: told to get out again", tostring(seat), o.t))
        o.step, o.over = "leaves", nil
        leave(fare, o, nil)
        return false
    end
    return o.t < SECONDS
end

function M.forget(fare: string)
    after[fare] = nil
    local o = outs[fare]
    if o == nil and first[fare] ~= nil then
        call("PED::SET_PED_CONFIG_FLAG", "h,i32,b->", fare, PCF_DONT_CLOSE_VEHICLE_DOOR, false)
        first[fare] = nil
    elseif first[fare] then
        first[fare] = false
    end
    if o ~= nil then
        o.step, o.over = "leaves", nil
    end
end

local function make_room(fare: string, cab: string)
    local p = position(fare)
    local at = if p ~= nil then Board.seen_from(cab, p :: Point) else nil
    local to = if at ~= nil then Doors.offset(cab, at.r + (if at.r < 0 then -ROOM else ROOM), at.f, 0) else nil
    if p ~= nil and to ~= nil then
        Walk.straight(fare, { x = to.x, y = to.y, z = p.z }, 3000)
    end
end

function M.tick()
    for fare, o in outs do
        local since = U.clock - o.at
        if not exists(fare) or since > WATCHED or since < 0 then
            if exists(fare) and since > WATCHED then
                log(string.format("not out of the cab %.0f s after the word", since))
                call("PED::SET_PED_CONFIG_FLAG", "h,i32,b->", fare, PCF_DONT_CLOSE_VEHICLE_DOOR, false)
            end
            outs[fare], first[fare], after[fare] = nil, nil, nil
            continue
        end
        for d = 1, 3 do
            if o.doors[d] == nil then
                local ok, ratio = call("VEHICLE::GET_VEHICLE_DOOR_ANGLE_RATIO", "h,i32->f32", o.cab, d)
                o.doors[d] = if ok and type(ratio) == "number" and ratio > 0.05 then since else nil
            end
        end
        local seat = seat_of(fare)
        if o.up == nil and o.told ~= nil and not yes("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", fare, o.cab) then
            o.up = since
        end
        if o.slid == nil and seat ~= nil and seat >= 0 and seat ~= o.from then
            o.slid = since
        end
        if yes("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", fare, o.cab, false, false, false) then
            continue
        end
        local open = {}
        for d = 1, 3 do
            if o.doors[d] ~= nil then
                table.insert(open, string.format("%d after %.1f", d, o.doors[d]))
            end
        end
        log(string.format("out of seat %s on the %s %.1f s after the word (order after %.1f, up after %.1f%s; doors open: %s)", tostring(o.from),
            tostring((Board.side_of(o.cab, fare))), since, (o.told or U.clock) - o.at, o.up or since,
            if o.slid ~= nil then string.format(", over there after %.1f", o.slid) else "", if #open > 0 then table.concat(open, ", ") else "none"))
        if first[fare] ~= nil then
            call("PED::SET_PED_CONFIG_FLAG", "h,i32,b->", fare, PCF_DONT_CLOSE_VEHICLE_DOOR, false)
        end
        if first[fare] then
            make_room(fare, o.cab)
        end
        outs[fare], first[fare], after[fare] = nil, nil, nil
    end
end

return M
