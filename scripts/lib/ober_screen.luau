--!strict
-- Ober's app inside the phone (ober_phone draws into the phone's own display): black, the logo and the slogan first, then
-- the status, the day's earnings, the totals as cards and one button that starts or ends the shift. The borrowed
-- Settings screen stays underneath for the phone's buttons.

local H = require("vise_helpers")
local Text = require("ober_text")
local Stats = require("ober_stats")
local Phone = require("ober_phone")
local Pics = require("ober_area_pics")
local U = require("ober_util")

local M = {}

local SPLASH, FADE = 1.5, 0.25

-- The phone's display takes these as linear light and shows them far brighter: 1 as about 13, 3 as 28, 100 as 168.
local BG = { 1, 1, 1 }
local CARD = { 3, 3, 3 }
local PILL = { 5, 6, 5 }
local WHITE = { 225, 225, 225 }
local INK = { 1, 1, 1 }
local GREY = { 120, 120, 120 }
local GREEN = { 50, 205, 60 }
local RED = { 225, 38, 32 }
local STREETS = { 4, 4, 4 }
-- The game's photos darkened, so that they look as they do elsewhere and leave the words to be read.
local PHOTO = { 70, 70, 70 }

-- What stands before a caption: a picture of the game's (its key, the part of it that is drawn on), and a drawing of our
-- own where VISE cannot give single pictures. Grey like the captions: in colour they drew the eye from the figures (user
-- 12-18); colour is left to the area's photo and lettering and to the status dot.
type Icon = { key: string, box: { number }, own: string }
local ICONS: { [string]: Icon } = {
    jobs = { key = "0x45EFAC564657A2B2", box = { 0.094, 0.094, 0.906, 0.906 }, own = "case" }, -- vise-validate: ignore
    money = { key = "0x87E97F22E7FB9797", box = { 0.188, 0.172, 0.812, 0.828 }, own = "coins" }, -- vise-validate: ignore
    way = { key = "0x54ED4403C2C3E1D0", box = { 0.000, 0.000, 1.000, 1.000 }, own = "pin" }, -- vise-validate: ignore
    streak = { key = "0x4251C4699AF180FF", box = { 0.000, 0.000, 1.000, 1.000 }, own = "cup" }, -- vise-validate: ignore
    place = { key = "0xC91C9C8D7A02DCB5", box = { 0.094, 0.000, 0.891, 1.000 }, own = "pin" }, -- vise-validate: ignore
}

-- An icon, its drawing `size` high or wide around cx, cy.
local function icon(what: string, cx: number, cy: number, size: number, a: number)
    local i = ICONS[what]
    local b = i.box
    local w, h = b[3] - b[1], b[4] - b[2]
    local k = size / math.max(w, h)
    if not Phone.game_image(i.key, cx - w * k / 2, cy - h * k / 2, w * k, h * k, GREY, a, b[1], b[2], b[3], b[4]) then
        Phone.drawing(i.own, cx - size / 2, cy - size / 2, size, size, GREY, a)
    end
end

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

-- The phone's own line with the clock shows on its home screen only: the surface is ours from edge to edge.
local LEFT, RIGHT, BOTTOM = 40, 650, 1160

-- Of the brand, so in English everywhere.
local SLOGAN = "Get off anywhere."

-- The captions of the cards share one size: what the longest of them can have on its line.
local ICON, GAP, PAD, CAPTION = 38, 12, 26, 22
local function caption_size(captions: { string }, room: number): number
    local size = CAPTION
    for _, s in captions do
        size = math.min(size, Phone.fit(s, "regular", CAPTION, room))
    end
    return size
end

local function card(x: number, y: number, w: number, h: number, what: string, words: string, size: number, value: string, a: number)
    Phone.round_rect(x, y, w, h, 28, CARD, a)
    local cy = y + h * 0.3
    icon(what, x + PAD + ICON / 2, cy, ICON, a)
    Phone.line(x + PAD + ICON + GAP, cy, words, "regular", size, GREY, a)
    Phone.line(x + PAD, y + h * 0.69, value, "bold", Phone.fit(value, "bold", 50, w - 2 * PAD), WHITE, a)
end

-- The card of the area most visited: its photo on the right, fading into the card, its name (or the game's lettering
-- for it) over it.
local function area_card(x: number, y: number, w: number, h: number, words: string, size: number, name: string, pic: any,
    a: number)
    Phone.round_rect(x, y, w, h, 28, CARD, a)
    local photo = if pic ~= nil then pic.photo else nil
    if photo ~= nil then
        local pw = h * 2.6
        local px = x + w - pw
        if Phone.game_image(photo.key, px, y, pw, h, PHOTO, a, photo.u1, photo.v1, photo.u2, photo.v2) then
            Phone.fade_left(px, y, pw * 0.75, h, CARD, a)
            Phone.round_right(px, y, pw, h, 28, BG, a)
        end
    end
    local cy = y + h * 0.3
    icon("place", x + PAD + ICON / 2, cy, ICON, a)
    local tx = x + PAD + ICON + GAP
    Phone.line(tx, cy, words, "regular", Phone.fit(words, "regular", size, 340), GREY, a)
    local logo = if pic ~= nil then pic.logo else nil
    local k = if logo ~= nil then logo.scale or 1 else 1
    if logo ~= nil and Phone.game_image(logo.key, x + PAD - 4, y + h * 0.69 - 28 * k, (logo.u2 - logo.u1) * 224 * k, 56 * k,
        WHITE, a, logo.u1, 0, logo.u2, 1) then
        return
    end
    Phone.line(x + PAD, y + h * 0.69, name, "semibold", Phone.fit(name, "semibold", 37, w - 2 * PAD), WHITE, a)
end

-- The first second: the icon's word and arrow.
local function splash(a: number)
    local mid, cy = Phone.W / 2, 500
    Phone.drawing("word", mid - 160, cy - 65, 320, 130, WHITE, a)
    Phone.drawing("mark", mid - 55, cy + 80, 110, 110, WHITE, a)
    Phone.line(mid, cy + 290, SLOGAN, "semibold", 34, GREY, a, "center")
end

local CAR_X, CAR_Y = 510, 288
local function app(a: number)
    Phone.drawing("streets", 0, -48, 690, 450, STREETS, a)
    if view.online then
        Phone.drawing("halo", CAR_X - 46, CAR_Y - 46, 92, 92, { 2, 2, 2 }, a)
        Phone.drawing("route", 0, -48, 690, 450, { 170, 170, 170 }, a)
        Phone.drawing("car", CAR_X - 28, CAR_Y - 30, 56, 56, { 190, 190, 190 }, a)
    end

    -- the app's arrow and name
    local head = 76
    Phone.drawing("mark", LEFT - 7, head - 28, 56, 56, WHITE, a)
    local named = LEFT + 60 + Phone.line(LEFT + 60, head, Text.TITLE, "semibold", 41, WHITE, a)

    -- status pill
    local status = Text.get(if view.online then Text.AVAILABLE else Text.SIGNED_OUT)
    local size = Phone.fit(status, "medium", 23, RIGHT - named - 24 - 66)
    local pw, ph = Phone.width(status, "medium", size) + 66, 54
    local px, py = RIGHT - pw, head - ph / 2
    Phone.round_rect(px, py, pw, ph, ph / 2, PILL, a)
    Phone.circle(px + 28, head, 9.5, if view.online then GREEN else RED, a)
    Phone.line(px + 47, head, status, "medium", size, WHITE, a)

    -- today
    local rides, money = Stats.today()
    Phone.line(LEFT, 176, Text.get(Text.TODAY), "semibold", 36, WHITE, a)
    local sum = Text.money(money)
    Phone.line(LEFT - 3, 267, sum, "huge", Phone.fit(sum, "huge", 134, RIGHT - LEFT), WHITE, a)
    local jobs = Text.get(Text.JOBS_DONE)
    icon("jobs", LEFT + 16, 360, 32, a)
    local tx = LEFT + 32 + GAP
    local line = string.format("%s: %d", jobs, rides)
    Phone.line(tx, 360, line, "regular", Phone.fit(line, "regular", 26, RIGHT - tx), GREY, a)

    -- totals
    local s = Stats.now
    local gap = 20
    local cw, ch = (RIGHT - LEFT - gap) / 2, 166
    local gy = 406
    local earned, driven, streak = Text.get(Text.EARNINGS), Text.get(Text.DISTANCE), Text.get(Text.WINNING_STREAK)
    local done = Text.get(Text.COMPLETED)
    local cs = caption_size({ done, earned, driven, streak }, cw - PAD - ICON - GAP - 16)
    card(LEFT, gy, cw, ch, "jobs", done, cs, tostring(s.rides), a)
    card(LEFT + cw + gap, gy, cw, ch, "money", earned, cs, Text.money(s.money), a)
    card(LEFT, gy + ch + gap, cw, ch, "way", driven, cs, Text.distance(s.meters), a)
    card(LEFT + cw + gap, gy + ch + gap, cw, ch, "streak", streak, cs, tostring(s.best), a)
    local top_area = Stats.top_area()
    local area = if top_area ~= 0 then Text.words_of(top_area) else nil
    -- French and Italian names carry their form with "to" behind a bar
    area_card(LEFT, gy + 2 * (ch + gap), RIGHT - LEFT, 184, Text.get(Text.MOST_VISITED), cs,
        if area ~= nil then string.match(area, "^(.-)%s*|") or area else "-", Pics.areas[top_area], a)

    -- the one button
    local bh = 112
    local by = BOTTOM - bh
    local label = if view.online then Text.get(Text.QUIT) else Text.start()
    Phone.round_rect(LEFT, by, RIGHT - LEFT, bh, bh / 2, WHITE, a)
    local bs = Phone.fit(label, "bold", 44, RIGHT - LEFT - 160)
    local whole = 34 + 18 + Phone.width(label, "bold", bs)
    local bx = Phone.W / 2 - whole / 2
    Phone.drawing(if view.online then "stop" else "play", bx - 3, by + bh / 2 - 20, 40, 40, INK, a)
    Phone.line(bx + 34 + 18, by + bh / 2, label, "bold", bs, INK, a)
end

-- Asked for while the logo shows, the game's pictures are there when it goes.
local function ask()
    for _, i in ICONS do
        Phone.game_ready(i.key)
    end
    local pic = Pics.areas[Stats.top_area()]
    for _, p in { if pic ~= nil then pic.photo else nil, if pic ~= nil then pic.logo else nil } :: { any } do
        Phone.game_ready(p.key)
    end
end

local function paint()
    Phone.language(Text.cjk())
    Phone.rect(0, 0, Phone.W, Phone.H, BG, 1)
    local t = U.clock - view.opened_at
    if t < SPLASH + FADE then
        ask()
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
    Phone.game_release()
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
    Phone.game_release(true)
end

return M
