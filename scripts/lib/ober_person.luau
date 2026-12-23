--!strict
-- Making someone for a ride: the clothes, and all that makes them ours and calm.

local H = require("vise_helpers")
local Peds = require("ober_peds")
local Mind = require("ober_mind")
local U = require("ober_util")
local call, log, exists, model_of = U.call, U.log, U.exists, U.model_of

local M = {}

type Point = { x: number, y: number, z: number }

local LOOKALIKES = 150
-- SET_PED_CONFIG_FLAG ids (ePedScriptConfigFlags of 1.0.2.1, names from the game's own hash table).
local PCF_DISABLE_PANIC_IN_VEHICLE = 69
local PCF_DONT_CLOSE_VEHICLE_DOOR = 546

-- A spawned ped comes without clothes and stays invisible: copy the outfit of a ped of the same model.
function M.dress(fare: string, model: string?, source: string?, near: Point): boolean
    local src = source
    if src == nil or not exists(src) or model_of(src) ~= model then
        src = nil
        for _, p in Peds.walkers(near.x, near.y, near.z, LOOKALIKES) do
            if p ~= fare and model_of(p) == model and not Peds.served(p) then
                src = p
                break
            end
        end
    end
    if src == nil then
        log("no ped of model " .. tostring(model) .. " to copy an outfit from")
        return false
    end
    local okr, coll = call("MISC::_REQUEST_OUTFIT_COLLECTION", "->u32")
    if not okr or bit32.band(coll :: number, 0xFFFF) == 0xFFFF then
        log("no outfit collection")
        return false
    end
    local okc, copied = call("MISC::_COPY_APPEARANCE_OF_PED_TO_OUTFIT_COLLECTION", "h,u32->b", src, coll)
    if not okc or not copied then
        okc, copied = call("MISC::_COPY_PED_OUTFIT_TO_COLLECTION", "h,u32->b", src, coll)
    end
    local applied = false
    if okc and copied then
        local oka, a = call("MISC::_FORCE_APPLY_OUTFIT_AND_OVERRIDES_FROM_COLLECTION_TO_PED",
            "u32,u64,h,u64,u64,u32->b", coll, 0, fare, 0, 0, 0)
        applied = oka and a == true
        if not applied then
            local okb, b = call("MISC::_FORCE_APPLY_OUTFIT_FROM_COLLECTION_TO_PED", "u32,u64,h,u32->b", coll, 0, fare, 0)
            applied = okb and b == true
        end
    end
    call("MISC::_RELEASE_OUTFIT_COLLECTION", "u32->", coll)
    call("ENTITY::RESET_ENTITY_ALPHA", "h->", fare)
    call("ENTITY::SET_ENTITY_VISIBLE", "h,b->", fare, true)
    log(string.format("outfit copied=%s applied=%s", tostring(copied), tostring(applied)))
    return applied
end

-- A fare joins the player's relationship group (current and default): fares let go otherwise attack.
local function befriend(ped: string)
    local player = H.player_ped()
    if player == nil then
        return
    end
    local okp, group = call("PED::GET_PED_RELATIONSHIP_GROUP_HASH", "h->u32", player)
    local okf, was = call("PED::GET_PED_RELATIONSHIP_GROUP_HASH", "h->u32", ped)
    if not okp then
        return
    end
    call("PED::SET_PED_RELATIONSHIP_GROUP_DEFAULT_HASH", "h,u32->", ped, group)
    call("PED::SET_PED_RELATIONSHIP_GROUP_HASH", "h,u32->", ped, group)
    Mind.remember(ped, if okf then was :: number else nil)
    log(string.format("fare relationship group %08X -> %08X (the player's)", if okf then was :: number else 0,
        group :: number))
end

function M.take(ped: string)
    Peds.serve(ped)
    call("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", ped, true, true)
    call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, true)
    -- a passenger that panics leaves the moving car
    call("PED::SET_PED_CONFIG_FLAG", "h,i32,b->", ped, PCF_DISABLE_PANIC_IN_VEHICLE, true)
    call("PED::SET_PED_CONFIG_FLAG", "h,i32,b->", ped, PCF_DONT_CLOSE_VEHICLE_DOOR, false)
    -- as the game's scripts turn gestures on for someone who speaks to the player
    call("PED::SET_PED_CAN_PLAY_GESTURE_ANIMS", "h,b,i32->", ped, true, 2)
    befriend(ped)
    -- a spawned ped without a task hangs where it was made, a little above the ground, until it gets one
    call("ENTITY::PLACE_ENTITY_ON_GROUND_PROPERLY", "h,b->b", ped, false)
end

-- Some places (the garage door at MOSES) give every passenger of the player's car TASK_LEAVE_ANY_VEHICLE (script task
-- 53) as the door opens; a fare on a ride cancels it at once and stays seated.
local TASK_LEAVE_ANY_VEHICLE = 53
function M.keep_seated(fare: string)
    local ok, st = call("TASK::GET_SCRIPT_TASK_STATUS", "h,i32->i32", fare, TASK_LEAVE_ANY_VEHICLE)
    if ok and (st == 0 or st == 1) then
        call("TASK::CLEAR_PED_TASKS", "h,b->", fare, false)
        log(string.format("fare told to leave the cab by the game (task status %d): cancelled", st))
    end
end

return M
