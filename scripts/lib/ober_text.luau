--!strict
-- Ober's words from the game's own text labels, in the language the game shows (VISE::_GET_TEXT_LABEL reads them;
-- ~1~ is filled here). Without that native the English words stand in.

local U = require("ober_util")
local Drops = require("ober_drops")
local call, log = U.call, U.log

local M = {}

-- The app's name: the shift title, the focused-app pill, the app screen's head.
M.TITLE = "Ober Driver"

export type Label = { hash: number, en: string }

M.GO_TO = { hash = 0x5450C31F, en = "Go to ~o~~1~~s~" } :: Label
M.GO_TO_LOCATION = { hash = 0x2446B0AD, en = "Go to the ~o~location~s~" } :: Label
M.STOP_VEHICLE = { hash = 0x8429311E, en = "Stop the vehicle" } :: Label
M.GET_BACK_IN = { hash = 0x944AD1B2, en = "Get back in the ~o~vehicle~s~" } :: Label
M.DRIVER_SEAT = { hash = 0x2137B4D3, en = "Get in the driver seat" } :: Label
M.UNAVAILABLE_NOW = { hash = 0x2D036D5F, en = "Currently unavailable" } :: Label
M.TRIP_COMPLETE = { hash = 0xA9A28838, en = "Trip complete" } :: Label
M.TRIP_CANCELED = { hash = 0xAADCC404, en = "Trip canceled" } :: Label
M.AVAILABLE = { hash = 0x288B5BB3, en = "Available" } :: Label
M.SIGNED_OUT = { hash = 0xF63E6AFE, en = "Signed Out" } :: Label
M.STATUS = { hash = 0x58BD1579, en = "Status" } :: Label
M.START = { hash = 0xE5DE51EA, en = "Start" } :: Label
M.QUIT = { hash = 0x02B018E2, en = "Quit" } :: Label
M.JOBS_DONE = { hash = 0x48C346A9, en = "Jobs Completed" } :: Label
M.EARNINGS = { hash = 0x2C965A4F, en = "Earnings" } :: Label
M.TODAY = { hash = 0xD342A479, en = "Today" } :: Label
M.OVERVIEW = { hash = 0x3A38040B, en = "Overview" } :: Label
M.DISTANCE_TRAVELED = { hash = 0x6E2DB55E, en = "Distance Traveled" } :: Label
M.WINNING_STREAK = { hash = 0x0DFC3559, en = "Winning Streak" } :: Label
M.MOST_VISITED = { hash = 0x31BAD337, en = "Most Visited Locations" } :: Label
M.TIP = { hash = 0x0C038BB2, en = "TIP" } :: Label
M.DESTINATION_WORD = { hash = 0xDCA49336, en = "Destination" } :: Label
M.PICKUP_WORD = { hash = 0xD6E57F1D, en = "Pick-Up" } :: Label

local SIZE = 256
local out = buffer.create(SIZE)
local native_ok = true

-- The game's words of a label hash, or nil when the label is not loaded (or VISE lacks the native).
function M.words_of(hash: number): string?
    if not native_ok then
        return nil
    end
    local ok, n = call("VISE::_GET_TEXT_LABEL", "u32,buf,i32->i32", hash, out, SIZE)
    if not ok then
        native_ok = false
        log("VISE::_GET_TEXT_LABEL unavailable: English words stand in")
        return nil
    end
    if type(n) ~= "number" or n <= 0 then
        return nil
    end
    return buffer.readstring(out, 0, n)
end

function M.get(l: Label): string
    return M.words_of(l.hash) or l.en
end

-- A label with ~1~ filled by `arg`.
function M.fill(l: Label, arg: string): string
    local template = M.get(l)
    local at = string.find(template, "~1~", 1, true)
    if at == nil then
        return template
    end
    return string.sub(template, 1, at - 1) .. arg .. string.sub(template, at + 3)
end

-- The game's income line for the payment app ("+ ~1$~" and its icon), with the fare and the tip in ~1$~.
M.INCOME = { hash = 0x82494029, en = "+ ~1$~ ~BLIP_STYLE_CASH_TYPE_PAY_APP~" } :: Label
-- The same with the pocket cash icon.
M.INCOME_CASH = { hash = 0x8E8D721E, en = "+ ~1$~ ~BLIP_STYLE_CASH_TYPE_POCKET~" } :: Label

-- How the game writes money in the player's language, read off a payment mail in `global` ("You Received $5,000
-- USD", German "5.000 $" with a no-break space): sign before or after, the thousands separator.
local MONEY_SAMPLE = 0x0B99BFBE
type MoneyStyle = { before: string, after: string, sep: string }
local money_style: MoneyStyle? = nil

local function style(): MoneyStyle
    if money_style ~= nil then
        return money_style :: MoneyStyle
    end
    local s: MoneyStyle = { before = "$", after = "", sep = "," }
    local words = M.words_of(MONEY_SAMPLE)
    if words ~= nil then
        local pre, sep, post = string.match(words, "(%$?)5([^%d]+)000([^%a%d]*)")
        if pre ~= nil then
            s.sep = sep :: string
            if pre == "" then
                s.before, s.after = "", string.gsub(post :: string, "[%s%.,]+$", "") :: string
            end
        end
    end
    money_style = s
    log(string.format("money style: before '%s', separator '%s', after '%s'", s.before, s.sep, s.after))
    return s
end

-- 1234 -> "$1,234" or "1.234 $"
function M.money(n: number): string
    local s = style()
    local digits = tostring(math.floor(math.abs(n) + 0.5))
    local grouped = string.reverse((string.gsub(string.reverse(digits), "(%d%d%d)", "%1" .. string.reverse(s.sep))))
    if string.sub(grouped, 1, #s.sep) == s.sep then
        grouped = string.sub(grouped, #s.sep + 1)
    end
    return (if n < 0 then "-" else "") .. s.before .. grouped .. s.after
end

function M.income(fare: number, tip: number, cash: boolean?): string
    local amount = M.money(fare)
    if tip > 0 then
        amount ..= string.format(" + %s %s", M.money(tip), M.get(M.TIP))
    end
    local template = M.get(if cash then M.INCOME_CASH else M.INCOME)
    local at = string.find(template, "~1$~", 1, true)
    if at == nil then
        return "+ " .. amount
    end
    return string.sub(template, 1, at - 1) .. amount .. string.sub(template, at + 4)
end

-- "31 km" in the game's unit; whole numbers, so no decimal separator to translate.
function M.distance(meters: number): string
    local ok, metric = call("MISC::SHOULD_USE_METRIC_MEASUREMENTS", "->b")
    local miles = ok and metric == false
    local n = if miles then meters / 1609.344 else meters / 1000
    return string.format("%d %s", math.floor(n + 0.5), if miles then "mi" else "km")
end

type Point = { x: number, y: number, z: number }
type Where = { x: number, y: number, z: number, area: number?, label: number? }

-- VISE's Luau has no utf8 library: ASCII by string.upper, Latin-1 letters (two bytes, C3 A0..BE) by hand.
function M.capitals(words: string): string
    return (string.gsub(string.upper(words), "\xC3([\xA0-\xBE])", function(c: string): string
        return if c == "\xB7" then "\xC3" .. c else "\xC3" .. string.char(string.byte(c) - 0x20)
    end))
end

-- The area label of a drop point (0 for none).
function M.area_label(p: Where): number
    local area = p.area or Drops.area_at(p)
    return if area ~= 0 then Drops.area_label(area) else 0
end

-- A place by its name label, a house (or a place without one) by its area, even the player's own; nil when neither
-- has words.
local function name_of(p: Where): string?
    local name = if (p.label or 0) ~= 0 then M.words_of(p.label :: number) else nil
    if name ~= nil then
        return name
    end
    local area = p.area or Drops.area_at(p)
    return if area ~= 0 then M.words_of(Drops.area_label(area)) else nil
end

-- "3.4 km" in the game's unit, one decimal.
local function length(meters: number): string
    local ok, metric = call("MISC::SHOULD_USE_METRIC_MEASUREMENTS", "->b")
    if ok and metric == false then
        return string.format("%.1f mi", meters / 1609.344)
    end
    return string.format("%.1f km", meters / 1000)
end

-- A ride offer on one line, the way it runs: "<pickup> 0.6 km → <destination> 3.4 km", the pickup in the mission
-- pink and the destination in purple, as their marks on the map (the game's own colour tokens). A point without words
-- (a label not loaded) goes by the game's word for it ("Pick-Up", "Destination").
function M.offer(pickup: Where, pickup_m: number?, dest: Where, ride_m: number): string
    local from = "~o~" .. (name_of(pickup) or M.get(M.PICKUP_WORD)) .. "~s~"
    if pickup_m ~= nil then
        from ..= " " .. length(pickup_m :: number)
    end
    return from .. " → ~COLOR_PURPLE~" .. (name_of(dest) or M.get(M.DESTINATION_WORD)) .. "~s~ " .. length(ride_m)
end

-- Where to drive: a place by its name label; a house (or a place without one) by its area when that is not the one
-- the player is in, else "the location" (the area tells whether it is near without a look at the map).
function M.go_to(p: Where, here: Point?): string
    local name = if (p.label or 0) ~= 0 then M.words_of(p.label :: number) else nil
    if name ~= nil then
        return M.fill(M.GO_TO, name)
    end
    local area = p.area or Drops.area_at(p)
    local mine = if here ~= nil then Drops.area_at(here :: Point) else 0
    if area ~= 0 and area ~= mine then
        local words = M.words_of(Drops.area_label(area))
        if words ~= nil then
            return M.fill(M.GO_TO, words)
        end
    end
    return M.get(M.GO_TO_LOCATION)
end

return M
