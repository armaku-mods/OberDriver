--!strict
-- The driver's own ped group: who is in it goes along with the driver on foot and into the next car.

local U = require("ober_util")
local call, yes = U.call, U.yes

local M = {}

local NOBODY = string.rep("\0", 16)
M.RANGE = 150

local made_group: string? = nil

function M.group(player: string?): string?
    if player == nil then
        return nil
    end
    local ok, own = call("PED::GET_PED_GROUP_INDEX", "h->h", player)
    return if ok and type(own) == "string" and own ~= NOBODY and yes("PED::DOES_GROUP_EXIST", "h->b", own) then own else nil
end

function M.make(player: string): string?
    local ok, made = call("PED::CREATE_GROUP", "i32->h", 2)
    if ok and type(made) == "string" and made ~= NOBODY then
        call("PED::SET_PED_AS_GROUP_LEADER", "h,h,b->", player, made, true)
        made_group = made
        U.log("the driver had no group: one is made")
        return made
    end
    return nil
end

function M.give_back()
    if made_group ~= nil and yes("PED::DOES_GROUP_EXIST", "h->b", made_group) then
        call("PED::REMOVE_GROUP", "h->", made_group)
    end
    made_group = nil
end

function M.add(ped: string, own: string)
    call("PED::SET_GROUP_SEPARATION_RANGE", "h,f32->", own, M.RANGE)
    call("PED::SET_PED_AS_GROUP_MEMBER", "h,h->", ped, own)
end

function M.remove(ped: string)
    if U.exists(ped) then
        call("PED::REMOVE_PED_FROM_GROUP", "h->", ped)
    end
end

function M.has(ped: string, own: string?): boolean
    local ok, his = call("PED::GET_PED_GROUP_INDEX", "h->h", ped)
    return own ~= nil and ok and his == own
end

return M
