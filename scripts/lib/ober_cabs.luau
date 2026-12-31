--!strict
-- The car the player drives as a cab: which ones Ober refuses, which seats fares can reach.

local H = require("vise_helpers")
local U = require("ober_util")
local Doors = require("ober_doors")
local call, position = U.call, U.position

local M = {}

-- A seat a fare walks into, and the side of the cab its door is on (nil on a bike: mounted from either side).
export type FareSeat = { seat: number, side: string?, ahead: number? }

function M.is_bike(veh: string): boolean
    local okm, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", veh)
    if not okm then
        return false
    end
    local okb, bike = call("VEHICLE::IS_THIS_MODEL_A_BIKE", "u64->b", model)
    local okq, quad = call("VEHICLE::IS_THIS_MODEL_A_QUADBIKE", "u64->b", model)
    return (okb and bike == true) or (okq and quad == true)
end

-- The game numbers a car's real seats and its places on boot, bonnet and sides in one row, and a car can have seats
-- switched off with their bones still there. So nothing is counted or looked up here: the game is asked at the car.
local SEAT_FRONT, DOOR_FRONT = 0xA5E7C55C, 0x98303B0F
local SEAT_REAR_L, SEAT_REAR_R = 0x0DB45630, 0x8C981385
local DOOR_REAR = { left = 0xE179BCEE, right = 0x41628D75 } :: { [string]: number }
-- The rear seats are 1 (the left bone) and 2 but in the one seat layout that lists the places on the body before them.
local REAR_SEATS = { [0xA3F915B9] = { 6, 5 } } :: { [number]: { number } }
-- A way in this far off the cab's middle line is at a side door; one past an end of the cab is at a door there.
local AT_SIDE, PAST_END = 0.5, 0.2
M.LAST_SEAT = 6
M.BY_SIDE = { left = 512, right = 1024 } :: { [string]: number }

local function has_bone(veh: string, tag: number): boolean
    local ok, i = call("ENTITY::GET_ENTITY_BONE_INDEX_BY_NAME", "h,u32->i32", veh, tag)
    return ok and type(i) == "number" and i >= 0 and i < 65536
end

local function usable(veh: string, free: boolean?): number?
    local ok, n = call("VEHICLE::_GET_NUM_AVAILABLE_VEHICLE_SEATS", "h,b->i32", veh, not free)
    return if ok and type(n) == "number" and n >= 0 and n <= 16 then n else nil
end

local function way_in(veh: string, seat: number): (string?, number?, number?)
    local ped, at = H.player_ped(), position(veh)
    local okf, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", veh)
    if ped == nil or at == nil or not okf or type(fx) ~= "number" or type(fy) ~= "number" then
        return nil, nil, nil
    end
    local ok, x, y, z = call("VEHICLE::_GET_ENTRY_POINT_POSITION", "h,h,i32->v3", ped, veh, seat)
    if not ok or type(x) ~= "number" or type(y) ~= "number" or (x == 0 and y == 0 and (z == nil or z == 0)) then
        return nil, nil, nil
    end
    local dx, dy = x - at.x, y - at.y
    local ahead, right = dx * fx + dy * fy, dx * fy - dy * fx
    local model = U.model_of(veh)
    local box = if model ~= nil then Doors.dimensions(model) else nil
    local beside = type(box) ~= "table" or #box < 6 or (ahead > box[2] - PAST_END and ahead < box[5] + PAST_END)
    local side = if not beside or math.abs(right) < AT_SIDE then nil elseif right > 0 then "right" else "left"
    return side, ahead, right
end

type Read = { at: number, seats: { FareSeat }, words: string }
local read: { [string]: Read } = {}
-- What a car's seats are is kept this long; who sits in them is asked every time.
local KEPT = 1

local function told(side: string?, ahead: number?, right: number?): string
    if ahead == nil or right == nil then
        return "no way in"
    end
    return string.format("way in %.2f ahead %.2f right%s", ahead, right, if side == nil then " (not at a side)" else "")
end

local function look(veh: string): Read
    local seats: { FareSeat } = {}
    local n = usable(veh)
    local words = string.format("the game counts %s usable (%s free)", tostring(n), tostring(usable(veh, true)))
    if n == nil or n < 2 then
        return { at = U.clock, seats = seats, words = words }
    end
    if M.is_bike(veh) then
        table.insert(seats, { seat = 0, side = nil })
        return { at = U.clock, seats = seats, words = words .. "; a bike: seat 0" }
    end
    local seat_f, door_f = has_bone(veh, SEAT_FRONT), has_bone(veh, DOOR_FRONT)
    local side, ahead, right = way_in(veh, 0)
    if seat_f and door_f and side ~= nil then
        table.insert(seats, { seat = 0, side = side, ahead = ahead })
    end
    words ..= string.format("; front: seat bone %s, door bone %s, %s", tostring(seat_f), tostring(door_f), told(side, ahead, right))
    local okl, layout = call("VEHICLE::GET_VEHICLE_LAYOUT_HASH", "h->u32", veh)
    local rear = REAR_SEATS[if okl and type(layout) == "number" then bit32.band(layout, 0xFFFFFFFF) else 0] or { 1, 2 }
    for i, tag in { SEAT_REAR_L, SEAT_REAR_R } do
        local bone = has_bone(veh, tag)
        if n < 4 or not bone then
            words ..= string.format("; seat %d: %s", rear[i], if bone then "not counted as usable" else "no seat bone")
        else
            local at, a, r = way_in(veh, rear[i])
            local door = at ~= nil and has_bone(veh, DOOR_REAR[at :: string])
            if door then
                table.insert(seats, { seat = rear[i], side = at, ahead = a })
            end
            words ..= string.format("; seat %d: %s%s", rear[i], told(at, a, r), if at ~= nil and not door then ", no door bone there" else "")
        end
    end
    return { at = U.clock, seats = seats, words = words }
end

local function known(veh: string): Read
    local r = read[veh]
    if r == nil or U.clock - r.at > KEPT or U.clock < r.at then
        r = look(veh)
        table.clear(read)
        read[veh] = r
    end
    return r
end

function M.fare_seats(veh: string): { FareSeat }
    return known(veh).seats
end

function M.side_of_seat(veh: string, seat: number): string?
    for _, s in known(veh).seats do
        if s.seat == seat then
            return s.side
        end
    end
    return nil
end

-- Where one stands to get into that seat, metres ahead of the cab's middle; nil as above.
function M.door_of_seat(veh: string, seat: number): number?
    for _, s in known(veh).seats do
        if s.seat == seat then
            return s.ahead
        end
    end
    return nil
end

-- A rear seat of a fare's on that side of the cab.
function M.rear_seat(veh: string, side: string): number?
    for _, s in known(veh).seats do
        if s.seat ~= 0 and s.side == side then
            return s.seat
        end
    end
    return nil
end

function M.is_free(veh: string, seat: number): boolean
    local ok, free = call("VEHICLE::IS_VEHICLE_SEAT_FREE", "h,i32->b", veh, seat)
    return ok and free == true
end

-- The front seat last: getting in on the far side, a fare climbs across and leaves that door open.
function M.free_seats(veh: string, side: string?): { number }
    local near, far, front = {}, {}, {}
    for _, s in known(veh).seats do
        if M.is_free(veh, s.seat) then
            table.insert(if s.seat == 0 then front elseif s.side == side then near else far, s.seat)
        end
    end
    table.move(far, 1, #far, #near + 1, near)
    table.move(front, 1, #front, #near + 1, near)
    return near
end

-- The game's refuelling locks the cab: an enter task given meanwhile does nothing and is gone.
local LOCKED = 2
function M.lock(veh: string): number?
    local ok, state = call("VEHICLE::GET_VEHICLE_DOOR_LOCK_STATUS", "h->i32", veh)
    return if ok and type(state) == "number" then state else nil
end

function M.locked(veh: string): boolean
    return M.lock(veh) == LOCKED
end

local ROOM, LEFT = buffer.create(16), buffer.create(16)
function M.dry(veh: string): boolean
    buffer.writef32(ROOM, 0, 0)
    call("VEHICLE::_GET_VEHICLE_PETROL_CAPACITY_AND_LEVEL", "h,buf,buf->", veh, ROOM, LEFT)
    return buffer.readf32(ROOM, 0) > 0 and buffer.readf32(LEFT, 0) <= 0
end

-- GET_VEHICLE_CLASS 18 emergency, 19 military.
M.BLOCKED_CLASSES = { [18] = "emergency", [19] = "military" } :: { [number]: string }
local NOT_ROAD = { "VEHICLE::IS_THIS_MODEL_A_BOAT", "VEHICLE::_IS_THIS_MODEL_A_JETSKI", "VEHICLE::IS_THIS_MODEL_A_HELI",
    "VEHICLE::IS_THIS_MODEL_A_PLANE", "VEHICLE::IS_THIS_MODEL_A_TRAIN" }

function M.describe(veh: string): (string, string)
    local okm, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", veh)
    local okc, class = call("VEHICLE::GET_VEHICLE_CLASS", "h->i32", veh)
    local oks, all = call("VEHICLE::GET_VEHICLE_MAX_NUMBER_OF_PASSENGERS", "h->i32", veh)
    local okd, doors = call("VEHICLE::GET_NUMBER_OF_VEHICLE_DOORS", "h->i32", veh)
    local okl, law = call("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", veh)
    local oki, item = call("VEHICLE::_GET_CURRENT_VEHICLE_ITEM", "h->u32", veh)
    local okh, layout = call("VEHICLE::GET_VEHICLE_LAYOUT_HASH", "h->u32", veh)
    local list, warps = {}, {}
    for _, s in known(veh).seats do
        table.insert(list, string.format("%d %s", s.seat, s.side or "either side"))
    end
    -- "warp only" is true for every seat of a car without a closed roof
    for s = 0, (if oks and type(all) == "number" then math.min(all, 16) else 0) - 1 do
        local okw, warp = call("VEHICLE::IS_SEAT_WARP_ONLY", "h,i32->b", veh, s)
        if okw and warp == true then
            table.insert(warps, tostring(s))
        end
    end
    return string.format("model %s item %s class %s, law %s, %s passenger seats (warp only: %s), %s doors, bike %s, seat layout %s",
        tostring(if okm then model else "?"), if oki and type(item) == "number" then string.format("%08X", item) else "?",
        tostring(if okc then class else "?"), tostring(if okl then law else "?"), tostring(if oks then all else nil),
        if #warps > 0 then table.concat(warps, ",") else "none", tostring(if okd then doors else "?"), tostring(M.is_bike(veh)),
        if okh and type(layout) == "number" then string.format("%08X", bit32.band(layout, 0xFFFFFFFF)) else "?"),
        string.format("%s; a fare's seats: %s", known(veh).words, if #list > 0 then table.concat(list, ", ") else "none")
end

local function road(veh: string): boolean
    local okm, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", veh)
    local okc, class = call("VEHICLE::GET_VEHICLE_CLASS", "h->i32", veh)
    if okc and type(class) == "number" and M.BLOCKED_CLASSES[class] ~= nil then
        return false
    end
    if okm then
        for _, name in NOT_ROAD do
            local ok, yes = call(name, "u64->b", model)
            if ok and yes == true then
                return false
            end
        end
    end
    return true
end

local asked: string?, serves, police = nil, false, false
function M.takes(veh: string, team: boolean?): boolean
    if veh ~= asked then
        asked, serves, police = veh, road(veh), U.yes("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", veh)
    end
    return serves and (team == true or not police) and not U.yes("ENTITY::IS_ENTITY_DEAD", "h->b", veh)
end

-- Versions up to 0.4.1 kept seats a fare had not got into in the storage.
pcall(vise.storage.remove, "ober_seat_misses")

return M
