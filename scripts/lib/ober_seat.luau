--!strict
-- The driver and the cab. VISE's current_vehicle names the car from the first step towards it, so sitting is read here.

local H = require("vise_helpers")
local U = require("ober_util")
local call = U.call

local M = {}

M.sits = false
M.inside = false
M.out = 0

-- The seat reads empty for single frames (a bump); a short sit between two climbs is none.
local LOST, SETTLED = 0.15, 0.3
-- On some bikes nobody is ever reported sitting.
local NEVER_SITS = 3

local steady, silent = 0, 0

function M.tick(cab: string?, dt: number)
    local ped = H.player_ped()
    local veh = if ped ~= nil then H.current_vehicle(ped) else nil
    if veh ~= nil and cab ~= nil and veh ~= cab then
        veh = nil
    end
    local inside, seated = false, false
    if ped ~= nil and veh ~= nil then
        local oki, i = call("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", ped, veh, false, false, false)
        local oks, s = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", ped, veh)
        inside, seated = oki and i == true, oks and s == true
        if cab == nil and inside then
            local okd, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", veh, -1)
            inside = okd and driver == ped
        end
    end
    if not inside or seated then
        silent = 0
    else
        silent += dt
        if silent > NEVER_SITS then
            seated = true
            if silent - dt <= NEVER_SITS then
                U.log(string.format("in the cab for %d s, never reported sitting: counts as sitting", NEVER_SITS))
            end
        end
    end
    M.inside = inside
    M.out = if inside then 0 elseif veh ~= nil then M.out else M.out + dt
    steady = if seated == M.sits then 0 else steady + dt
    if not inside then
        M.sits = false
    elseif steady >= (if M.sits then LOST else SETTLED) then
        M.sits = seated
        steady = 0
    end
end

return M
