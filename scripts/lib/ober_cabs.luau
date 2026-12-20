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

-- A seat the vehicle lacks reads as free.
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

-- GET_VEHICLE_CLASS 18 emergency, 19 military.
M.BLOCKED_CLASSES = { [18] = "emergency", [19] = "military" } :: { [number]: string }
local NOT_ROAD = { "VEHICLE::IS_THIS_MODEL_A_BOAT", "VEHICLE::_IS_THIS_MODEL_A_JETSKI", "VEHICLE::IS_THIS_MODEL_A_HELI",
    "VEHICLE::IS_THIS_MODEL_A_PLANE", "VEHICLE::IS_THIS_MODEL_A_TRAIN" }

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
    -- A police car is an ordinary model in a police variant: its class is the base model's.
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

-- A coupe's rear seats read as there and free, yet nobody reaches them: a seat counts as out after two misses.
local misses: { [string]: { [string]: number } } = {}
pcall(vise.storage.remove, "ober_seat_misses")
local entering: { [string]: number } = {}

local function model_key(veh: string): string?
    local ok, model = native("ENTITY::GET_ENTITY_MODEL", "h->u64", veh)
    return if ok then tostring(model) else nil
end

local function unreachable(model: string?, seat: number): boolean
    local m = if model ~= nil then misses[model] else nil
    return m ~= nil and (m[tostring(seat)] or 0) >= 2
end

-- Doors count bonnet and boot: with 4 or fewer the rear is reached through the front door.
-- Vans up to CARGO_SEATS have their rear seats in the load space.
local CLASS_VAN, CARGO_SEATS = 12, 3
local function two_door(veh: string): boolean
    local okd, doors = native("VEHICLE::GET_NUMBER_OF_VEHICLE_DOORS", "h->i32", veh)
    return okd and type(doors) == "number" and doors <= 4
end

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

function M.entering(veh: string, seat: number)
    entering[veh] = seat
end

function M.stuck(veh: string, count: number?)
    local model, seat = model_key(veh), entering[veh]
    if model == nil or seat == nil then
        return
    end
    local m = misses[model] or {}
    m[tostring(seat)] = (m[tostring(seat)] or 0) + (count or 1)
    misses[model] = m
end

function M.seated(veh: string)
    local model, seat = model_key(veh), entering[veh]
    local m = if model ~= nil then misses[model] else nil
    if m ~= nil and seat ~= nil then
        m[tostring(seat)] = nil
    end
end

return M
