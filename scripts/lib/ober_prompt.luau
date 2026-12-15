--!strict
-- The game's own button prompts at the bottom right (HUD::_UI_PROMPT_*) for a ride offer: Accept, whose ring fills
-- by itself over the offer's time (a short hold fills it at once; either way it reports "hold completed"), and
-- Decline. Tried in game 12-13: only the context actions report presses (the menu and frontend ones never did); the
-- timed mode's ring reported neither a press nor its end; a second prompt on the same action does not show. A
-- prompt is deleted at once while still valid, as the game's scripts do with a completed hold prompt: switched to
-- standard mode and hidden before a later delete, a completed ring stayed on screen, frozen.
local U = require("ober_util")

local call, log = U.call, U.log

local M = {}

-- The game's "Accept" and "Decline" (global text block, in the player's language).
local ACCEPT_LABEL, DECLINE_LABEL = 0x44C423F6, 0x1DC4BA7F
local ACCEPT_ACTION, DECLINE_ACTION = vise.joaat("INPUT_CONTEXT_A"), vise.joaat("INPUT_CONTEXT_B")

local HOLD_MS = 200

local accept_id: number? = nil
local decline_id: number? = nil
local was_down: { [string]: boolean } = {}
-- A press counts only after the button was seen up once since the prompts were made: Circle still down from closing
-- the map is no decline. (A 1 s grace after the map instead lost a quick decline: Accept's ring stays completed,
-- a tap does not.)
local armed: { [string]: boolean } = {}

local function make(action: number, label: number, fill_ms: number?): number?
    local ok, id = call("HUD::_UI_PROMPT_REGISTER_BEGIN", "->i32")
    if not ok or type(id) ~= "number" then
        return nil
    end
    call("HUD::_UI_PROMPT_SET_CONTROL_ACTION", "i32,u32->i32", id, action)
    call("HUD::UI_PROMPT_SET_TEXT", "i32,i32->", id, label)
    if fill_ms ~= nil then
        call("HUD::_UI_PROMPT_SET_HOLD_AUTO_FILL_MODE", "i32,i32,i32->", id, fill_ms, HOLD_MS)
    else
        call("HUD::_UI_PROMPT_SET_STANDARD_MODE", "i32,i32->", id, 0)
    end
    call("HUD::_UI_PROMPT_END_REGISTRATION", "i32->", id)
    call("HUD::_UI_PROMPT_SET_ENABLED", "i32,b->", id, true)
    call("HUD::_UI_PROMPT_SET_VISIBLE", "i32,b->", id, true)
    return id
end

function M.clear()
    for _, id in { accept_id, decline_id } do
        if id ~= nil then
            local ok, valid = call("HUD::_UI_PROMPT_IS_VALID", "i32->b", id)
            if ok and valid then
                call("HUD::_UI_PROMPT_DELETE", "i32->", id)
            end
        end
    end
    accept_id, decline_id = nil, nil
    was_down = {}
    armed = {}
end

-- Accept (its ring fills over `seconds`) and Decline; false when the game made none.
function M.offer(seconds: number): boolean
    M.clear()
    accept_id = make(ACCEPT_ACTION, ACCEPT_LABEL, math.floor(seconds * 1000))
    decline_id = make(DECLINE_ACTION, DECLINE_LABEL, nil)
    if accept_id == nil or decline_id == nil then
        log("offer prompts not made")
        M.clear()
        return false
    end
    return true
end

local function pressed(id: number?, key: string): boolean
    if id == nil then
        return false
    end
    local ok, down = call("HUD::_UI_PROMPT_IS_PRESSED", "i32->b", id)
    local now = ok and down == true
    if not armed[key] then
        armed[key] = not now
        was_down[key] = now
        return false
    end
    local new = now and not was_down[key]
    was_down[key] = now
    return new
end

local function filled(id: number?): boolean
    if id == nil then
        return false
    end
    local ok, done = call("HUD::_UI_PROMPT_HAS_HOLD_MODE_COMPLETED", "i32->b", id)
    return ok and done == true
end

-- "accept" (Accept's ring full, held or run out) or "decline" (a press), once, else nil.
function M.answer(): string?
    if filled(accept_id) and not was_down["accept"] then
        was_down["accept"] = true
        return "accept"
    end
    if pressed(decline_id, "decline") then
        return "decline"
    end
    return nil
end

return M
