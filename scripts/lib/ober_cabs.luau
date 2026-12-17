--!strict
-- The car the player drives as a cab: which ones Ober refuses, which seats fares can reach.

local M = {}

local function native(name: string, sig: string, ...: any): (boolean, any)
    return pcall(vise.native.call, name, sig, ...)
end

-- A van's cargo bench: no way in on foot, the enter task puts the ped there with the door left open.
local function warp_only(veh: string, seat: number): boolean
    local ok, yes = native("VEHICLE::IS_SEAT_WARP_ONLY", "h,i32->b", veh, seat)
    return ok and yes == true
end

-- Passenger seats (seats 0..n-1), nil when the game does not say. A seat a vehicle lacks reads as free.
function M.seats(veh: string): number?
    local ok, n = native("VEHICLE::GET_VEHICLE_MAX_NUMBER_OF_PASSENGERS", "h->i32", veh)
    return if ok and type(n) == "number" and n >= 0 and n <= 16 then n else nil
end

function M.is_bike(veh: string): boolean
    local okm, model = native("ENTITY::GET_ENTITY_MODEL", "h->u64", veh)
    if not okm then
        return false
    end
    local okb, bike = native("VEHICLE::IS_THIS_MODEL_A_BIKE", "u64->b", model)
    local okq, quad = native("VEHICLE::IS_THIS_MODEL_A_QUADBIKE", "u64->b", model)
    return (okb and bike == true) or (okq and quad == true)
end

-- Classes Ober refuses, as GET_VEHICLE_CLASS gives them: 18 emergency (police, FBI, ambulance, fire), 19 military.
M.BLOCKED_CLASSES = { [18] = "emergency", [19] = "military" } :: { [number]: string }
local NOT_ROAD = { "VEHICLE::IS_THIS_MODEL_A_BOAT", "VEHICLE::_IS_THIS_MODEL_A_JETSKI", "VEHICLE::IS_THIS_MODEL_A_HELI",
    "VEHICLE::IS_THIS_MODEL_A_PLANE", "VEHICLE::IS_THIS_MODEL_A_TRAIN" }

-- Why `veh` cannot carry a fare ("vehicle" or "seat"), or nil; and a line for the log.
function M.refused(veh: string): (string?, string)
    local okm, model = native("ENTITY::GET_ENTITY_MODEL", "h->u64", veh)
    local okc, class = native("VEHICLE::GET_VEHICLE_CLASS", "h->i32", veh)
    local seats = M.seats(veh)
    local okd, doors = native("VEHICLE::GET_NUMBER_OF_VEHICLE_DOORS", "h->i32", veh)
    local okl, law = native("VEHICLE::_IS_LAW_ENFORCEMENT_VEHICLE", "h->b", veh)
    local oki, item = native("VEHICLE::_GET_CURRENT_VEHICLE_ITEM", "h->u32", veh)
    local warps = {}
    for s = 0, (seats or 3) - 1 do
        if warp_only(veh, s) then
            table.insert(warps, tostring(s))
        end
    end
    local info = string.format("model %s item %s class %s, law %s, %s passenger seats (warp only: %s), %s doors, "
        .. "bike %s", tostring(model), if oki then string.format("%08X", item :: number) else "?",
        tostring(if okc then class else "?"), tostring(if okl then law else "?"), tostring(seats),
        if #warps > 0 then table.concat(warps, ",") else "none", tostring(if okd then doors else "?"),
        tostring(M.is_bike(veh)))
    -- A police car is an ordinary model in a police variant (a police Lowline read class 1, a sedan).
    if okl and law == true then
        return "vehicle", info
    end
    if okc and type(class) == "number" and M.BLOCKED_CLASSES[class] ~= nil then
        return "vehicle", info
    end
    if okm then
        for _, name in NOT_ROAD do
            local ok, yes = native(name, "u64->b", model)
            if ok and yes == true then
                return "vehicle", info
            end
        end
    end
    for s = 0, (seats or 3) - 1 do
        local okf, free = native("VEHICLE::IS_VEHICLE_SEAT_FREE", "h,i32->b", veh, s)
        if okf and free then
            return nil, info
        end
    end
    return "seat", info
end

-- Seats fares could not reach, per model, kept across game starts: a coupe's rear seats read as there and
-- free (its passenger count read 5), yet nobody gets to them. A seat counts after two misses and is forgiven
-- when a fare sits in it.
local MISSES_KEY = "ober_seat_misses"
local misses: { [string]: { [string]: number } } = {}
do
    local ok, saved = pcall(vise.storage.get, MISSES_KEY)
    if ok and type(saved) == "table" then
        misses = saved :: any
    end
end
local entering: { [string]: number } = {}

local function model_key(veh: string): string?
    local ok, model = native("ENTITY::GET_ENTITY_MODEL", "h->u64", veh)
    return if ok then tostring(model) else nil
end

local function unreachable(model: string?, seat: number): boolean
    local m = if model ~= nil then misses[model] else nil
    return m ~= nil and (m[tostring(seat)] or 0) >= 2
end

-- The free seats a fare can try, in `order` (their side's rear seat first, the front seat last). Seats past the
-- passenger count and seats fares never reach in this model are left out (all of them if nothing else is left).
-- Doors count bonnet and boot (a coupe reads 4): with 4 or fewer the rear is reached only through the front door,
-- so the front seat comes first. Vans with CARGO_SEATS or fewer too: their rear seats sit in the load space, often
-- without a door on the fare's side; with more it is a people carrier (a van taxi), whose fares sit in the rear.
local CLASS_VAN, CARGO_SEATS = 12, 3
local function two_door(veh: string): boolean
    local okd, doors = native("VEHICLE::GET_NUMBER_OF_VEHICLE_DOORS", "h->i32", veh)
    return okd and type(doors) == "number" and doors <= 4
end

-- The side of the cab a fare gets in on for a seat: 0 front right, 1 rear left, 2 rear right; a two-door has only the
-- front right door for them.
function M.side_of_seat(veh: string, seat: number): string?
    if seat < 0 or seat > 2 then
        return nil
    end
    return if seat == 1 and not two_door(veh) then "left" else "right"
end

function M.free_seats(veh: string, order: { number }): { number }
    local seats = M.seats(veh)
    local model = model_key(veh)
    local okc, class = native("VEHICLE::GET_VEHICLE_CLASS", "h->i32", veh)
    local cargo = okc and class == CLASS_VAN and (seats or 0) <= CARGO_SEATS
    if (two_door(veh) or cargo) and order[#order] == 0 then
        order = { 0, order[1], order[2] }
    end
    local out, skipped = {}, {}
    for _, s in order do
        if seats == nil or s < seats then
            local ok, free = native("VEHICLE::IS_VEHICLE_SEAT_FREE", "h,i32->b", veh, s)
            if ok and free then
                table.insert(if unreachable(model, s) or warp_only(veh, s) then skipped else out, s)
            end
        end
    end
    return if #out > 0 then out else skipped
end

-- The seat a fare was sent to; then whether they got stuck or sat down.
function M.entering(veh: string, seat: number)
    entering[veh] = seat
end

-- `count` 2: the fare stood at the car and could not get in, which rules the seat out at once.
function M.stuck(veh: string, count: number?)
    local model, seat = model_key(veh), entering[veh]
    if model == nil or seat == nil then
        return
    end
    local m = misses[model] or {}
    m[tostring(seat)] = (m[tostring(seat)] or 0) + (count or 1)
    misses[model] = m
    pcall(vise.storage.set, MISSES_KEY, misses)
end

function M.seated(veh: string)
    local model, seat = model_key(veh), entering[veh]
    local m = if model ~= nil then misses[model] else nil
    if m ~= nil and seat ~= nil and m[tostring(seat)] ~= nil then
        m[tostring(seat)] = nil
        pcall(vise.storage.set, MISSES_KEY, misses)
    end
end

return M
