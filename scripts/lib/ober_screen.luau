--!strict
-- Ober's app inside the phone (ober_phone draws into the phone's own display): black, the logo for a second, then
-- the status, the day's earnings, the totals as cards and one button that starts or ends the shift. The borrowed
-- Settings screen stays underneath for the phone's buttons.

local H = require("vise_helpers")
local Text = require("ober_text")
local Stats = require("ober_stats")
local Phone = require("ober_phone")
local U = require("ober_util")

local M = {}

local SPLASH, FADE = 1.0, 0.25

local BG = { 0, 0, 0 }
local CARD = { 24, 24, 24 }
local WHITE = { 255, 255, 255 }
local GREY = { 160, 160, 160 }
local DIM = { 96, 96, 96 }
local GREEN = { 6, 193, 103 }

type View = { open: boolean, opened_at: number, online: boolean }
local view: View = { open = false, opened_at = 0, online = false }

function M.available(): boolean
    return Phone.ready()
end

function M.show(open: boolean, online: boolean)
    if open and not view.open then
        view.opened_at = U.clock
    end
    view.open, view.online = open, online
end

-- The surface's edges the phone's frame covers.
local LEFT, RIGHT, TOP, BOTTOM = 40, 650, 96, 1150

local function card(x: number, y: number, w: number, h: number, caption: string, value: string, a: number)
    Phone.round_rect(x, y, w, h, 26, CARD, a)
    Phone.text(x + 26, y + 26, caption, "semibold", 25, GREY, a)
    Phone.text(x + 26, y + h - 78, value, "bold", 50, WHITE, a)
end

local function splash(a: number)
    local size = 300
    Phone.image("ober_logo", (Phone.W - size) / 2, (Phone.H - size) / 2 - 40, size, size, a)
end

local function app(a: number)
    -- word mark: the app's name, its first word heavy
    local first = string.match(Text.TITLE, "^(%S+)") or Text.TITLE
    local rest = string.sub(Text.TITLE, #first + 1)
    local w1 = Phone.text(LEFT, TOP + 4, first, "black", 52, WHITE, a)
    Phone.text(LEFT + w1, TOP + 4, rest, "bold", 52, WHITE, a)

    -- status pill
    local status = Text.get(if view.online then Text.AVAILABLE else Text.SIGNED_OUT)
    local sw = Phone.width(status, "semibold", 26)
    local pw, ph = sw + 64, 50
    local px, py = RIGHT - pw, TOP + 6
    Phone.round_rect(px, py, pw, ph, ph / 2, CARD, a)
    Phone.circle(px + 26, py + ph / 2, 8, if view.online then GREEN else DIM, a)
    Phone.text(px + 44, py + 10, status, "semibold", 26, WHITE, a)

    -- today
    local rides, money = Stats.today()
    local y = TOP + 120
    Phone.text(LEFT, y, Text.capitals(Text.get(Text.TODAY)), "semibold", 26, GREY, a)
    Phone.text(LEFT - 4, y + 36, Text.money(money), "black", 120, WHITE, a)
    Phone.text(LEFT, y + 186, string.format("%s: %d", Text.get(Text.JOBS_DONE), rides), "regular", 30, GREY, a)

    -- totals
    local s = Stats.now
    local gap = 20
    local cw, ch = (RIGHT - LEFT - gap) / 2, 150
    local gy = y + 250
    card(LEFT, gy, cw, ch, Text.get(Text.JOBS_DONE), tostring(s.rides), a)
    card(LEFT + cw + gap, gy, cw, ch, Text.get(Text.EARNINGS), Text.money(s.money), a)
    card(LEFT, gy + ch + gap, cw, ch, Text.get(Text.DISTANCE_TRAVELED), Text.distance(s.meters), a)
    card(LEFT + cw + gap, gy + ch + gap, cw, ch, Text.get(Text.WINNING_STREAK), tostring(s.best), a)
    local top_area = Stats.top_area()
    local area = if top_area ~= 0 then Text.words_of(top_area) else nil
    card(LEFT, gy + 2 * (ch + gap), RIGHT - LEFT, ch, Text.get(Text.MOST_VISITED), area or "-", a)

    -- the one button
    local bh = 110
    local by = BOTTOM - bh
    local label = Text.get(if view.online then Text.QUIT else Text.START)
    if view.online then
        Phone.round_rect(LEFT, by, RIGHT - LEFT, bh, bh / 2, CARD, a)
        Phone.text(Phone.W / 2, by + 30, label, "bold", 44, WHITE, a, "center")
    else
        Phone.round_rect(LEFT, by, RIGHT - LEFT, bh, bh / 2, WHITE, a)
        Phone.text(Phone.W / 2, by + 30, label, "bold", 44, BG, a, "center")
    end
end

local function paint()
    Phone.rect(0, 0, Phone.W, Phone.H, BG, 1)
    local t = U.clock - view.opened_at
    if t < SPLASH + FADE then
        splash(if t < SPLASH then 1 else 1 - (t - SPLASH) / FADE)
    end
    if t >= SPLASH then
        app(math.clamp((t - SPLASH) / FADE, 0, 1))
    end
end

-- The phone's navigation while our screen is open: its one button needs none, and the Settings rows underneath
-- clicked audibly as the focus moved over them (user 12-15). Every frame, for that frame.
local NAV_NAMES = { "INPUT_FRONTEND_NAV_UP", "INPUT_FRONTEND_NAV_DOWN", "INPUT_FRONTEND_NAV_LEFT",
    "INPUT_FRONTEND_NAV_RIGHT", "INPUT_FRONTEND_UP", "INPUT_FRONTEND_DOWN", "INPUT_FRONTEND_LEFT",
    "INPUT_FRONTEND_RIGHT",
    "INPUT_GAME_MENU_UP", "INPUT_GAME_MENU_DOWN", "INPUT_GAME_MENU_LEFT", "INPUT_GAME_MENU_RIGHT", "INPUT_CELLPHONE_UP",
    "INPUT_CELLPHONE_DOWN", "INPUT_CELLPHONE_LEFT", "INPUT_CELLPHONE_RIGHT", "INPUT_CELLPHONE_SCROLL_FORWARD",
    "INPUT_CELLPHONE_SCROLL_BACKWARD" }
local NAV: { number } = {}
for _, name in NAV_NAMES do
    table.insert(NAV, vise.joaat(name) :: number)
end

local function hold_navigation()
    for _, control in NAV do
        pcall(vise.native.call, "PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, control, true)
    end
end

-- Every tick: our display on the phone while our screen is open, the phone's own back otherwise.
function M.tick()
    Phone.load()
    if not view.open then
        Phone.detach()
        return
    end
    hold_navigation()
    local me = H.player_ped()
    if me == nil or not Phone.frame(me, paint) then
        Phone.detach()
    end
end

function M.unload()
    Phone.detach()
end

return M
