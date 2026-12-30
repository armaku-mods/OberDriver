--!strict
-- Ober's phone app: a tile that opens a borrowed Settings screen with Ober's words.

local U = require("ober_util")
local Text = require("ober_text")
local Stats = require("ober_stats")
local Screen = require("ober_screen")

local call, log = U.call, U.log

local M = {}

export type Hooks = {
    ready: () -> boolean,
    refusal: () -> string?,
    toggle: () -> (),
    closed: () -> (),
}

local hooks: Hooks = {
    ready = function(): boolean
        return false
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

local APP_NAME = "Ober"
local APP_ICON = "media/ober_icon.png"
local PHONE_CHANNEL = 0xC44A10D7
local MSG_FOCUS, MSG_ACTION, ACTION_OPEN, ACTION_CLOSE = 0x984750E7, 0xB841988C, 0xE15DE0A1, 0xDE4D21CB
local ACTION_BACK = 0x728E4B44
local ROW_STATUS = 3 -- the plug-in row (rows 0, 1, the section title 2, then 3)
-- A clone of the Settings app (the screen to borrow): both tiles report Settings' id, so ours is told apart
-- by VISE's count at our own peek.
local CLONE_OF = 0xA4FEB6F7
local LBL_HEAD, LBL_SUB = 0x3E223E66, 0x8C61189D
-- The head shows the protagonist's name: this is the other one's.
local LBL_HEAD_2 = 0x49B643BB
local AVATARS = { "0xAFDFB932A8245058", "0x3A05722D58C81772" } -- vise-validate: ignore
local LBL_ROW0, LBL_ROW1, LBL_SECTION, LBL_ROW2 = 0xBF03BCA5, 0x26806143, 0x4E692A09, 0x22D8A919
-- Data-bound fields can change while the screen is open: VISE puts a second label into them (lent from the
-- plug-in page's texts).
local LBL_SUB_ALT, LBL_ROW2_ALT = 0xE9C3A573, 0x32045BA0
local SCREEN_LABELS = { LBL_HEAD, LBL_HEAD_2, LBL_SUB, LBL_ROW0, LBL_ROW1, LBL_SECTION, LBL_ROW2, LBL_SUB_ALT,
    LBL_ROW2_ALT }
local live_shown: { [number]: number } = {}
local app_asked = false
local app_id: number? = nil
local app_icon: any = 0
local in_ours = false
local our_row = 0
local screen_ours = false
local says_on = false

local function gameui_phone(): any
    local gameui = (vise :: any).gameui
    return if gameui ~= nil then gameui.phone else nil
end

-- While the phone is closed VISE keeps the tile queued and still gives its id; it lands at the next fill.
local function add_app()
    local phone = gameui_phone()
    if phone == nil or phone.app_add == nil then
        log("phone app: no vise.gameui.phone.app_add")
        return
    end
    local ok, id, err = pcall(phone.app_add, APP_NAME, Text.TITLE, app_icon, CLONE_OF)
    if ok and type(id) == "number" and id ~= 0 then
        app_id = id
    end
    log(string.format("phone app %s: %s %s", APP_NAME, tostring(if ok then id else "error"),
        tostring(if ok then err else id)))
end

-- VISE takes a script's tiles out when it unloads.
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
    add_app()
end

local function launches(): number
    local phone = gameui_phone()
    if app_id == nil or phone == nil or phone.app_poll == nil then
        return 0
    end
    local n = 0
    for _ = 1, 8 do
        local ok, got = pcall(phone.app_poll, app_id)
        if not (ok and got == app_id) then
            break
        end
        n += 1
    end
    return n
end

local function status_words(): string
    return Text.get(if hooks.ready() then Text.AVAILABLE else Text.SIGNED_OUT)
end

local function blocked(): boolean
    return not hooks.ready() and hooks.refusal() ~= nil
end

local function button_words(): string
    return if hooks.ready() then Text.get(Text.QUIT) else Text.start()
end

-- One figure a line ("~n~"): two on a line wrap mid-figure. Plain text: "~b~" shows as "<b>".
local function block(title: string, lines: { string }): string
    return Text.capitals(title) .. "~n~" .. table.concat(lines, "~n~")
end

local function line(label: Text.Label, value: string): string
    return string.format("%s: %s", Text.get(label), value)
end

local function today_words(): string
    local rides, money = Stats.today()
    return block(Text.get(Text.TODAY), {
        line(Text.JOBS_DONE, tostring(rides)),
        line(Text.EARNINGS, Text.money(money)),
    })
end

local function overview_words(): string
    local s = Stats.now
    local lines = {
        line(Text.JOBS_DONE, tostring(s.rides)),
        line(Text.EARNINGS, Text.money(s.money)),
        line(Text.DISTANCE_TRAVELED, Text.distance(s.meters)),
        line(Text.SPEED, Text.speed(Stats.speed())),
    }
    local top = Stats.top_area()
    local area = if top ~= 0 then Text.words_of(top) else nil
    if area ~= nil then
        table.insert(lines, line(Text.MOST_VISITED, area))
    end
    return block(Text.get(Text.OVERVIEW), lines)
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
        set_words(LBL_ROW0, today_words())
        set_words(LBL_ROW1, overview_words())
        set_words(LBL_SECTION, Text.get(Text.STATUS))
        set_words(LBL_ROW2, button_words())
        avatars_ours(true)
        says_on = hooks.ready()
        Screen.show(true, says_on, blocked())
    elseif screen_ours then
        Screen.show(false, hooks.ready(), false)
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

-- The phone's back is INPUT_GAME_MENU_CANCEL; a tick without it makes the second press a new one.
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

-- The open screen keeps the words it was built with.
local function says_now()
    says_on = hooks.ready()
    Screen.show(true, says_on, blocked())
    local live = live_set(LBL_SUB, LBL_SUB_ALT, status_words())
    live = live_set(LBL_ROW2, LBL_ROW2_ALT, button_words()) and live
    if not live and not Screen.available() then
        close_phone()
    end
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

local focus_slot, focus_tile = -1, 0
-- VISE counts a launch only while the home takes input at the peek: a launch is ours too when its focus was on
-- our tile just before.
local FOCUS_KEPT = 0.5
local focus_ours_at: number? = nil
local focus_seen = "not asked"
local our_slot: number? = nil

local function slot_is_ours(slot: number): boolean
    local phone = gameui_phone()
    if phone ~= nil and phone.home_apps ~= nil then
        local ok, rows = pcall(phone.home_apps)
        if ok and type(rows) == "table" then
            for _, row in rows do
                if row.slot == slot and row.tile_id == CLONE_OF then
                    if row.id == app_id then
                        our_slot = slot
                    elseif our_slot == slot then
                        our_slot = nil
                    end
                end
            end
        end
    end
    return our_slot == slot
end

-- The phone can leave our screen with neither "back" nor "closed" among its messages, so VISE's count of the home's
-- clears is looked at too: it stands still from the tile's press to the way out.
local seen_cleared: number? = nil
local home_cleared: number? = nil

-- `said`: the phone went from under our screen without a message.
local function phone_closed(said: boolean?)
    if close_wanted_at ~= nil then
        log(string.format("phone closed %.2f s after our back presses", U.clock - (close_wanted_at :: number)))
        close_wanted_at = nil
    end
    if screen_ours and not said then
        log("our screen left (the phone closed)")
    end
    backs_left = 0
    in_ours = false
    focus_ours_at, focus_slot, focus_tile = nil, -1, 0
    home_cleared = nil
    set_screen_ours(false)
    hooks.closed()
end

local function focus_tick()
    local phone = gameui_phone()
    if app_id == nil or phone == nil or phone.screen_state == nil then
        return
    end
    local ok, s = pcall(phone.screen_state)
    if not ok or type(s) ~= "table" then
        return
    end
    local kind, id = s.focused_app_kind, s.focused_app_id
    focus_seen = string.format("%s %s in slot %s", tostring(kind), tostring(id), tostring(s.focused_slot))
    seen_cleared = if type(s.home_clear_generation) == "number" then s.home_clear_generation else nil
    if screen_ours and (s.home_active == false or (home_cleared ~= nil and seen_cleared ~= home_cleared)) then
        log(string.format("the phone left our screen without a word (its home %s, cleared %s times since our tile)",
            if s.home_active == false then "is gone" else "is there",
            if home_cleared ~= nil and seen_cleared ~= nil then tostring(seen_cleared - home_cleared) else "?"))
        phone_closed(true)
    end
    if kind == "vise_app" and id == app_id then
        focus_ours_at = U.clock
        if type(s.focused_slot) == "number" and s.focused_slot >= 0 then
            our_slot = s.focused_slot
        end
    elseif kind ~= "none" then
        focus_ours_at = nil
    end
end

local function phone_tick()
    local okp, pending = pcall(vise.native.call, "UIEVENTS::EVENTS_UI_IS_PENDING", "u32->b", PHONE_CHANNEL)
    if not okp or not pending then
        return
    end
    -- Launches counted at earlier peeks are old: our words were not in when the screen was built.
    local old = launches()
    if old > 0 then
        log(string.format("phone app: %d launch(es) counted before our peek", old))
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
                -- the phone is on its home and neither "back" nor "closed" was seen: our picture goes too
                log("our screen left")
                set_screen_ours(false)
            end
            in_ours = false
            focus_slot, focus_tile = buffer.readu32(msg, 4), arg
        elseif in_ours then
            our_row = buffer.readu32(msg, 4)
            log(string.format("our screen: row %d", our_row))
        end

    elseif kind == MSG_ACTION and arg == ACTION_OPEN and not in_ours then
        local ours_ago = if focus_ours_at ~= nil then U.clock - (focus_ours_at :: number) else math.huge
        if launches() == 0 then
            if ours_ago <= FOCUS_KEPT then
                log(string.format("phone app: VISE counted no launch, its focus was on our tile %.2f s before (%s)",
                    ours_ago, focus_seen))
            elseif focus_tile == CLONE_OF and slot_is_ours(focus_slot) then
                log(string.format("phone app: VISE counted no launch, the highlight was on our slot %d (VISE's focus: %s)",
                    focus_slot, focus_seen))
            else
                log(string.format("phone: an app opened and was not counted as ours (last focus: slot %d, tile %08X; "
                    .. "VISE's focus before: %s; our slot: %s)", focus_slot, focus_tile, focus_seen, tostring(our_slot)))
                return
            end
        end
        -- Not popped: the phone opens the Settings screen for our tile. Our words go in first (read when it builds).
        set_screen_ours(true)
        in_ours = true
        our_row = 0
        home_cleared = seen_cleared
        log("phone app opened")

    elseif kind == MSG_ACTION and arg == ACTION_CLOSE then
        phone_closed()

    elseif in_ours and kind == MSG_ACTION and arg == ACTION_BACK then
        -- Presses in our screen are popped, so it never goes deeper: back is the way home.
        in_ours = false
        home_cleared = nil
        log("our screen left (back)")
        set_screen_ours(false)

    elseif in_ours and kind == MSG_ACTION and arg ~= ACTION_OPEN then
        -- A press in our screen: taken from the queue, so the Settings script does not act on it.
        call("UIEVENTS::EVENTS_UI_POP_MESSAGE", "u32->", PHONE_CHANNEL)
        if Screen.splash() then
            log(string.format("our screen: a press under the logo does nothing (row %d, %08X)", our_row, arg))
            return
        end
        log(string.format("our screen: press on row %d (%08X)", our_row, arg))
        if our_row == ROW_STATUS or Screen.available() then
            local was = hooks.ready()
            hooks.toggle()
            if hooks.ready() == was then
                log("our screen: the press starts nothing (" .. tostring(hooks.refusal()) .. ")")
            else
                says_now()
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
    focus_tick()
    phone_tick()
    if screen_ours and hooks.ready() ~= says_on then
        says_now()
    end
    close_tick()
    Screen.tick()
end

function M.unload()
    pcall(set_screen_ours, false)
    pcall(Screen.unload)
end

return M
