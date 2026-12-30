--!strict
-- The driver's hands before a choice. Food or a drink in use brings the game's own prompts, and Accept does not show
-- beside them. The game's scripts end such an item where they need the player's hands; that leaves the thing in the
-- hand, of no use any more, so it is deleted. The phone is such an item too and is left alone, and so is whatever is in
-- a hand without being an item in use (a weapon).

local H = require("vise_helpers")
local U = require("ober_util")
local Phone = require("ober_phone")

local call, log = U.call, U.log

local M = {}

-- An item's use is ended at every look while it goes on: asked before the thing is back in the hand, nothing ends.
local EVERY, DELETES = 0.25, 3
local PHONE_ITEM = 0x84648FA4

local looked_at, busy = -math.huge, false
local since: number? = nil
local calls = 0
-- what was in the hand when its use was ended, until it is gone
local left: string? = nil
local deletes = 0

local function held(me: string): string?
    for _, name in { "ENTITY::_GET_ENTITY_ATTACHED_TO_PED_RIGHT_HAND", "ENTITY::_GET_ENTITY_ATTACHED_TO_PED_LEFT_HAND" } do
        local ok, e = call(name, "h->h", me)
        if ok and e ~= nil and vise.native.handle_valid(e) then
            return e
        end
    end
    return nil
end

function M.busy(): boolean
    if U.clock - looked_at < EVERY then
        return busy
    end
    looked_at = U.clock
    local me = H.player_ped()
    if me == nil or Phone.in_hand(me) then
        busy = false
        return false
    end
    local ok, running = call("TASK::IS_PED_RUNNING_TASK_ITEM_INTERACTION", "h,b->b", me, false)
    busy = ok and running == true
    if busy then
        local oki, id = call("TASK::GET_ITEM_INTERACTION_ITEM_ID", "h,i32->u32", me, 1)
        busy = not (oki and id == PHONE_ITEM)
    end
    local thing = held(me)
    if busy then
        left, deletes = thing or left, 0
        if since == nil then
            since, calls = U.clock, 0
            log(string.format("the driver has an item in the hand (%s): its use is ended for the choice",
                if thing ~= nil then tostring(U.model_of(thing)) else "not in the hand yet"))
        end
        calls += 1
        call("TASK::_TASK_CLEAR_ITEM_INTERACTION", "h,b,b,b->h", me, false, true, false)
    elseif since ~= nil then
        log(string.format("the item's use is over after %.1f s and %d calls", U.clock - (since :: number), calls))
        since = nil
    end
    if not busy and left ~= nil then
        if thing ~= left then
            log("the driver's hand is free")
            left = nil
        elseif deletes < DELETES then
            deletes += 1
            call("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", thing, true, true)
            call("ENTITY::DELETE_ENTITY", "buf->", U.handle_buffer(thing))
            log(string.format("what the item left in the hand (%s) deleted (try %d)", tostring(U.model_of(thing)), deletes))
        else
            log("what the item left in the hand is still there: left alone")
            left = nil
        end
    end
    return busy
end

return M
