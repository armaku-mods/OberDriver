--!strict
-- The driver and the cab. VISE's current_vehicle names the car from the first step towards it, so sitting is read here.

local H = require("vise_helpers")
local Cabs = require("ober_cabs")
local U = require("ober_util")
local call = U.call

local M = {}

M.sits = false
M.inside = false
M.out = 0
M.car = nil :: string?
M.why = "foot" :: string?

-- The seat reads empty for single frames (a bump); a short sit between two climbs is none.
local LOST, SETTLED = 0.15, 0.3
-- On some bikes nobody is ever reported sitting.
local NEVER_SITS = 3

local steady, silent = 0, 0

function M.fallen(): string?
    local ped = H.player_ped()
    if ped == nil or not U.exists(ped) then
        return nil
    end
    return if U.yes("PED::IS_PED_DEAD_OR_DYING", "h,b->b", ped, true) then "dead"
        elseif U.yes("PLAYER::IS_PLAYER_BEING_ARRESTED", "h,b->b", ped, true) then "arrested" else nil
end

function M.tick(cab: string?, dt: number, team: boolean?)
    local ped = H.player_ped()
    local veh = if ped ~= nil then H.current_vehicle(ped) else nil
    if veh ~= nil and cab ~= nil and veh ~= cab then
        veh = nil
    end
    local inside, seated, why = false, false, "foot"
    if ped ~= nil and veh ~= nil then
        local oki, i = call("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", ped, veh, false, false, false)
        local oks, s = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", ped, veh)
        inside, seated = oki and i == true, oks and s == true
        if cab == nil and inside then
            local okd, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", veh, -1)
            if not okd or driver ~= ped then
                inside, why = false, if seated then "passenger" else why
            elseif not Cabs.takes(veh, team) then
                inside, why = false, "vehicle"
            end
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
    M.car, M.why = if inside then veh else nil, if inside then nil else why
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
