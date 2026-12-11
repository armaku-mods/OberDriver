--!strict
-- Ober's phone app: a tile in the phone's home grid that opens a borrowed Settings screen with Ober's words (the
-- totals, the status, a Start/Quit row). The rest of the mod reaches it through `init`'s hooks.

local U = require("ober_util")
local Text = require("ober_text")
local Stats = require("ober_stats")

local call, log = U.call, U.log

local M = {}

export type Hooks = {
    ready: () -> boolean,
    locked: () -> boolean,
    refusal: () -> string?,
    toggle: () -> (),
    closed: () -> (),
}

local hooks: Hooks = {
    ready = function(): boolean
        return false
    end,
    locked = function(): boolean
        return true
    end,
    refusal = function(): string?
        return nil
    end,
    toggle = function() end,
    closed = function() end,
}

function M.init(h: Hooks)
    hooks = h
end

-- The phone app. VISE puts one tile of ours in the phone's home grid (phone.app_add). The grid shows no names; the
-- focused app's name is in the pill under it. The phone reports on UI channel 0xC44A10D7: type
-- 0x984750E7 = the highlight moved (+4 slot, +8 tile id; 0 for rows inside an app), type 0xB841988C = an action
-- (+8): 0xE15DE0A1 an app opened, 0x728E4B44 ("exit") going back, 0xDE4D21CB the phone closed.
local APP_NAME = "Ober"
local APP_ICON = "media/ober_icon.png"
-- VISE numbers its apps from here (at most 8); only this script adds any.
local VISE_APP_FIRST, VISE_APP_LAST = 0x4C415001, 0x4C415008
local PHONE_CHANNEL = 0xC44A10D7
local MSG_FOCUS, MSG_ACTION, ACTION_OPEN, ACTION_CLOSE = 0x984750E7, 0xB841988C, 0xE15DE0A1, 0xDE4D21CB
local ACTION_BACK = 0x728E4B44
-- Rows of our screen (the borrowed Settings screen): the first one switches ready/inactive.
local ROW_STATUS = 3 -- the plug-in row (rows 0, 1, the section title 2, then 3)
-- Our tile is a clone of the Settings app: it carries Settings' id, so the phone opens the Settings screen from it
-- (the screen to borrow). Ours is told apart from the real Settings tile by its grid slot; while it has the focus,
-- VISE writes our name into the pill (phone.app_focus) and puts the script's values back when it leaves.
local CLONE_OF = 0xA4FEB6F7
-- The Settings screen's words (label hashes), ours while our tile has the focus or our screen is open: the head (the
-- protagonist's name) and its second line, rows 0 and 1, the plug-in section's title and its first row (2).
local LBL_HEAD, LBL_SUB = 0x3E223E66, 0x8C61189D
-- the head shows the protagonist's name and picture (the field before the name label); this is the other one's name
local LBL_HEAD_2 = 0x49B643BB
local AVATARS = { "0xAFDFB932A8245058", "0x3A05722D58C81772" } -- vise-validate: ignore
local LBL_ROW0, LBL_ROW1, LBL_SECTION, LBL_ROW2 = 0xBF03BCA5, 0x26806143, 0x4E692A09, 0x22D8A919
-- The head's second line and the plug-in row are data-bound, so they can change while the screen is open: VISE puts
-- a second label (words set first) into their field and notifies (phone.label_watch / label_show). The second
-- labels are lent from texts only the Settings app's plug-in page uses.
local LBL_SUB_ALT, LBL_ROW2_ALT = 0xE9C3A573, 0x32045BA0
local SCREEN_LABELS = { LBL_HEAD, LBL_HEAD_2, LBL_SUB, LBL_ROW0, LBL_ROW1, LBL_SECTION, LBL_ROW2, LBL_SUB_ALT,
    LBL_ROW2_ALT }
-- The label each live field shows now (the watched one or its second).
local live_shown: { [number]: number } = {}
local app_asked = false
local app_id: number? = nil
local app_icon: any = 0
local focus_ours = false
local our_slot: number? = nil
local in_ours = false
local our_row = 0
local pill_ours = false
local screen_ours = false

local function gameui_phone(): any
    local gameui = (vise :: any).gameui
    return if gameui ~= nil then gameui.phone else nil
end

-- Asks VISE for the tile; while the phone is closed it queues it and gives no id, so this runs again once the
-- phone reports (it deduplicates by name).
local function add_app()
    local phone = gameui_phone()
    if phone == nil or phone.app_add == nil then
        log("phone app: no vise.gameui.phone.app_add")
        return
    end
    local ok, id, err, queued = pcall(phone.app_add, APP_NAME, Text.TITLE, app_icon, CLONE_OF)
    if ok and type(id) == "number" and id ~= 0 then
        app_id = id
    elseif ok and type(queued) == "number" and queued ~= 0 then
        app_id = queued
    end
    log(string.format("phone app %s: %s %s", APP_NAME, tostring(if ok then id else "error"),
        tostring(if ok then err else id)))
end

-- First tick: load the icon, take out a tile a previous load of this script left (it may have the stock icon),
-- then ask for ours.
local function setup_app()
    app_asked = true
    local gameui = (vise :: any).gameui
    if gameui ~= nil and gameui.picture_load ~= nil then
        local ok, key, err = pcall(gameui.picture_load, APP_ICON, "ober_icon")
        if ok and key then
            app_icon = key
        end
        log(string.format("phone app icon: %s %s", tostring(if ok then key else "error"),
            tostring(if ok then err else key)))
    end
    local phone = gameui_phone()
    if phone ~= nil and phone.app_remove ~= nil then
        for id = VISE_APP_FIRST, VISE_APP_LAST do
            local ok, removed = pcall(phone.app_remove, id)
            if ok and removed == true then
                log(string.format("phone app: old tile %08X taken out", id))
            end
        end
    end
    add_app()
end

-- On foot the tile is locked like a stock app the game locks (the pill says "not available"); the check runs at each
-- focus.
local function set_pill_ours(on: boolean)
    if (on == pill_ours and not on) or app_id == nil then
        return
    end
    pill_ours = on
    local phone = gameui_phone()
    if on and phone ~= nil and phone.app_lock ~= nil then
        pcall(phone.app_lock, app_id, hooks.locked())
    end
    if phone ~= nil and phone.app_focus ~= nil then
        local ok, done, err = pcall(phone.app_focus, if on then app_id else 0)
        if not ok or not done then
            log(string.format("phone app focus: %s %s", tostring(if ok then done else "error"),
                tostring(if ok then err else done)))
        end
    end
end

-- Short words most languages share, so little needs translating.
local function status_words(): string
    return Text.get(if hooks.ready() then Text.AVAILABLE else Text.SIGNED_OUT)
end

local function button_words(): string
    return Text.get(if hooks.ready() then Text.QUIT else Text.START)
end

local function set_words(label: number, words: string)
    call("VISE::_SET_TEXT_LABEL", "u32,str->b", label, words)
end

-- The live fields back to the game's labels (the Settings screen shares the data object).
local function live_restore()
    local phone = gameui_phone()
    for _, label in { LBL_SUB, LBL_ROW2 } do
        if live_shown[label] ~= nil and live_shown[label] ~= label and phone ~= nil and phone.label_show ~= nil then
            pcall(phone.label_show, label, label)
        end
        live_shown[label] = label
    end
end

-- Our icon in place of the protagonist's picture while our screen is up (an account, not a person).
local function avatars_ours(on: boolean)
    local gameui = (vise :: any).gameui
    if gameui == nil or gameui.picture_bind == nil or app_icon == nil or app_icon == 0 then
        return
    end
    for _, key in AVATARS do
        local ok, done, err = pcall(gameui.picture_bind, key, if on then app_icon else nil)
        if not (ok and done) and on then
            log(string.format("avatar %s not replaced: %s", key, tostring(if ok then err else done)))
        end
    end
end

-- Our words onto the Settings screen's labels before it is built, or the game's words back.
local function set_screen_ours(on: boolean)
    if on then
        local phone = gameui_phone()
        if phone ~= nil and phone.label_watch ~= nil then
            pcall(phone.label_watch, LBL_SUB, true)
            pcall(phone.label_watch, LBL_ROW2, true)
        end
        -- The Start row is the first plug-in row, which a save without plug-ins hides: VISE shows it for us.
        if phone ~= nil and phone.label_rows ~= nil then
            local ok, done, err = pcall(phone.label_rows, LBL_ROW2, true)
            if not ok or not done then
                log("plug-in row not forced: " .. tostring(if ok then err else done))
            end
        end
        live_shown[LBL_SUB] = LBL_SUB
        live_shown[LBL_ROW2] = LBL_ROW2
        set_words(LBL_HEAD, Text.TITLE)
        set_words(LBL_HEAD_2, Text.TITLE)
        set_words(LBL_SUB, status_words())
        local s = Stats.now
        set_words(LBL_ROW0, string.format("%s: %d", Text.get(Text.JOBS_DONE), s.rides))
        set_words(LBL_ROW1, string.format("%s: %s · %s", Text.get(Text.EARNINGS), Text.money(s.money),
            Text.distance(s.meters)))
        set_words(LBL_SECTION, Text.get(Text.STATUS))
        set_words(LBL_ROW2, button_words())
        avatars_ours(true)
    elseif screen_ours then
        live_restore()
        local phone = gameui_phone()
        if phone ~= nil and phone.label_rows ~= nil then
            pcall(phone.label_rows, LBL_ROW2, false)
        end
        for _, label in SCREEN_LABELS do
            call("VISE::_CLEAR_TEXT_LABEL", "u32->b", label)
        end
        avatars_ours(false)
    end
    screen_ours = on
end

-- A live field to new words: the label it does not show now gets them, then VISE puts that label into the field.
local function live_set(label: number, alt: number, words: string): boolean
    local phone = gameui_phone()
    if phone == nil or phone.label_show == nil then
        return false
    end
    local next_label = if live_shown[label] == alt then label else alt
    set_words(next_label, words)
    local ok, done, err = pcall(phone.label_show, label, next_label)
    if ok and done == true then
        live_shown[label] = next_label
        return true
    end
    log(string.format("live words %08X: %s %s", label, tostring(if ok then done else "error"),
        tostring(if ok then err else done)))
    return false
end

-- Asked anew each time: a save load builds the home grid again and our tile can land in another slot.
local function slot_of_ours(): number?
    local phone = gameui_phone()
    if app_id ~= nil and phone ~= nil and phone.app_slot ~= nil then
        local ok, slot = pcall(phone.app_slot, app_id)
        if ok and type(slot) == "number" and slot >= 0 and slot ~= our_slot then
            our_slot = slot
            log(string.format("phone app: our tile is slot %d", slot))
        end
    end
    return our_slot
end

-- Closing the phone the way the player does: "back" out of our screen, then "back" on the home grid. The phone UI
-- reads its buttons natively; INPUT_GAME_MENU_CANCEL is its back (seen in game). The gap leaves one tick without
-- the press so the second one is a new press.
local BACK_ACTION = vise.joaat("INPUT_GAME_MENU_CANCEL")
local BACK_GAP = 0.1
local backs_left = 0
local back_at = 0
local close_wanted_at: number? = nil

local function close_phone()
    backs_left = 2
    back_at = U.clock
    close_wanted_at = U.clock
end

local function close_tick()
    if backs_left > 0 and U.clock >= back_at then
        pcall(vise.native.call, "PAD::SET_CONTROL_VALUE_NEXT_FRAME", "i32,u32,f32->b", 0, BACK_ACTION, 1.0)
        backs_left -= 1
        back_at = U.clock + BACK_GAP
        log("phone: back pressed for the player")
    end
    if close_wanted_at ~= nil and U.clock > (close_wanted_at :: number) + 3 then
        close_wanted_at = nil
        log("phone did not close")
    end
end

-- The phone closed (by the player or by us): our words off, and a ready driver's shift starts.
local function phone_closed()
    if close_wanted_at ~= nil then
        log(string.format("phone closed %.2f s after our back presses", U.clock - (close_wanted_at :: number)))
        close_wanted_at = nil
    end
    backs_left = 0
    in_ours = false
    focus_ours = false
    set_pill_ours(false)
    set_screen_ours(false)
    hooks.closed()
end

local function phone_tick()
    local okp, pending = pcall(vise.native.call, "UIEVENTS::EVENTS_UI_IS_PENDING", "u32->b", PHONE_CHANNEL)
    if not okp or not pending then
        return
    end
    local msg = buffer.create(128)
    local ok, got = pcall(vise.native.call, "UIEVENTS::EVENTS_UI_PEEK_MESSAGE", "u32,buf->b", PHONE_CHANNEL, msg)
    if not ok or not got then
        return
    end
    local kind = buffer.readu32(msg, 0)
    local arg = buffer.readu32(msg, 8)
    if kind == MSG_FOCUS then
        -- Grid tiles have ids; rows inside an app screen report 0.
        if arg ~= 0 then
            if in_ours then
                log("our screen left")
            end
            in_ours = false
            focus_ours = arg == CLONE_OF and buffer.readu32(msg, 4) == slot_of_ours()
            set_pill_ours(focus_ours)
            -- Set before the screen is built (it reads its words when it opens).
            if focus_ours ~= screen_ours then
                set_screen_ours(focus_ours)
            end
        elseif in_ours then
            our_row = buffer.readu32(msg, 4)
            log(string.format("our screen: row %d", our_row))
        end

    elseif kind == MSG_ACTION and arg == ACTION_OPEN and focus_ours and not in_ours and hooks.locked() then
        -- Locked: taken from the queue, so the Settings screen does not open.
        call("UIEVENTS::EVENTS_UI_POP_MESSAGE", "u32->", PHONE_CHANNEL)
        log("phone app: locked (" .. tostring(hooks.refusal()) .. ")")

    elseif kind == MSG_ACTION and arg == ACTION_OPEN and focus_ours and not in_ours then
        -- Not popped: the phone opens the Settings screen for our tile.
        in_ours = true
        our_row = 0
        log("phone app opened")

    elseif kind == MSG_ACTION and arg == ACTION_CLOSE then
        phone_closed()

    elseif in_ours and kind == MSG_ACTION and arg == ACTION_BACK then
        -- Presses in our screen are popped, so it never goes deeper: back is the way home.
        in_ours = false
        log("our screen left (back)")
        -- Fresh words for the next open (the live fields back to the watched labels first).
        live_restore()
        set_screen_ours(true)

    elseif in_ours and kind == MSG_ACTION and arg ~= ACTION_OPEN then
        -- A press in our screen: taken from the queue, so the Settings script does not act on it.
        call("UIEVENTS::EVENTS_UI_POP_MESSAGE", "u32->", PHONE_CHANNEL)
        log(string.format("our screen: press on row %d (%08X)", our_row, arg))
        if our_row == ROW_STATUS then
            hooks.toggle()
            -- The open screen keeps the words it was built with; the live fields get the new ones. If that fails
            -- the phone goes away instead, so the next open shows the new state.
            local live = live_set(LBL_SUB, LBL_SUB_ALT, status_words())
            live = live_set(LBL_ROW2, LBL_ROW2_ALT, button_words()) and live
            if not live then
                close_phone()
            end
        end

    elseif in_ours then
        log(string.format("our screen: message %08X %08X %08X", kind, buffer.readu32(msg, 4), arg))
    end
end

function M.tick()
    if not app_asked then
        setup_app()
    end
    phone_tick()
    close_tick()
end

function M.unload()
    pcall(set_pill_ours, false)
    pcall(set_screen_ours, false)
end

return M
