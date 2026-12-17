--!strict
-- The cab at a petrol pump: the game's own "refuel" takes the button an offer is accepted with, the offer kept only
-- Decline and accepted itself (12-16, 4 m from the pump). No native tells of it, so the pump itself is looked for.

local U = require("ober_util")
local Doors = require("ober_doors")
local call, position, distance = U.call, U.position, U.distance

local M = {}

-- prop_am_gaspump_*, the models the game's scripts give their action (by name hash).
local MODELS = {
    ["6A61E4423A0A6A79"] = true, ["71B4F0705E39AEE7"] = true, ["9BE05F1D13C82519"] = true,
    ["AE20043B2591D6B2"] = true, ["8333F4B84AE5634E"] = true, ["F2556000A1AAB612"] = true,
    ["21CBA98B08AC645F"] = true, ["C3A5C99056006201"] = true, ["7B264D1A2B57EC04"] = true,
} :: { [string]: boolean }
local NEAR = 6
-- A cab rolling past is not filled up.
local STANDS = 1.5
local LOOK_EVERY = 0.5

local looked_at, at_pump = -math.huge, false

local function pump_near(cab: string): boolean
    local at = position(cab)
    if at == nil then
        return false
    end
    for _, ent in Doors.objects(at, NEAR + 1) do
        local ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", ent)
        if ok and MODELS[string.upper(string.sub(tostring(model), 3))] then
            local p = position(ent)
            if p ~= nil and distance(p, at) <= NEAR then
                return true
            end
        end
    end
    return false
end

function M.at(cab: string): boolean
    if U.speed(cab) > STANDS then
        at_pump = false
        return false
    end
    if U.clock - looked_at >= LOOK_EVERY then
        looked_at = U.clock
        at_pump = pump_near(cab)
    end
    return at_pump
end

return M
