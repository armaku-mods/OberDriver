--!strict
-- Ober's words from the game's own text labels, in the game's language; English stands in without
-- VISE::_GET_TEXT_LABEL.

local U = require("ober_util")
local Drops = require("ober_drops")
local call, log = U.call, U.log

local M = {}

M.TITLE = "Ober Driver"

export type Label = { hash: number, en: string }

M.GO_TO = { hash = 0x5450C31F, en = "Go to ~o~~1~~s~" } :: Label
M.GO_TO_LOCATION = { hash = 0x2446B0AD, en = "Go to the ~o~location~s~" } :: Label
-- The way to a stop of a ride with several; the game has no third.
M.TO_STOPS = { { hash = 0xF6E5239D, en = "Go to ~o~location one~s~" }, { hash = 0x2FD9A0A7, en = "Go to ~o~location two~s~" } } :: { Label }
M.STOP_VEHICLE = { hash = 0x8429311E, en = "Stop the vehicle" } :: Label
M.GET_BACK_IN = { hash = 0x944AD1B2, en = "Get back in the ~o~vehicle~s~" } :: Label
M.GET_IN = { hash = 0x4DBE8471, en = "Get in a vehicle" } :: Label
M.DRIVER_SEAT = { hash = 0x2137B4D3, en = "Get in the driver seat" } :: Label
M.UNAVAILABLE_NOW = { hash = 0x2D036D5F, en = "Currently unavailable" } :: Label
M.NO_SEATS = { hash = 0x1B941C41, en = "Find a vehicle with enough seats" } :: Label
M.TRIP_COMPLETE = { hash = 0xA9A28838, en = "Trip complete" } :: Label
M.TRIP_CANCELED = { hash = 0xAADCC404, en = "Trip canceled" } :: Label
M.AVAILABLE = { hash = 0x288B5BB3, en = "Available" } :: Label
M.FAILED = { hash = 0x8E5FACA9, en = "Failed" } :: Label
M.SIGNED_OUT = { hash = 0xF63E6AFE, en = "Signed Out" } :: Label
M.STATUS = { hash = 0x58BD1579, en = "Status" } :: Label
M.START = { hash = 0xE5DE51EA, en = "Start" } :: Label
M.BEGIN = { hash = 0x567063BB, en = "Begin" } :: Label
M.QUIT = { hash = 0x02B018E2, en = "Quit" } :: Label
M.JOBS_DONE = { hash = 0x48C346A9, en = "Jobs Completed" } :: Label
M.COMPLETED = { hash = 0x0A4C5BC0, en = "Completed" } :: Label
M.EARNINGS = { hash = 0x2C965A4F, en = "Earnings" } :: Label
M.TODAY = { hash = 0xD342A479, en = "Today" } :: Label
M.OVERVIEW = { hash = 0x3A38040B, en = "Overview" } :: Label
M.DISTANCE_TRAVELED = { hash = 0x6E2DB55E, en = "Distance Traveled" } :: Label
M.DISTANCE = { hash = 0x469FD60A, en = "Distance" } :: Label
M.SPEED = { hash = 0x0968799F, en = "Speed" } :: Label
M.MOST_VISITED = { hash = 0x31BAD337, en = "Most Visited Locations" } :: Label
M.TIP = { hash = 0x0C038BB2, en = "TIP" } :: Label
M.DESTINATION_WORD = { hash = 0xDCA49336, en = "Destination" } :: Label
M.PICKUP_WORD = { hash = 0xD6E57F1D, en = "Pick-Up" } :: Label
M.SEARCH = { hash = 0x4C6800C2, en = "SEARCH" } :: Label
M.CUSTOMER = { hash = 0x5BBBAF27, en = "Customer" } :: Label
M.TIME = { hash = 0x52A8621D, en = "Time: ~1~" } :: Label
M.TOO_LATE = { hash = 0x696A7B00, en = "Too late" } :: Label
M.LOSE_COPS = { hash = 0x086B47C2, en = "Lose the cops" } :: Label
M.COPS_SENT = { hash = 0xA25C5A9F, en = "Cops Responding" } :: Label

local KINDS = { [0x61D03EFE] = 0x48B01986 } :: { [number]: number }

local SIZE = 256
local out = buffer.create(SIZE)
local native_ok = true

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

local VEHICLE = { M.GET_BACK_IN, { hash = 0x23F097B2, en = "Acquire the ~o~vehicle~s~" }, { hash = 0x38F40C80, en = "Get back in the ~o~car~s~" } } :: { Label }
local POLICE = { { hash = 0x47C7132C, en = "Cops" }, { hash = 0x6D7920F8, en = "Police" } } :: { Label }

local function stands(words: string, noun: string): (number?, number?)
    for _, n in { noun, (string.gsub(noun, "%.$", "")), string.lower(string.sub(noun, 1, 1)) .. string.sub(noun, 2) } do
        local from, to = string.find(words, n, 1, true)
        if from ~= nil then
            return from, to
        end
    end
    return nil, nil
end

local LETTER, IN_WORD, WIDE = "[%a\194-\244][\128-\191]*", "[%w\128-\255]", "[\227-\237][\128-\191][\128-\191]"
local function begins(words: string, noun: string): (number?, number?)
    local five, wide = string.match(noun, "^" .. string.rep(LETTER, 5)), string.match(noun, "^" .. WIDE)
    local from, to = nil, nil
    if five ~= nil then
        from, to = string.find(string.lower(words), "%f" .. IN_WORD .. string.lower(five) .. IN_WORD .. "*")
    elseif wide ~= nil then
        from, to = string.find(words, wide .. string.rep(WIDE, #noun // 3 - 1))
    end
    return from, to
end

local kept = {} :: { [number]: { words: string, marked: string } }
local function accent(words: string, l: Label, nouns: { Label }): string
    local k = kept[l.hash]
    if k ~= nil and k.words == words then
        return k.marked
    end
    local english, list = M.words_of(l.hash) == nil, {} :: { string }
    for _, n in nouns do
        local text = if english then n.en else M.words_of(n.hash) or ""
        local noun = if nouns == POLICE then text else string.match(text, "~o~(.-)~s~") or ""
        for _, w in { noun, string.match(noun, "%S+$") or "" } do
            if w ~= "" then
                table.insert(list, w)
            end
        end
    end
    for _, find in if nouns == POLICE then { stands, begins } else { stands } do
        for _, noun in list do
            local from, to = find(words, noun)
            if from ~= nil and to ~= nil then
                local marked = string.sub(words, 1, from - 1) .. "~o~" .. string.sub(words, from, to) .. "~s~" .. string.sub(words, to + 1)
                kept[l.hash] = { words = words, marked = marked }
                return marked
            end
        end
    end
    return words
end

function M.marked(l: Label): string
    return accent(M.get(l), l, if l == M.LOSE_COPS then POLICE else VEHICLE)
end

function M.cops_sent(): string
    local words = string.gsub(M.get(M.COPS_SENT), "^~[%w_]+~", "")
    while string.sub(words, 1, 1) == " " or string.sub(words, 1, 2) == "\u{A0}" do
        words = string.sub(words, if string.sub(words, 1, 1) == " " then 2 else 3)
    end
    words = if words == "Cops Responding" then "Cops responding" else words
    return accent(words, M.COPS_SENT, POLICE)
end

function M.ride_failed(): string
    return string.format("%s: ~o~%s~s~", M.get(M.SIGNED_OUT), M.get(M.FAILED))
end

-- The game's "Start" means an engine start in some languages; its "Begin" is right in all.
function M.start(): string
    local words = M.get(M.START)
    return if words == "Start" then words else M.get(M.BEGIN)
end

local CJK = { ["开始"] = "sc", ["開始"] = "tc", ["始める"] = "ja", ["시작"] = "ko" } :: { [string]: string }
function M.cjk(): string?
    return CJK[M.get(M.BEGIN)]
end

function M.fill(l: Label, arg: string): string
    local template = M.get(l)
    local at = string.find(template, "~1~", 1, true)
    if at == nil then
        return template
    end
    return string.sub(template, 1, at - 1) .. arg .. string.sub(template, at + 3)
end

M.INCOME = { hash = 0x82494029, en = "+ ~1$~ ~BLIP_STYLE_CASH_TYPE_PAY_APP~" } :: Label
M.INCOME_CASH = { hash = 0x8E8D721E, en = "+ ~1$~ ~BLIP_STYLE_CASH_TYPE_POCKET~" } :: Label

-- How the game writes money in the player's language, read off a payment mail: sign before or after,
-- the thousands separator.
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
        local pre, sep, post = string.match(words, "(%$?)5([^%d]*)000([\xC2\xA0\xE2\x80\xAF%s]*%$?)")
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

function M.money(n: number): string
    local s = style()
    local digits = tostring(math.floor(math.abs(n) + 0.5))
    local grouped = string.reverse((string.gsub(string.reverse(digits), "(%d%d%d)", "%1" .. string.reverse(s.sep))))
    if string.sub(grouped, 1, #s.sep) == s.sep then
        grouped = string.sub(grouped, #s.sep + 1)
    end
    return (if n < 0 then "-" else "") .. s.before .. grouped .. s.after
end

local TIP_10 = 0xCFA4F710
local function tip_word(): string
    local word = M.get(M.TIP)
    if word == "TIP" or word == "팁" then
        return word
    end
    local words = M.words_of(TIP_10)
    local cut = if words ~= nil then string.match(string.gsub(words, "\xEF\xBC\x88", "("), "^(.-)%s*%(") else nil
    return if cut ~= nil and cut ~= "" then cut else word
end

function M.income(fare: number, tip: number, cash: boolean?): string
    local amount = M.money(fare)
    if tip > 0 then
        amount ..= string.format(" + %s %s", M.money(tip), tip_word())
    end
    local template = M.get(if cash then M.INCOME_CASH else M.INCOME)
    local at = string.find(template, "~1$~", 1, true)
    if at == nil then
        return "+ " .. amount
    end
    return string.sub(template, 1, at - 1) .. amount .. string.sub(template, at + 4)
end

function M.distance(meters: number): string
    local ok, metric = call("MISC::SHOULD_USE_METRIC_MEASUREMENTS", "->b")
    local miles = ok and metric == false
    local n = if miles then meters / 1609.344 else meters / 1000
    return string.format("%d %s", math.floor(n + 0.5), if miles then "mi" else "km")
end

-- A label as an average, by its sign: the game has no word for it.
function M.average(l: Label): string
    return "Ø " .. M.get(l)
end

-- "47 km/h" in the game's unit, "-" for none.
function M.speed(mps: number?): string
    if mps == nil then
        return "-"
    end
    local ok, metric = call("MISC::SHOULD_USE_METRIC_MEASUREMENTS", "->b")
    local miles = ok and metric == false
    return string.format("%d %s", math.floor(mps * (if miles then 2.236936 else 3.6) + 0.5), if miles then "mph" else "km/h")
end

type Point = { x: number, y: number, z: number }
type Where = { x: number, y: number, z: number, area: number?, label: number?, long: number? }

-- VISE's Luau has no utf8 library: ASCII by string.upper, Latin-1 letters (two bytes, C3 A0..BE) by hand.
function M.capitals(words: string): string
    return (string.gsub(string.upper(words), "\xC3([\xA0-\xBE])", function(c: string): string
        return if c == "\xB7" then "\xC3" .. c else "\xC3" .. string.char(string.byte(c) - 0x20)
    end))
end

local function capitalized(words: string): string
    local first = string.match(words, "^[%z\1-\127\194-\244][\128-\191]*") or ""
    return first .. (string.gsub(string.lower(string.sub(words, #first + 1)), "\xC3([\x80-\x9E])", function(c: string): string
        return if c == "\x97" then "\xC3" .. c else "\xC3" .. string.char(string.byte(c) + 0x20)
    end))
end

-- The game has no such words (its ride app looks for drivers), but both halves of them.
function M.searching(): string
    return string.format("%s: ~o~%s~s~ \u{2026}", capitalized(M.get(M.SEARCH)), M.get(M.CUSTOMER))
end

function M.area_label(p: Where): number
    local area = p.area or Drops.area_at(p)
    return if area ~= 0 then Drops.area_label(area) else 0
end

local function with_kind(name: string, label: number?): string
    local kind = KINDS[label or 0]
    local words = if kind ~= nil then M.words_of(kind) else nil
    return if words ~= nil then string.format("%s (%s)", name, words) else name
end

local function place_name(p: Where): string?
    local name = if (p.label or 0) ~= 0 then M.words_of(p.label :: number) else nil
    return if name ~= nil then with_kind(name, p.label) else nil
end

local function name_of(p: Where): string?
    local name = place_name(p)
    if name ~= nil then
        return name
    end
    local area = p.area or Drops.area_at(p)
    return if area ~= 0 then M.words_of(Drops.area_label(area)) else nil
end

local function length(meters: number): string
    local ok, metric = call("MISC::SHOULD_USE_METRIC_MEASUREMENTS", "->b")
    if ok and metric == false then
        return string.format("%.1f mi", meters / 1609.344)
    end
    return string.format("%.1f km", meters / 1000)
end

local function behind(people: number, limit: number?): string
    return string.format(" (~o~%d~s~%s)", people, if limit ~= nil then " · ~o~" .. M.clock(limit :: number) .. "~s~" else "")
end

function M.no_seats(people: number): string
    return M.marked(M.NO_SEATS) .. behind(people)
end

-- A ride offer on one line, the way it runs, pickup and destination in the colours of their marks on the map. A point
-- without words (a label not loaded) goes by the game's word for it.
function M.offer(pickup: Where, pickup_m: number?, dest: Where, ride_m: number, people: number, limit: number?): string
    local from = "~o~" .. (name_of(pickup) or M.get(M.PICKUP_WORD)) .. "~s~"
    if pickup_m ~= nil then
        from ..= " " .. length(pickup_m :: number)
    end
    return (if limit ~= nil then "~BLIP_CLOCK~ " else "~BLIP_AMBIENT_TOGETHER~ ") .. from .. " → ~COLOR_PURPLE~"
        .. (name_of(dest) or M.get(M.DESTINATION_WORD)) .. "~s~ " .. length(ride_m) .. behind(people, limit)
end

function M.offer_getaway(pickup: Where, pickup_m: number, people: number): string
    return string.format("~BLIP_AMBIENT_CASH~ ~o~%s~s~ %s", name_of(pickup) or M.get(M.PICKUP_WORD), length(pickup_m)) .. behind(people)
end

local HIDEOUT, CHASE_TEXTS, LOAD_LIMIT = 0x2ABBDC40, 0x4E808B50, 5
local hideout: string? = nil
local asked_at: number? = nil

function M.hideout(): string?
    return hideout
end

function M.ask_hideout()
    hideout = M.words_of(HIDEOUT)
    if hideout ~= nil or asked_at ~= nil or not native_ok then
        return
    end
    local ok, there = call("HUD::TEXT_BLOCK_IS_LOADED", "u32->b", CHASE_TEXTS)
    if ok and not there then
        asked_at = U.clock
        call("HUD::TEXT_BLOCK_REQUEST", "u32->b", CHASE_TEXTS)
    end
end

function M.give_back()
    if asked_at ~= nil then
        asked_at = nil
        call("HUD::TEXT_BLOCK_DELETE", "u32->", CHASE_TEXTS)
    end
end

function M.tick()
    if asked_at == nil then
        return
    end
    hideout = M.words_of(HIDEOUT)
    local t = U.clock - (asked_at :: number)
    if hideout ~= nil or t > LOAD_LIMIT then
        log(string.format("the words for the house: %s, after %.1f s", hideout or "not to be had", t))
        M.give_back()
    end
end

-- Seconds as "4:05".
function M.clock(seconds: number): string
    local s = math.max(0, math.ceil(seconds))
    return string.format("%d:%02d", s // 60, s % 60)
end

-- The game's "Time: ~1~", its word in the mission's pink.
function M.time_left(seconds: number): string
    local template = M.get(M.TIME)
    local at = string.find(template, "~1~", 1, true)
    if at == nil then
        return template .. " " .. M.clock(seconds)
    end
    return "~o~" .. string.sub(template, 1, at - 1) .. "~s~" .. M.clock(seconds) .. string.sub(template, at + 3)
end

local function without(words: string, area: string): (string?, string)
    local n = #words - #area
    if n < 1 or string.sub(words, -#area) ~= area then
        return nil, ""
    end
    local head = string.sub(words, 1, n)
    local cut = string.gsub(head, "[%s,%-]+$", "")
    for _, dash in { "\xE2\x80\x93", "\xE2\x80\x94" } do
        if string.sub(cut, -3) == dash then
            cut = string.gsub(string.sub(cut, 1, -4), "%s+$", "")
        end
    end
    if cut == "" or cut == head then
        return nil, ""
    end
    return cut, string.sub(head, #cut + 1)
end

local JOINT_SAMPLE, JOINT_AREA = 0xBC291D78, 0x1648C4D5
local joint: string? = nil
local function joined(name: string, area: string): string
    if joint == nil then
        local words, region = M.words_of(JOINT_SAMPLE), M.words_of(JOINT_AREA)
        local cut, between = nil, ""
        if words ~= nil and region ~= nil then
            cut, between = without(words, region)
        end
        joint = if cut ~= nil then between else " - "
    end
    return name .. (joint :: string) .. area
end

function M.ride_to(p: Where, here: Point?, stop: number?): string
    local short = if (p.label or 0) ~= 0 then M.words_of(p.label :: number) else nil
    if short == nil then
        return M.go_to(p, here, stop)
    end
    local name = short :: string
    local area = p.area or Drops.area_at(p)
    local region = if area ~= 0 then M.words_of(Drops.area_label(area)) else nil
    local long = if (p.long or 0) ~= 0 then M.words_of(p.long :: number) else nil
    if long ~= nil then
        local bare = if region ~= nil then without(long :: string, region :: string) else nil
        local longer = bare or long :: string
        if #longer > #name then
            name = longer
        end
    end
    name = with_kind(name, p.label)
    local there = here ~= nil and Drops.area_at(here :: Point) == area
    -- "Abismo-Key-Nationalpark" says where it is.
    local told = region ~= nil and string.find(string.gsub(name, "-", " "), region :: string, 1, true) ~= nil
    if region ~= nil and not there and not told then
        name = joined(name, region :: string)
    end
    return M.fill(M.GO_TO, name)
end

function M.go_to(p: Where, here: Point?, stop: number?): string
    local name = place_name(p)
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
    return M.get(if stop ~= nil then M.TO_STOPS[stop] or M.GO_TO_LOCATION else M.GO_TO_LOCATION)
end

return M
