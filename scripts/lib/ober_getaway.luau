--!strict
-- A getaway ride: two robbers picked up at a shop, brought to a house once the police are lost. ober_ride hands the
-- ride over whole (`M.step`); what the two do after it, `M.tick` looks after.

local H = require("vise_helpers")
local U = require("ober_util")
local Peds = require("ober_peds")
local Cabs = require("ober_cabs")
local Board = require("ober_board")
local Walk = require("ober_walk")
local Donor = require("ober_donor")
local Covered = require("ober_covered")
local Person = require("ober_person")
local Fare = require("ober_fare")
local Group = require("ober_group")
local Pick = require("ober_pick")
local Pay = require("ober_pay")
local Marks = require("ober_marks")
local Line = require("ober_line")
local Text = require("ober_text")
local Voice = require("ober_voice")
local Mind = require("ober_mind")
local Stats = require("ober_stats")
local Doors = require("ober_doors")
local Seat = require("ober_seat")
local call, yes, log, distance, position, speed, exists = U.call, U.yes, U.log, U.distance, U.position, U.speed, U.exists

local M = {}

type Point = { x: number, y: number, z: number }
type One = { n: number, ped: string, group: number, seat: number, how: string?, told: number, mark: Point?, moved_at: number, tries: number,
    sat: boolean, dead: boolean, low: number, given: boolean, falls: number, caught: number, place: Point, indoors: boolean, sent: number?,
    out: boolean, out_at: number, straight: string?, goal: Point?, there: boolean?, looks_at: number, off: number, held: boolean, loads: boolean, shoots: boolean,
    follows: boolean, back: string?, back_at: number?, member: boolean, asks_at: number, puts: number, alone: boolean,
    stays: number, far: number, lost: boolean, steady: boolean, still: boolean?, wants: number? }
type Make = { phase: string, t: number, wait: number, model: string?, source: string?, before: { [string]: boolean }, used: { [string]: boolean },
    place: Point?, n: number, clothes: Covered.Clothes?, early: boolean? }
type Fitting = { n: number, ped: string, place: Point, group: number, clothes: Covered.Clothes, held: boolean }
export type Crew = { cab: string, pickup: Pick.Place, starts: { Point }, heading: number, phase: string, since: number, people: { One }, make: Make,
    clothes: { [number]: Covered.Clothes }, asked: { [number]: boolean }, fitting: { Fitting },
    arrived: number?, events: { number }, wanted_at: number?, gone_at: number?, top: number, noticed: boolean, by_hand: boolean,
    nearest: number, look_at: number, shooting: boolean, up: number, dragged_at: number, dragged: boolean, choice: Pick.Choice?, try: number,
    searches: number, retry_at: number, found: Pick.Place?, found_m: number, dest: Pick.Place?, route_m: number, driven: number, aboard: number,
    planned: boolean?, said_at: number, loose: boolean?, room: number?, ready: boolean?,
    indoors: boolean?, storm: number?, lead: number, stood: number, doors_at: number, doors: { [string]: boolean }, opened: { [string]: number }, gone: boolean?,
    early: number, worn: { [string]: boolean }, suspect: string?, alarm_at: number?, scene: number?, sphere: number, no_sphere: boolean?, let_go: number?, car_seen: boolean?, police_at: number?, sent_said: boolean?, way: { { t: number, d: number } }, fight_at: number, call_said: string?, scan_at: number, chased: boolean, leg_until: number, again: boolean?, both: { string }, back_by: number, paid: boolean?, quit: boolean?, failed: boolean?,
    foot: boolean, foot_at: number, cars: { string } }

M.SHARE = 1 / 6
function M.draws(): boolean
    return math.random() < M.SHARE
end

local HOLD_AT, MADE_AT, ROOM_BY, ARRIVED, NEAR = 230, 200, 110, 40, 40
local TO_THRESHOLD, RUNS, LEAD_MIN, LEAD_MAX, BRAKES = 1.8, 4.5, 3.0, 6.0, 16
local STANDS_FOR, STANDS_AT, BEHIND = 1.0, 12, 0.4
local CLOTHES_AT = 500
local MADE_OUTSIDE = 150
local OUT_BY, NO_WAY, LEANS, SHUT, DOORS_FROM, DOOR_RANGE = 4.0, 0.8, 1.0, 0.2, 100, 3.2
local HIP, OFF_FLOOR = 1.0, 0.8
local IN_DOORWAY, IN_LINE = 0.7, 0.4
local OFF_SEAT = 0.5
local COMES = 3.0
local NOBODY_COMES = 30
local WAITS = 300
local SPHERE, MADE_IN, MADE_OFF, DRIVES, AHEAD = 1000, 2, 300, 16, 2
local NO_NEARER = 175
local SPAN, ON_TOP, SLOWEST, FASTEST = 1, 3, 5, 60
local POLICE_HERE, CAR_LOOKS = 60, 0.25
local EARLY_TRIES, LOADS_AT, FLOOR_OFF = 2, 440, 0.6
local MAKE_GAP, FIND_LIMIT, RETRY = 0.5, 5, 2
local SOURCE_RANGE, BESIDE = 120, 1.2
local PACE, STUCK, FARTHER, TRIES = 2.0, 3.0, 1.0, 2
local LOOKS, SHIFTED, ROUND_FROM = 0.2, 1.5, 5.0
local OFF_CAB, CORNER = 2.5, 3.0
local PASSED = 20
local BOARD_LIMIT, LOST_AT = 60, 150
local ALONG, STAYS_FOR, NEARER = 30, 10, 1
local FIGHTS_WITHIN, TOLD_OFF_EVERY, BACK_PACE = 10, 2, 3.0
local FALLS, FALLS_FOR = 9.0, 0.5
local NOBODY = string.rep("\0", 16)
local COMES_OUT = 129

local STARS, ALARM_STARS = 2, 2
local REPORT_AFTER, REPORT_LIMIT, SPOT_LIMIT, GONE_FOR, NO_STARS = 0.5, 5, 45, 2, 12
local CRIME, LAW, AGGRESSIVE = 0xA3BEDE4C, 0x11CA4541, 0xC91D8B07
local POLICE_NEAR, SHOOTS_AT, FOUND_AT = 120, 50, 60
local PISTOL = 0x5875B5DC -- vise-validate: item-hash
local ALLY, COP, PLAYER = 0xA448EF1C, 0xA49E591C, 0x6F0783F5
local CREW_NAME = 0x393CF946
local LIKE, HATE = 2, 5
local LEAVES_CAR, DRIVE_BYS, STANDS = 75, 61, 43
local NO_PANIC = 69
local COMPANION, FIGHTS_THREATS = 0x8B214D16, 2
local THANKS = 0x697B520F
local PUT_AWAY = 0x8F86DE4F

local CUT = 400
local ARRIVE_RANGE, STOPPED, PLAN_AHEAD = 9, 1.0, 20
local RETRY_WAIT, PAID_SECONDS = 3, 7
local SEARCHES, SEEK_FOR = 6, 12
local LEG_SECONDS = 7
local OUT_LIMIT, TOLD_AGAIN, ROLLS = 10, 3, 2.0
local THANKS_FOR = 3.0
local GETS_UP = 0.15
local SITS_AGAIN = 3
local BAIL_LIMIT, DRAGGED_FOR = 8.0, 4.0
local DOWN_AT, DOWN_FOR = 49, 1.0
local EVERY, SAID_EVERY = 1, 3

local loose: { Crew } = {}
local heat: Crew? = nil
local strays: { Make } = {}
local crew_group: number? = nil
local made_group: string? = nil
local holding: Crew? = nil

local function number_of(name: string, sig: string, ...: any): number
    local ok, v = call(name, sig, ...)
    return if ok and type(v) == "number" then v else -1
end

local function set_phase(c: Crew, name: string)
    c.phase, c.since = name, U.clock
end

local function delete(ped: string)
    if exists(ped) then
        call("ENTITY::DELETE_ENTITY", "buf->", U.handle_buffer(ped))
    end
end

local function dead(p: One): boolean
    return not exists(p.ped) or yes("PED::IS_PED_DEAD_OR_DYING", "h,b->b", p.ped, true)
end

local function living(c: Crew): { One }
    local out: { One } = {}
    for _, p in c.people do
        if not p.dead and not dead(p) then
            table.insert(out, p)
        end
    end
    return out
end

local function in_cab(c: Crew, ped: string): boolean
    return yes("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", ped, c.cab, false, false, false)
end

local function sits(c: Crew, ped: string): boolean
    return yes("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", ped, c.cab) or in_cab(c, ped) and Cabs.is_bike(c.cab)
end

local function in_group(ped: string, hash: number)
    call("PED::SET_PED_RELATIONSHIP_GROUP_HASH", "h,u32->", ped, hash)
end

local function attribute(ped: string, id: number, on: boolean)
    call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", ped, id, on)
end

local function deaf(ped: string, on: boolean)
    call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, on)
end

local function stop(ped: string)
    call("TASK::CLEAR_PED_TASKS", "h,b->", ped, false)
end

local function draw(ped: string)
    call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", ped, PISTOL, true, 0, false, false, 4)
end

local function crew(): number
    if crew_group == nil then
        local out = buffer.create(16)
        call("PED::ADD_RELATIONSHIP_GROUP", "u32,buf->b", CREW_NAME, out)
        local g = buffer.readu32(out, 0)
        g = if g ~= 0 then g else CREW_NAME
        crew_group = g
        for _, r in { { LIKE, g, g }, { LIKE, g, PLAYER }, { LIKE, PLAYER, g }, { LIKE, g, ALLY }, { LIKE, ALLY, g }, { HATE, g, COP }, { HATE, COP, g } } do
            call("PED::SET_RELATIONSHIP_BETWEEN_GROUPS", "i32,u32,u32->", r[1], r[2], r[3])
        end
    end
    return crew_group :: number
end

local function unhurt(ped: string, on: boolean)
    call("ENTITY::SET_ENTITY_INVINCIBLE", "h,b->", ped, on)
end

local function drivers_group(player: string?): string?
    if player == nil then
        return nil
    end
    local ok, own = call("PED::GET_PED_GROUP_INDEX", "h->h", player)
    return if ok and type(own) == "string" and own ~= NOBODY and yes("PED::DOES_GROUP_EXIST", "h->b", own) then own else nil
end

local function group_for(p: One, player: string?): string?
    local own = drivers_group(player)
    if own ~= nil or player == nil or U.clock < p.asks_at then
        return own
    end
    local ok, made = call("PED::CREATE_GROUP", "i32->h", 2)
    if ok and type(made) == "string" and made ~= NOBODY then
        call("PED::SET_PED_AS_GROUP_LEADER", "h,h,b->", player, made, true)
        made_group = made
        log("the driver had no group: one is made")
        return made
    end
    p.asks_at = U.clock + EVERY
    if not p.alone then
        p.alone = true
        log(string.format("the driver has no group: robber %d cannot go along", p.n))
    end
    return nil
end

local function give_group()
    if made_group ~= nil and yes("PED::DOES_GROUP_EXIST", "h->b", made_group) then
        call("PED::REMOVE_GROUP", "h->", made_group)
    end
    made_group = nil
end

local function own_seat(c: Crew, p: One)
    local other = -1
    for _, o in c.people do
        other = if o ~= p and not o.dead then o.seat else other
    end
    if p.seat < 0 or p.seat == other then
        p.seat = if other == 0 then 1 else 0
    end
end

local function enter_group(c: Crew, p: One, own: string?)
    if own ~= nil and not p.member then
        p.member, p.asks_at = true, U.clock + EVERY
        call("PED::SET_GROUP_SEPARATION_RANGE", "h,f32->", own, LOST_AT)
        call("PED::SET_PED_AS_GROUP_MEMBER", "h,h->", p.ped, own)
        own_seat(c, p)
    end
end

local function leave_group(p: One)
    if p.member then
        p.member = false
        if exists(p.ped) then
            if p.back ~= nil then
                deaf(p.ped, false)
            end
            call("PED::REMOVE_PED_FROM_GROUP", "h->", p.ped)
        end
        p.back = nil
    end
end

local function stand_fast(p: One, on: boolean)
    if p.steady == on then
        return
    end
    p.steady = on
    if not exists(p.ped) then
        return
    elseif on then
        call("EVENT::SET_DECISION_MAKER", "h,u32->", p.ped, COMPANION)
    else
        call("EVENT::SET_DECISION_MAKER_TO_DEFAULT", "h->", p.ped)
    end
    call("PED::SET_PED_FLEE_ATTRIBUTES", "h,i32,b->", p.ped, FIGHTS_THREATS, on)
end

local function give_back(p: One)
    if not p.given then
        p.given = true
        leave_group(p)
        stand_fast(p, false)
        if p.sent == nil and exists(p.ped) then
            unhurt(p.ped, false)
        end
        Fare.lost(p.ped)
    end
end

local function ordinary(p: One)
    leave_group(p)
    stand_fast(p, false)
    if p.sent == nil then
        unhurt(p.ped, false)
    end
    attribute(p.ped, DRIVE_BYS, false)
    attribute(p.ped, STANDS, false)
    if not p.shoots then
        deaf(p.ped, true)
    end
    for class = 1, 3 do
        call("WEAPON::_REMOVE_ALL_PED_WEAPONS_OF_CATEGORY", "h,i32,u32->", p.ped, class, PUT_AWAY)
    end
    Covered.uncover(p.ped)
end

function M.fits(cab: string, now: boolean?): boolean
    return not Cabs.is_bike(cab) and #(if now then Cabs.free_seats(cab, nil) else Cabs.fare_seats(cab)) >= 2
end

function M.seats(c: Crew): boolean
    if c.phase == "come" then
        return M.fits(c.cab, true)
    end
    local out = 0
    for _, p in living(c) do
        out += if in_cab(c, p.ped) then 0 else 1
    end
    return #Cabs.free_seats(c.cab, nil) >= out
end

function M.people(c: Crew): number
    return if c.phase == "come" then 2 else #living(c)
end

function M.with_driver(c: Crew): boolean
    return c.phase == "flight" or c.phase == "in" and c.foot_at > 0
end

function M.change(c: Crew, cab: string)
    table.insert(c.cars, c.cab)
    c.cab = cab
end

function M.new(cab: string, pickup: Pick.Place): Crew
    local door = pickup.front
    local out: Point = pickup
    if door ~= nil then
        local d = distance(door, pickup)
        out = door.outside or { x = door.x + (pickup.x - door.x) / math.max(d, 1) * 1.5, y = door.y + (pickup.y - door.y) / math.max(d, 1) * 1.5,
            z = door.z }
    end
    Text.ask_hideout()
    Pick.shop_done(pickup)
    local dx, dy = pickup.x - out.x, pickup.y - out.y
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.5 then
        dx, dy, len = 0, 1, 1
    end
    local to_kerb = distance(if pickup.inside ~= nil then pickup.inside.door else out, pickup.wait or pickup)
    return { cab = cab, pickup = pickup, starts = { out, { x = out.x - dy / len * BESIDE, y = out.y + dx / len * BESIDE, z = out.z } },
        heading = math.deg(math.atan2(-dx, dy)) % 360, phase = "come", since = U.clock, people = {},
        make = { phase = "ask", t = 0, wait = 0, before = {}, used = {}, n = 0 }, clothes = {}, asked = {}, fitting = {}, events = {}, top = 0, noticed = false, by_hand = false,
        nearest = math.huge, look_at = 0, shooting = false, up = 0, dragged_at = -math.huge, dragged = false, try = 1, searches = 0, retry_at = 0,
        found_m = 0, route_m = 0, driven = 0, aboard = 0, said_at = 0, lead = math.clamp(TO_THRESHOLD + to_kerb / RUNS - 0.5, LEAD_MIN, LEAD_MAX),
        stood = 0, doors_at = 0, doors = {}, opened = {}, early = 0, worn = {}, sphere = -1, way = {}, fight_at = 0, scan_at = 0, chased = false, leg_until = 0,
        both = {}, back_by = 0, foot = false, foot_at = 0, cars = {} }
end

function M.leg(c: Crew, now: boolean?)
    local here = position(c.cab)
    if c.phase == "come" then
        Line.leg(Text.go_to(c.pickup, here))
    elseif c.phase == "flight" and now and c.dest ~= nil then
        Line.leg(Text.hideout() or Text.ride_to(c.dest :: Pick.Place, here))
    elseif c.phase == "flight" then
        c.again = true
    end
end

local function source_of(c: Crew, at: Point, used: { [string]: boolean }): string?
    local here = position(c.cab) or at
    return Peds.passer_by(at.x, at.y, at.z, SOURCE_RANGE, nil, used) or Peds.passer_by(here.x, here.y, here.z, SOURCE_RANGE, nil, used) or Donor.get(used)
end

local function make_ours(c: Crew, ped: string, indoors: boolean): number
    local born = number_of("PED::GET_PED_RELATIONSHIP_GROUP_HASH", "h->u32", ped)
    Peds.serve(ped)
    call("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", ped, true, true)
    unhurt(ped, true)
    deaf(ped, true)
    call("PED::SET_PED_CONFIG_FLAG", "h,i32,b->", ped, NO_PANIC, true)
    attribute(ped, LEAVES_CAR, false)
    in_group(ped, crew())
    if not indoors then
        call("ENTITY::PLACE_ENTITY_ON_GROUND_PROPERLY", "h,b->b", ped, false)
    end
    call("TASK::TASK_TURN_PED_TO_FACE_ENTITY", "h,h,i32,f32,f32,f32->", ped, c.cab, -1, -1.0, -1.0, -1.0)
    return born
end

local function hold(ped: string, place: Point)
    call("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", ped, place.x, place.y, place.z + HIP, false, true, true, -1.0)
    call("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", ped, true)
end

local function let_go(p: One)
    if p.held then
        p.held = false
        call("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", p.ped, false)
    end
end

local function take(c: Crew, n: number, ped: string, place: Point, born: number, held: boolean)
    local given = number_of("VISE::_GIVE_ITEM_TO_PED", "h,u32,i32,i32->i32", ped, PISTOL, 1, 2)
    local p: One = { n = n, ped = ped, group = born, seat = -1, told = 0, moved_at = U.clock, tries = 0, sat = false, dead = false,
        low = 0, given = false, falls = 0, caught = 0, place = place, indoors = held or c.indoors == true, out = false, out_at = 0,
        looks_at = 0, off = 0, held = held, loads = false, shoots = false, follows = false, member = false, asks_at = 0, puts = 0, alone = false,
        stays = 0, far = math.huge, lost = false, steady = false }
    table.insert(c.people, p)
    table.insert(c.both, ped)
    log(string.format("robber %d is there, %s: %s, pistol asked for (%d)", p.n, if held then "in the shop from afar" elseif p.indoors then "in the shop" else "before its door", Peds.describe(ped), given))
end

local function born_of(m: Make): string?
    local at = m.place :: Point
    for _, ped in Peds.of_model(at.x, at.y, at.z, 8, m.model :: string) do
        if not m.before[ped] and Peds.ours(ped) then
            return ped
        end
    end
    return nil
end

local function clothes_tick(c: Crew, dt: number, d: number)
    for n = 1, 2 do
        if not c.asked[n] and (d <= CLOTHES_AT or n == 1 and c.early < EARLY_TRIES) then
            local w = Covered.ask(c.worn)
            c.asked[n], c.clothes[n], c.worn[w.model] = true, w, true
        end
        local w = c.clothes[n]
        if w ~= nil then
            Covered.step(w, dt)
            if w.phase == "failed" then
                c.clothes[n] = nil
            end
        end
    end
end

local function early_failed(c: Crew, n: number, why: string)
    c.early += 1
    c.asked[n] = false
    log(string.format("robber %d could not be made from afar: %s (%d)", n, why, c.early))
end

local function fit_tick(c: Crew, dt: number)
    for _, f in table.clone(c.fitting) do
        Covered.step(f.clothes, dt)
        local there = exists(f.ped)
        if there and f.clothes.phase == "done" then
            table.remove(c.fitting, table.find(c.fitting, f))
            take(c, f.n, f.ped, f.place, f.group, f.held)
        elseif not there or f.clothes.phase == "failed" then
            log(string.format("robber %d %s: another one without a cover", f.n, if there then "could not be dressed" else "is gone"))
            table.remove(c.fitting, table.find(c.fitting, f))
            Covered.release(f.clothes)
            delete(f.ped)
            if f.held then
                early_failed(c, f.n, "not dressed")
            end
        end
    end
end

local function missing(c: Crew): number?
    local there: { [number]: boolean } = {}
    for _, p in c.people do
        there[p.n] = true
    end
    for _, f in c.fitting do
        there[f.n] = true
    end
    local first: number? = nil
    for n = 1, 2 do
        if not there[n] then
            local w = c.clothes[n]
            if w ~= nil and w.phase == "loaded" then
                return n
            end
            first = first or n
        end
    end
    return first
end

local function make_tick(c: Crew, dt: number, early: boolean)
    local m = c.make
    m.t += dt
    if U.clock < m.wait then
        return
    end
    if m.phase == "find" then
        local ped = born_of(m)
        if ped ~= nil then
            local place = m.place :: Point
            local held = m.early == true
            local indoors = held or c.indoors == true
            if m.clothes ~= nil then
                table.insert(c.fitting, { n = m.n, ped = ped, place = place, group = make_ours(c, ped, indoors), clothes = m.clothes, held = held })
                if held then
                    hold(ped, place)
                end
                Covered.put_on(m.clothes, ped)
                m.clothes = nil
            elseif Person.dress(ped, m.model, m.source, place) then
                Donor.release(m.source)
                take(c, m.n, ped, place, make_ours(c, ped, indoors), false)
            else
                delete(ped)
            end
            m.phase, m.wait = "ask", U.clock + MAKE_GAP
        elseif m.t > FIND_LIMIT then
            log("a robber was asked for and never seen")
            m.phase = "ask"
            if m.clothes ~= nil then
                Covered.release(m.clothes)
                m.clothes = nil
            end
            if m.early then
                early_failed(c, m.n, "never seen")
            end
        end
        return
    end
    local inside = c.pickup.inside
    local n = missing(c)
    local clothes = if n ~= nil then c.clothes[n] else nil
    if n == nil or clothes ~= nil and clothes.phase ~= "loaded" then
        return
    end
    if early and clothes == nil then
        if c.asked[n] then
            c.early = EARLY_TRIES
        end
        return
    end
    local at = if (early or c.indoors) and inside ~= nil then inside.places[n] else c.starts[n]
    local source = if clothes == nil then source_of(c, at, m.used) or source_of(c, at, {}) else nil
    local model = if clothes ~= nil then clothes.model elseif source ~= nil then U.model_of(source) else nil
    if model == nil then
        m.wait = U.clock + RETRY
        return
    end
    m.used[model], m.model, m.source, m.place, m.before = true, model, source, at, {}
    for _, ped in Peds.of_model(at.x, at.y, at.z, 8, model) do
        m.before[ped] = true
    end
    local ok, queued = call("VISE::_CREATE_PED", "u64,v3,f32->i32", model, at.x, at.y, at.z + (if early or c.indoors then 0.5 else 0), c.heading)
    if ok and queued == 1 then
        m.phase, m.t, m.n, m.clothes, m.early, c.clothes[n] = "find", 0, n, clothes, early, nil
    else
        m.wait = U.clock + RETRY
        if clothes ~= nil then
            Covered.release(clothes)
            c.clothes[n] = nil
        end
        if early then
            early_failed(c, n, "refused")
        end
    end
end

local function room_tick(c: Crew, d: number)
    local inside = c.pickup.inside
    if inside == nil or c.ready or c.indoors ~= nil or d > HOLD_AT then
        return
    end
    local id = c.room
    if id == nil then
        local p = inside.places[1]
        local found = number_of("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", p.x, p.y, p.z + 1)
        if found <= 0 or not yes("INTERIOR::IS_VALID_INTERIOR", "i32->b", found) then
            return
        end
        call("INTERIOR::PIN_INTERIOR_IN_MEMORY", "i32->", found)
        c.room = found
        return
    end
    c.ready = yes("INTERIOR::IS_INTERIOR_READY", "i32->b", id)
    if c.ready then
        log(string.format("the shop's room %d is there, the cab %.0f m off", id, d))
    end
end

local function settle(c: Crew, d: number)
    if c.indoors == nil and d <= MADE_AT and (c.ready or d < (if c.pickup.inside ~= nil then ROOM_BY else MADE_OUTSIDE)) then
        c.indoors = c.pickup.inside ~= nil and c.ready == true
    end
end

local function floor_at(p: Point): boolean
    local out = buffer.create(16)
    local ok, hit = call("MISC::GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD", "v3,buf,u64->b", p.x, p.y, p.z + 1, out, 0)
    return ok and hit == true and math.abs(buffer.readf32(out, 0) - p.z) < FLOOR_OFF
end

local function give_room(c: Crew)
    if c.room ~= nil then
        call("INTERIOR::UNPIN_INTERIOR", "i32->", c.room)
        c.room = nil
    end
end

local function all_out(c: Crew): boolean
    for _, p in living(c) do
        if not p.out then
            return false
        end
    end
    return #c.people > 0
end

local function one_out(c: Crew): boolean
    for _, p in living(c) do
        if p.out then
            return true
        end
    end
    return false
end

local function doors_tick(c: Crew, d: number)
    local inside = c.pickup.inside
    if inside == nil or not c.indoors or d > DOORS_FROM or U.clock < c.doors_at then
        return
    end
    c.doors_at = U.clock + 0.5
    for _, door in (Doors.near(inside.door, DOOR_RANGE)) do
        local id = door.id
        if id ~= nil and c.doors[id] == nil then
            local locked = Doors.locked(id) == true
            c.doors[id] = locked
            if locked then
                Doors.ahead(id, inside.door, function(): boolean
                    return not c.gone and not all_out(c)
                end)
            end
            log(string.format("the shop's door %s, the cab %.0f m off%s", id, d, if locked then ": unlocked" else ""))
        end
    end
end

local function comes_out(c: Crew, p: One, how: string)
    p.out, p.out_at = true, U.clock
    table.insert(c.events, number_of("EVENT::ADD_SHOCKING_EVENT_FOR_ENTITY", "i32,h,f32,f32,f32,f32,f32,f32,f32,v3,f32,f32,i32,i32,i32->i32", COMES_OUT, p.ped,
        -1, 70, 70, -1, -1, -1, -1, 0, 0, 0, -1, 180, 0, -1, -1))
    local at, to = position(c.cab), c.pickup
    log(string.format("robber %d %s, %.1f s after setting off, the cab %.0f m off", p.n, how, U.clock - (p.sent :: number), if at ~= nil then distance(at, to) else -1))
end

local function set_down(p: One, to: Point)
    log(string.format("robber %d: set down at %.1f %.1f %.1f", p.n, to.x, to.y, to.z))
    call("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", p.ped, to.x, to.y, to.z + HIP, false, true, true, -1.0)
    call("ENTITY::SET_ENTITY_VELOCITY", "h,v3->", p.ped, 0, 0, 0)
end

local function held_tick(c: Crew, d: number)
    for _, p in living(c) do
        if c.indoors == false and p.indoors and p.sent == nil then
            let_go(p)
            p.indoors, p.place = false, c.starts[p.n]
            set_down(p, p.place)
        elseif p.held and d < LOADS_AT then
            if not p.loads then
                p.loads = true
                call("ENTITY::SET_ENTITY_LOAD_COLLISION_FLAG", "h,b->", p.ped, true)
            end
            if floor_at(p.place) and yes("ENTITY::HAS_COLLISION_LOADED_AROUND_ENTITY", "h->b", p.ped) then
                let_go(p)
                log(string.format("robber %d stands on the shop's floor, the cab %.0f m off", p.n, d))
            end
        end
    end
end

local function stand_of(c: Crew): (Point?, number, number)
    if c.foot or c.phase == "come" and not Seat.inside then
        return nil, 0, 1
    end
    local at, v, stop_at = position(c.cab), speed(c.cab), c.pickup
    local ok, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", c.cab)
    if at == nil or not ok or type(fx) ~= "number" or type(fy) ~= "number" then
        return nil, 0, 1
    end
    local brakes = v * v / BRAKES
    if v >= COMES and (distance(at, stop_at) > PASSED or fx * (stop_at.x - at.x) + fy * (stop_at.y - at.y) > brakes) then
        return stop_at, fx, fy
    end
    return { x = at.x + fx * brakes, y = at.y + fy * brakes, z = at.z }, fx, fy
end

local function shop_of(c: Crew, base: Point, fx: number, fy: number): (string, number)
    local dx, dy = c.starts[1].x - base.x, c.starts[1].y - base.y
    return if dx * fy - dy * fx < 0 then "left" else "right", dx * fx + dy * fy
end

local function give_seats(c: Crew): boolean
    local base, fx, fy = stand_of(c)
    if base == nil or c.phase ~= "come" then
        return false
    end
    local side, ahead = shop_of(c, base, fx, fy)
    local free = Cabs.free_seats(c.cab, side)
    if #free < 2 then
        return false
    end
    local near: { number } = {}
    for _, seat in free do
        if Cabs.side_of_seat(c.cab, seat) == side then
            table.insert(near, seat)
        end
    end
    local first, second = free[2], free[1]
    if #near >= 2 then
        local from_behind = ahead < (Cabs.door_of_seat(c.cab, near[1]) or 0)
        first, second = near[if from_behind then 2 else 1], near[if from_behind then 1 else 2]
    elseif #near == 1 then
        second = near[1]
        first = if free[1] == second then free[2] else free[1]
    end
    local people = living(c)
    table.sort(people, function(a: One, b: One): boolean
        if a.out ~= b.out then
            return a.out
        end
        return if a.out and a.out_at ~= b.out_at then a.out_at < b.out_at else a.n < b.n
    end)
    if #people == 1 then
        people[1].seat = second
    else
        for i, p in people do
            p.seat = if i == 1 then first else second
        end
    end
    return true
end

local function goal_of(c: Crew, p: One): Point
    local base, fx, fy = stand_of(c)
    if base == nil or p.seat < 0 then
        return c.pickup.wait or c.pickup
    end
    local side = shop_of(c, base, fx, fy)
    local s = if side == "right" then 1 else -1
    local f = if Cabs.side_of_seat(c.cab, p.seat) == side then Cabs.door_of_seat(c.cab, p.seat) or 0 else -CORNER
    return { x = base.x + fx * f + fy * s * OFF_CAB, y = base.y + fy * f - fx * s * OFF_CAB, z = base.z }
end

local function nearest_officer(at: Point): number
    local near = math.huge
    for _, ped in Peds.scan(at.x, at.y, at.z, POLICE_NEAR, Peds.PED_TYPE).handles do
        if number_of("PED::GET_PED_RELATIONSHIP_GROUP_HASH", "h->u32", ped) % 0x100000000 == COP then
            local p = position(ped)
            near = if p ~= nil then math.min(near, distance(p, at)) else near
        end
    end
    return near
end

local function fire_at_police(ped: string)
    call("TASK::TASK_COMBAT_HATED_TARGETS", "h,v3,f32,i32,i32,i32,i32,f32->", ped, 0, 0, 0, 100.0, -1, 0, 6, 0, -1.0)
    call("PED::SET_PED_KEEP_TASK", "h,b->", ped, true)
end

local function may_fire(p: One)
    p.shoots = true
    attribute(p.ped, STANDS, true)
    deaf(p.ped, false)
    call("PED::SET_PED_ACCURACY", "h,i32->", p.ped, 10)
end

local function covers(p: One)
    may_fire(p)
    fire_at_police(p.ped)
end

local function cease(p: One)
    if p.shoots then
        p.shoots = false
        attribute(p.ped, STANDS, false)
        deaf(p.ped, true)
    end
end

local function heads_for(p: One, to: Point)
    cease(p)
    p.goal, p.there = to, false
    Walk.start(p.ped, to, 0.5, false, nil, PACE)
end

local function sets_off(c: Crew, p: One)
    p.sent = U.clock
    unhurt(p.ped, false)
    let_go(p)
    stop(p.ped)
    draw(p.ped)
    give_seats(c)
    heads_for(p, goal_of(c, p))
    if not p.indoors then
        comes_out(c, p, "runs")
    end
end

local function comes_tick(c: Crew, p: One, dt: number)
    if U.clock >= p.looks_at then
        p.looks_at = U.clock + LOOKS
        give_seats(c)
        local to = goal_of(c, p)
        if p.goal == nil or distance(to, p.goal :: Point) > SHIFTED then
            heads_for(p, to)
            return
        end
    end
    if not p.there and Walk.tick(p.ped, dt) ~= "walking" then
        p.there = true
        call("TASK::TASK_TURN_PED_TO_FACE_ENTITY", "h,h,i32,f32,f32,f32->", p.ped, c.cab, -1, -1.0, -1.0, -1.0)
    end
    if p.there and not p.shoots and c.nearest < SHOOTS_AT then
        covers(p)
    end
end

local function out_tick(c: Crew, p: One, dt: number)
    local at, inside = position(p.ped), c.pickup.inside
    if at == nil or inside == nil then
        return
    end
    local how = Walk.tick(p.ped, dt)
    local behind = (at.x - inside.door.x) * inside.way.x + (at.y - inside.door.y) * inside.way.y
    local since = U.clock - (p.sent :: number)
    if behind < -0.3 then
        comes_out(c, p, "is out")
        if p.straight then
            heads_for(p, goal_of(c, p))
        end
        return
    end
    for id, unlocked in c.doors do
        local ratio = Doors.ratio(id)
        if ratio ~= nil and math.abs(ratio) < SHUT and (unlocked or since > LEANS) and U.clock - (c.opened[id] or -math.huge) > 2 then
            c.opened[id] = U.clock
            call("OBJECT::_SET_DOOR_RATIO_AWAY_FROM_POSITION", "u64,f32,b,v3,i32->", id, 1.0, false, at.x, at.y, at.z, 2)
        end
    end
    if since > OUT_BY then
        log(string.format("robber %d is still %.1f m behind the door after %.1f s", p.n, behind, since))
        set_down(p, c.starts[p.n])
        comes_out(c, p, "was brought out")
        heads_for(p, goal_of(c, p))
    elseif p.straight == nil and (how ~= "walking" or since > NO_WAY and distance(at, p.place) < 0.5) then
        p.straight = "aside"
        log(string.format("robber %d finds no way out: straight for the door", p.n))
        local d, way = inside.door, inside.way
        Walk.start(p.ped, { x = d.x + way.x * IN_DOORWAY, y = d.y + way.y * IN_DOORWAY, z = d.z }, 0.3, true, nil, PACE)
    elseif p.straight == "aside" and math.abs((at.x - inside.door.x) * inside.way.y - (at.y - inside.door.y) * inside.way.x) < IN_LINE then
        p.straight = "out"
        Walk.start(p.ped, c.starts[1], 0.3, true, nil, PACE)
    end
end

local function comes_in(c: Crew, at: Point, v: number, d: number): number
    local ok, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", c.cab)
    if not ok or type(fx) ~= "number" or type(fy) ~= "number" or d < 0.1 then
        return math.huge
    end
    local closer = v * (fx * (c.pickup.x - at.x) + fy * (c.pickup.y - at.y)) / d
    return if closer > 1 then d / closer + v / BRAKES else math.huge
end

local function come_out(c: Crew, dt: number)
    for _, p in living(c) do
        if p.out then
            if c.phase == "come" then
                comes_tick(c, p, dt)
            end
        elseif p.sent ~= nil then
            out_tick(c, p, dt)
        elseif U.clock - (c.storm :: number) >= (p.n - 1) * BEHIND then
            sets_off(c, p)
        end
    end
end

local function fires_out(c: Crew, d: number)
    if c.police_at == nil or c.storm ~= nil or d > MADE_AT or U.clock < c.fight_at then
        return
    end
    c.fight_at = U.clock + EVERY
    local near = nearest_officer(c.starts[1]) < SHOOTS_AT
    for _, p in living(c) do
        if p.held then
            continue
        elseif not near then
            if p.shoots then
                log(string.format("robber %d holds their fire, nobody is there any more", p.n))
                cease(p)
                stop(p.ped)
            end
        elseif not p.shoots then
            log(string.format("robber %d fires at the police out of the shop, the cab %.0f m off", p.n, d))
            draw(p.ped)
            covers(p)
        elseif not yes("PED::IS_PED_IN_COMBAT", "h,h->b", p.ped, NOBODY) then
            fire_at_police(p.ped)
        end
    end
end

local function storm_tick(c: Crew, at: Point, v: number, d: number, dt: number, driver_in: boolean)
    if #c.people == 0 then
        return
    elseif c.storm == nil then
        if not driver_in then
            return
        end
        local left = comes_in(c, at, v, d)
        if left > c.lead and c.stood < (if d < STANDS_AT then dt else STANDS_FOR) then
            return
        end
        c.storm = U.clock
        log(string.format("they storm out: the cab %.0f m off at %.0f km/h, %s", d, v * 3.6, if left < math.huge then string.format("%.1f s", left) else "standing"))
    end
    come_out(c, dt)
end

local function told(p: One, how: string)
    p.how, p.told, p.mark, p.moved_at = how, U.clock, position(p.ped), U.clock
end

local function off_the_fight(p: One)
    p.back = if yes("PED::IS_PED_IN_COMBAT", "h,h->b", p.ped, NOBODY) then "told" else "called"
    p.back_at = U.clock + TOLD_OFF_EVERY
    deaf(p.ped, true)
end

local function hears(p: One)
    if p.back ~= nil then
        p.back = nil
        stop(p.ped)
        deaf(p.ped, false)
    end
end

local function call_to(p: One, player: string)
    off_the_fight(p)
    stop(p.ped)
    call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", p.ped, player, -1, 1.0, BACK_PACE)
end

local function get_in(c: Crew, p: One)
    if p.follows then
        off_the_fight(p)
    else
        cease(p)
    end
    local side, clear = Board.side_of(c.cab, p.ped)
    local wants = Cabs.side_of_seat(c.cab, p.seat)
    if wants ~= nil and side ~= nil and (side ~= wants or not clear) then
        local door = Cabs.door_of_seat(c.cab, p.seat)
        if Board.around(p.ped, c.cab, wants, door, PACE) then
            told(p, "round")
            return
        elseif p.follows then
            p.how = nil
            hears(p)
            return
        end
        local by = Board.beside(c.cab, wants, door)
        if by ~= nil and Walk.start(p.ped, by, 0.3, false, nil, PACE) then
            told(p, "walks")
            return
        end
    end
    told(p, "gets in")
    if Cabs.locked(c.cab) then
        return
    end
    stop(p.ped)
    call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", p.ped, c.cab, 30000, p.seat, PACE, 1)
end

local function they_come(c: Crew): boolean
    if not give_seats(c) then
        return false
    end
    set_phase(c, "in")
    local seats = {}
    for _, p in c.people do
        table.insert(seats, p.seat)
    end
    log(string.format("%d robbers run to the cab, seats %s, the cab %.1f m from the stop at %.1f m/s", #c.people, table.concat(seats, ","),
        distance(position(c.cab) or c.pickup, c.pickup), speed(c.cab)))
    return true
end

local function quiet(c: Crew)
    for _, event in c.events do
        if event > 0 then
            call("EVENT::REMOVE_SHOCKING_EVENT", "i32->b", event)
        end
    end
    c.events = {}
end

local function fall_tick(c: Crew, p: One, dt: number)
    local at = position(p.ped)
    local off = p.indoors and p.sent == nil and at ~= nil and math.abs(at.z - p.place.z - HIP) > OFF_FLOOR
    if p.held or speed(p.ped) < FALLS and not off or in_cab(c, p.ped) then
        p.falls = 0
        return
    end
    p.falls += dt
    if p.falls < FALLS_FOR or p.caught >= 2 then
        return
    end
    p.falls, p.caught = 0, p.caught + 1
    local to = if p.out then c.starts[p.n] else p.place
    if c.phase == "in" and p.out then
        to = Doors.offset(c.cab, if p.n == 1 then -2.6 else 2.6, 6, 0) or to
    end
    set_down(p, to)
    p.goal = nil
    if c.phase == "in" and p.out then
        get_in(c, p)
    end
end

local function other_seat(c: Crew, p: One): number
    for _, seat in Cabs.free_seats(c.cab, (Board.side_of(c.cab, p.ped))) do
        local taken = seat == p.seat
        for _, o in c.people do
            taken = taken or o ~= p and not o.dead and o.seat == seat
        end
        if not taken then
            return seat
        end
    end
    return p.seat
end

local function tell_seats(c: Crew, p: One)
    for _, o in living(c) do
        if o ~= p then
            own_seat(c, o)
        end
    end
    own_seat(c, p)
end

local function near_seat(c: Crew, p: One): number?
    local side, far = Board.side_of(c.cab, p.ped), nil :: number?
    for _, seat in Cabs.free_seats(c.cab, side) do
        local taken = false
        for _, o in c.people do
            taken = taken or o ~= p and not o.dead and o.seat == seat and (o.how ~= nil or Board.on_seat(o.ped, c.cab))
        end
        if not taken and Cabs.side_of_seat(c.cab, seat) == side then
            return seat
        elseif not taken then
            far = far or seat
        end
    end
    return far
end

local function call_in(c: Crew, p: One, player: string)
    if p.sat or p.low > 0 or p.how == "round" or U.clock < (p.back_at or 0) or Board.on_seat(p.ped, c.cab) then
        return
    end
    local at, to = position(p.ped), position(player)
    if at == nil or to == nil or Cabs.locked(c.cab) or Cabs.is_bike(c.cab) then
        hears(p)
        return
    elseif distance(at, to) > FIGHTS_WITHIN then
        p.how = nil
        call_to(p, player)
        return
    end
    local seat = if speed(c.cab) < Board.GETS_IN then near_seat(c, p) else nil
    if seat ~= nil then
        p.seat = seat
        tell_seats(c, p)
        get_in(c, p)
    else
        hears(p)
    end
end

local function at_wheel(car: string, ped: string): boolean
    local ok, who = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
    return ok and who == ped
end

local function seat_of(c: Crew, ped: string): number?
    for s = 0, Cabs.LAST_SEAT do
        local ok, who = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", c.cab, s)
        if ok and who == ped then
            return s
        end
    end
    return nil
end

local function set_to_fire(p: One)
    attribute(p.ped, DRIVE_BYS, true)
    attribute(p.ped, STANDS, true)
    deaf(p.ped, false)
    in_group(p.ped, crew())
end

local function in_tick(c: Crew, p: One, dt: number)
    if p.sat then
        return
    elseif sits(c, p.ped) then
        p.sat = true
        if not p.member then
            enter_group(c, p, group_for(p, H.player_ped()))
        end
        if p.follows then
            attribute(p.ped, LEAVES_CAR, false)
            cease(p)
            p.back = nil
            p.seat = seat_of(c, p.ped) or p.seat
            tell_seats(c, p)
        end
        stand_fast(p, true)
        set_to_fire(p)
        Board.forget(p.ped)
        Walk.forget(p.ped)
        log(string.format("robber %d sits in seat %d, %.1f s after coming out", p.n, p.seat, U.clock - p.out_at))
        return
    elseif p.follows and p.how ~= "round" then
        return
    end
    local at, car = position(p.ped), position(c.cab)
    if at == nil or car == nil then
        return
    end
    if p.mark == nil or distance(at, p.mark :: Point) > FARTHER then
        p.mark, p.moved_at = at, U.clock
    end
    local stands = U.clock - p.moved_at > STUCK
    if p.how == nil then
        local side, clear = Board.side_of(c.cab, p.ped)
        local straight = clear and side == Cabs.side_of_seat(c.cab, p.seat) and speed(c.cab) < Board.GETS_IN
        if straight or p.there or distance(at, car) < ROUND_FROM then
            log(string.format("robber %d gets in now: %.1f s after coming out, %.1f m from the cab", p.n, U.clock - p.out_at, distance(at, car)))
            Walk.forget(p.ped)
            get_in(c, p)
        else
            comes_tick(c, p, dt)
        end
    elseif p.how == "round" then
        local way = Board.tick(p.ped, dt)
        if p.follows and (way == "stuck" or speed(c.cab) >= Board.GETS_IN) then
            Board.forget(p.ped)
            p.how, p.back_at = nil, nil
        elseif way ~= "walking" then
            get_in(c, p)
        end
    elseif p.how == "walks" then
        if Walk.tick(p.ped, dt) ~= "walking" then
            Walk.forget(p.ped)
            get_in(c, p)
        end
    elseif stands and not yes("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", p.ped, c.cab, true, false, false) and not Cabs.locked(c.cab) then
        p.tries += 1
        if p.tries > TRIES then
            p.tries, p.seat = 0, other_seat(c, p)
        end
        log(string.format("robber %d stands %.1f m from the cab: told again, seat %d", p.n, distance(at, car), p.seat))
        get_in(c, p)
    end
end

local function stars(player: string): number
    return math.max(0, number_of("PLAYER::GET_PLAYER_WANTED_LEVEL", "h->i32", player))
end

local function hunted(player: string, level: number): boolean
    return level > 0 and not yes("LAW::_HAS_LAW_LOST_TRACK_OF_PED", "h->b", player)
end

local function report(who: string, car: string?, at: Point, level: number, flags: { number })
    local b = buffer.create(0xA0)
    for i, v in { at.x, at.y, at.z } do
        buffer.writef32(b, 0x18 + (i - 1) * 4, v)
    end
    buffer.writeu32(b, 0x28, CRIME)
    buffer.writestring(b, 0x2C, who)
    if car ~= nil then
        buffer.writestring(b, 0x5C, car)
    end
    buffer.writei32(b, 0x7C, math.max(number_of("PLAYER::GET_WANTED_LEVEL_THRESHOLD", "i32->i32", level), 0))
    buffer.writei32(b, 0x8C, 2)
    for _, flag in flags do
        buffer.writeu8(b, flag, 1)
    end
    call("LAW::REPORT_CRIME", "sbuf->", b)
end

local function lift(c: Crew)
    if c.sphere >= 0 then
        call("MISC::REMOVE_DISPATCH_SPAWN_BLOCKING_AREA", "i32->", c.sphere)
        c.sphere, holding = -1, nil
    end
end

local function end_alarm(c: Crew)
    local id = c.scene
    c.scene = nil
    if id ~= nil and id >= 0 and yes("MISC::IS_INCIDENT_VALID", "i32,b->b", id, false) then
        call("MISC::DELETE_INCIDENT", "i32->", id)
    end
    lift(c)
end

local function alarm(c: Crew, ped: string, d: number, held: boolean)
    end_alarm(c)
    local at = c.pickup
    if held then
        c.sphere = number_of("MISC::_INSERT_DISPATCH_BLOCKING_SPHERE", "v3,f32->i32", at.x, at.y, at.z, SPHERE)
        if c.sphere < 0 then
            c.no_sphere = true
            log(string.format("no sphere to be had, so no early alarm: the cab %.0f m off", d))
            return
        end
        holding = c
    end
    report(ped, nil, at, ALARM_STARS, { 0x92, 0x97, 0x9A, 0x9D })
    in_group(ped, crew())
    c.suspect, c.alarm_at = ped, U.clock
    c.scene = number_of("LAW::_CREATE_LAW_DISPATCH_RESPONSE_FOR_COORDS", "h,v3,u32,i32,u32,i32,i32->i32", ped, at.x, at.y, at.z, 0, 0, AGGRESSIVE, 0, 0)
    call("LAW::_IMMEDIATELY_REPORT_INCIDENT", "i32->", c.scene)
    log(string.format("%s, the cab %.0f m off, incident %d, sphere %d", if held then "the alarm early: the police called and held" else "the alarm: the police sent to the shop", d,
        c.scene :: number, c.sphere))
end

local function sent_for(c: Crew, ped: string): (number, number, number, Point?)
    local n, cars, near, car_near, car = 0, 0, math.huge, math.huge, nil :: Point?
    local ok, set = call("ITEMSETS::CREATE_ITEMSET", "b->u64", true)
    if not ok then
        return n, cars, near, car
    end
    call("LAW::_GET_DISPATCHED_LAW_PEDS_FOR_PED", "h,u64->", ped, set)
    for i = 0, number_of("ITEMSETS::GET_ITEMSET_SIZE", "u64->i32", set) - 1 do
        local oki, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,u64->u64", i, set)
        local okp, who = false, nil :: any
        if oki then
            okp, who = call("MISC::_GET_PED_FROM_INDEXED_ITEM", "u64->h", item)
        end
        local at = if okp and type(who) == "string" and exists(who) then position(who) else nil
        if at ~= nil then
            local d = distance(at, c.pickup)
            n += 1
            near = math.min(near, d)
            if yes("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", who, false, false, false) then
                cars += 1
                if d < car_near then
                    car_near, car = d, at
                end
            end
        end
    end
    call("ITEMSETS::DESTROY_ITEMSET", "u64->", set)
    return n, cars, near, car
end

local function due(c: Crew, d: number): (number, number, number)
    local way = c.way
    if #way == 0 or U.clock - way[#way].t >= SPAN then
        table.insert(way, { t = U.clock, d = d })
        if #way > 2 then
            table.remove(way, 1)
        end
    end
    local v = (way[1].d - d) / math.max(U.clock - way[1].t, SPAN)
    v = if v > FASTEST then 0 else v
    return MADE_IN + math.max(MADE_OFF - d, 0) / DRIVES, d / math.max(v, SLOWEST) + ON_TOP, v
end

local function since_let_go(c: Crew): string
    return if c.let_go ~= nil then string.format("%.1f s after they were let go", U.clock - c.let_go :: number) elseif c.alarm_at ~= nil then "held still" else "not called"
end

local function alarm_tick(c: Crew, at: Point)
    local d = distance(at, c.pickup)
    local police, cab, v = due(c, d)
    local now = c.let_go ~= nil or c.storm ~= nil or police >= cab - AHEAD
        or d <= NO_NEARER
    if c.phase == "come" and (now or not c.no_sphere) and (c.suspect == nil or not exists(c.suspect :: string)) then
        local p, f = c.people[1], c.fitting[1]
        local ped = if p ~= nil then p.ped elseif f ~= nil then f.ped else nil
        if ped ~= nil and exists(ped) then
            alarm(c, ped, d, not now)
        end
    end
    if now and c.alarm_at ~= nil and c.let_go == nil then
        lift(c)
        c.let_go = U.clock
        log(string.format("the police let go: the cab %.0f m off at %.0f km/h, %.1f s after the alarm, the police due in %.1f s, the cab in %.1f s", d, v * 3.6,
            U.clock - (c.alarm_at :: number), police, cab))
    end
    if c.let_go ~= nil and not c.sent_said and c.phase == "come" and U.clock - c.since >= LEG_SECONDS then
        c.sent_said = true
        if c.police_at == nil and c.arrived == nil then
            Line.note(Text.cops_sent())
        end
    end
    if c.alarm_at == nil or U.clock < c.scan_at or not exists(c.suspect :: string) then
        return
    end
    local n, cars, near, car = sent_for(c, c.suspect :: string)
    c.car_seen = c.car_seen or car ~= nil
    c.scan_at = U.clock + if c.let_go ~= nil and not c.car_seen then CAR_LOOKS else EVERY
    local id = c.scene or -1
    local state = string.format("there %s, known %s, %s", tostring(yes("MISC::IS_INCIDENT_VALID", "i32,b->b", id, false)),
        tostring(yes("LAW::_ARE_LAW_AWARE_OF_INCIDENT_SUSPECT", "i32,b->b", id, false)), if n == 0 then "none sent" else string.format("%d sent, %d in cars", n, cars))
    if state ~= c.call_said then
        c.call_said = state
        log(string.format("%.0f s, %s, the call: %s%s, the cab %.0f m off%s", U.clock - (c.alarm_at :: number), since_let_go(c), state,
            if n > 0 then string.format(", the nearest %.0f m from the shop", near) else "", d,
            if car ~= nil then string.format(", a car %.0f m from the shop and %.0f m from the cab", distance(car, c.pickup), distance(car, at)) else ""))
    end
    if c.police_at ~= nil or near > POLICE_HERE then
        return
    end
    c.police_at = U.clock
    log(string.format("the police are at the shop %.1f s after the alarm, %s, %s", U.clock - (c.alarm_at :: number), since_let_go(c),
        if c.arrived ~= nil then string.format("%.1f s after the cab", U.clock - (c.arrived :: number)) else string.format("the cab %.0f m off", d)))
end

local function fires(c: Crew, p: One, on: boolean)
    p.still = not on
    if on then
        call("PED::SET_PED_ACCURACY", "h,i32->", p.ped, 10)
        draw(p.ped)
        call("VEHICLE::ROLL_DOWN_WINDOW", "h,i32->", c.cab, p.seat + 1)
        fire_at_police(p.ped)
    else
        call("TASK::TASK_STAND_STILL", "h,i32->", p.ped, -1)
    end
end

local function one_sits(c: Crew): boolean
    for _, p in living(c) do
        if p.sat then
            return true
        end
    end
    return false
end

local function shoot(c: Crew, on: boolean)
    if c.shooting == on then
        return
    end
    c.shooting = on
    log(if on then "the robbers fire at the police" else "the robbers hold their fire")
    for _, p in living(c) do
        if in_cab(c, p.ped) then
            fires(c, p, on)
        end
    end
end

local function keep_shooting(c: Crew)
    for _, p in living(c) do
        if not sits(c, p.ped) then
            continue
        elseif yes("PED::IS_PED_FLEEING", "h->b", p.ped) then
            stop(p.ped)
            fire_at_police(p.ped)
        elseif not yes("PED::IS_PED_IN_COMBAT", "h,h->b", p.ped, NOBODY) then
            fire_at_police(p.ped)
        end
    end
end

local function aboard_tick(c: Crew, dt: number): boolean
    local waits = false
    for _, p in living(c) do
        if p.sat then
            local wants = Seat.sits and yes("TASK::GET_IS_TASK_ACTIVE", "h,i32->b", p.ped, 2)
            if wants and p.wants == nil and in_cab(c, p.ped) and number_of("TASK::GET_SCRIPT_TASK_STATUS", "h,i32->i32", p.ped, 53) > 1 then
                p.wants = U.clock
                log(string.format("robber %d wants out of the cab at %.0f km/h, not told by us: told to stay", p.n, speed(c.cab) * 3.6))
                fires(c, p, false)
            elseif p.wants ~= nil and not wants and Seat.sits and in_cab(c, p.ped) then
                log(string.format("robber %d stays, %.1f s after it", p.n, U.clock - p.wants :: number))
                p.wants = nil
            end
            Person.keep_seated(p.ped)
            p.off = if in_cab(c, p.ped) then 0 else p.off + dt
            if p.off > OFF_SEAT then
                if p.wants ~= nil then
                    log(string.format("robber %d got out all the same, %.1f s after it", p.n, U.clock - p.off - p.wants :: number))
                end
                if p.still then
                    p.still = false
                    stop(p.ped)
                end
                p.sat, p.off, p.out_at = false, 0, U.clock
                log(string.format("robber %d is out of the cab, %.0f km/h (%s): in again", p.n, speed(c.cab) * 3.6, c.phase))
                deaf(p.ped, true)
                if not p.follows then
                    leave_group(p)
                    get_in(c, p)
                end
            end
        elseif p.out then
            p.wants = nil
            in_tick(c, p, dt)
            if p.sat and c.shooting then
                fires(c, p, true)
            end
        end
        waits = waits or not p.sat
    end
    return waits
end

local function outside(c: Crew, p: One): boolean
    return not p.sat and not Board.on_seat(p.ped, c.cab)
end

local function has_to_stand(on: boolean)
    if on then
        Line.set("stop", Text.marked(Text.STOP_VEHICLE))
    else
        Line.off("stop")
    end
end

local function left_behind(c: Crew, at: Point): string?
    for _, p in living(c) do
        local there = if p.sat then nil else position(p.ped)
        if there ~= nil and distance(there, at) > LOST_AT then
            return string.format("robber %d is left behind, %.0f m off", p.n, distance(there, at))
        end
    end
    return nil
end

local function strays_off(c: Crew, p: One, at: Point, dt: number): string?
    local there = position(p.ped)
    if not p.follows or not p.out or there == nil or in_cab(c, p.ped) then
        p.stays, p.far = 0, math.huge
        return nil
    end
    local d = distance(there, at)
    if p.back ~= "told" and not yes("PED::IS_PED_IN_COMBAT", "h,h->b", p.ped, NOBODY) then
        if d <= ALONG then
            p.stays, p.far = 0, math.huge
        elseif d <= p.far - NEARER then
            p.stays, p.far = 0, d
        else
            p.stays, p.far = p.stays + dt, math.max(p.far, d)
        end
    end
    return if p.stays >= STAYS_FOR then string.format("%.0f m off, no nearer for %.0f s", d, p.stays) else nil
end

local function all_strayed(c: Crew, at: Point, dt: number): string?
    local all, words = true, {}
    for _, p in living(c) do
        local why = strays_off(c, p, at, dt)
        if p.lost ~= (why ~= nil) then
            p.lost = why ~= nil
            log(if why ~= nil then string.format("robber %d no longer comes along: %s", p.n, why) else string.format("robber %d comes along again", p.n))
        end
        all = all and p.lost
        table.insert(words, string.format("robber %d %s", p.n, why or ""))
    end
    return if all and #words > 0 then "nobody comes along any more: " .. table.concat(words, "; ") else nil
end

local function look_round(c: Crew, at: Point, level: number)
    if U.clock < c.look_at then
        return
    end
    c.look_at = U.clock + EVERY
    c.nearest = nearest_officer(at)
    local flight = c.phase == "flight"
    if c.nearest < SHOOTS_AT and not c.foot and (if flight then level > 0 and c.chased else c.phase == "in" and one_sits(c)) then
        if c.shooting then
            keep_shooting(c)
        else
            shoot(c, true)
        end
    end
    if flight and c.chased and U.clock >= c.said_at then
        c.said_at = U.clock + SAID_EVERY
        log(string.format("the police after them: %d stars, the nearest officer %s, %.0f km/h", level,
            if c.nearest < math.huge then string.format("%.0f m", c.nearest) else "none", (if c.foot then 0 else speed(c.cab)) * 3.6))
    end
end

local function seek_tick(c: Crew, at: Point, dt: number)
    local choice, flight = c.choice, c.phase == "flight"
    if choice == nil then
        if c.found ~= nil or U.clock < c.retry_at or not flight and c.searches >= SEARCHES then
            return
        end
        c.retry_at = U.clock + EVERY
        if not flight then
            local q = c.pickup
            c.searches += 1
            c.choice = Pick.house_choice({ x = q.x, y = q.y, z = q.z, gate = q.gate, gate_m = q.gate_m } :: any, c.try, q.area, q.hideouts)
        elseif Pick.on_roads(at) then
            c.choice = Pick.house_choice(at, c.try, c.pickup.area, c.pickup.hideouts)
        end
        return
    end
    Pick.choose_tick(choice, dt)
    if not choice.done then
        return
    end
    c.choice = nil
    if choice.result == nil then
        c.try += if choice.start_ok then 1 else 0
        c.retry_at = U.clock + RETRY_WAIT
        return
    end
    local q = choice.result :: Pick.Place
    c.found, c.found_m, c.try = q, choice.length or distance(at, q), 1
    log(string.format("a house for them: %s at %.1f %.1f, %.1f km", q.name, q.x, q.y, c.found_m / 1000))
end

local function show_house(c: Crew, at: Point, dt: number)
    seek_tick(c, at, dt)
    if c.found == nil and U.clock - c.since > SEEK_FOR then
        local q = Pick.house_about(at, c.pickup.hideouts)
        if q ~= nil then
            log("no house was found by its route: one about as far")
            c.found, c.found_m = q, distance(at, q)
        end
    end
    local dest = c.found
    if dest == nil then
        return
    end
    Pick.cancel(c.choice)
    c.choice = nil
    c.dest, c.route_m = dest, c.found_m
    Pick.mark(dest)
    log(string.format("the house: %s at %.1f %.1f, %.1f km straight", dest.name, dest.x, dest.y, distance(at, dest) / 1000))
    Marks.target(Marks.STYLE_PLACE, dest, nil, Marks.NAME_DEST)
    if not c.again then
        c.leg_until = U.clock + LEG_SECONDS
        Line.off("lose")
        M.leg(c, true)
    end
end

local function police_tick(c: Crew, player: string, at: Point, level: number)
    local reports = c.wanted_at == nil and level < STARS
    if c.wanted_at == nil then
        c.wanted_at = U.clock
        if reports then
            log("the driver is reported with them")
            report(player, c.cab, at, STARS, { 0x92, 0x97, 0x9D })
        end
    end
    local t = U.clock - (c.wanted_at :: number)
    c.top = math.max(c.top, level)
    look_round(c, at, level)
    if not c.noticed and t < SPOT_LIMIT then
        if c.nearest < FOUND_AT and not reports then
            c.noticed = true
            log(string.format("the police have found the cab after %.1f s, %.0f m away", t, c.nearest))
        else
            call("PLAYER::REPORT_POLICE_SPOTTED_PLAYER", "h,i32->", player, 0)
        end
    end
    if not c.by_hand and t > REPORT_LIMIT and c.top < STARS then
        c.by_hand = true
        log(string.format("the report gave %d stars: set", level))
        H.set_wanted_level(player, STARS)
    end
end

local function at_house(c: Crew, at: Point, dest: Point): boolean
    return distance(at, dest) < ARRIVE_RANGE and speed(c.cab) < STOPPED
end

local function track(c: Crew, player: string, level: number): boolean
    c.top = math.max(c.top, level)
    local t = U.clock - (c.wanted_at or c.since)
    if hunted(player, level) then
        c.gone_at = nil
        if not c.chased then
            c.chased = true
            log(string.format("seen again, %d stars", level))
        end
    elseif c.chased and (c.top > 0 or t > NO_STARS) then
        c.gone_at = c.gone_at or U.clock
        if U.clock - (c.gone_at :: number) >= GONE_FOR then
            c.chased = false
            log(string.format("the police are lost, %.0f s after the report, %d stars left", t, level))
            return true
        end
    end
    return false
end

local function chase_tick(c: Crew, player: string, level: number)
    if track(c, player, level) then
        shoot(c, false)
    end
    if c.chased and U.clock >= c.leg_until then
        Line.off("leg")
        Line.set("lose", Text.marked(Text.LOSE_COPS))
    elseif not c.chased then
        Line.off("lose")
    end
end

local function out_of(p: One, car: string?)
    p.told = U.clock
    deaf(p.ped, true)
    attribute(p.ped, LEAVES_CAR, true)
    attribute(p.ped, DRIVE_BYS, false)
    stop(p.ped)
    if car ~= nil then
        call("TASK::TASK_LEAVE_VEHICLE", "h,h,i32,u64,u64,u64,i32->", p.ped, car, 0, 0, 0, 0, 0)
    end
end

local function paid(c: Crew)
    local dest = c.dest :: Pick.Place
    local people = living(c)
    local cut = if #people >= 2 then CUT else CUT / 2
    c.paid = true
    log(string.format("at the house with %d of them after %.0f s", #people, c.aboard))
    local _, shown = Pay.cash(cut)
    Stats.add(c.route_m, cut, Text.area_label(dest), c.driven, c.aboard)
    if not shown then
        U.hud(11, Text.income(cut, 0, true), PAID_SECONDS)
    end
    Line.off("leg")
    Line.off("lose")
    Line.note(Text.get(Text.TRIP_COMPLETE))
    Marks.clear()
    for _, p in people do
        ordinary(p)
        out_of(p, if in_cab(c, p.ped) then c.cab else nil)
    end
    set_phase(c, "out")
end

local function all_in(c: Crew): boolean
    for _, p in living(c) do
        if not in_cab(c, p.ped) then
            return false
        end
    end
    return true
end

local function all_there(c: Crew, at: Point, dest: Point): boolean
    if not c.foot or distance(at, dest) >= ARRIVE_RANGE then
        return false
    end
    for _, p in living(c) do
        local there = position(p.ped)
        if there == nil or distance(there, dest) >= ARRIVE_RANGE then
            return false
        end
    end
    return true
end

local function flight_tick(c: Crew, player: string, at: Point, level: number, dt: number, driver_in: boolean)
    if c.dest == nil then
        show_house(c, at, dt)
    end
    if c.wanted_at == nil and U.clock - c.since < REPORT_AFTER then
        return
    end
    police_tick(c, player, at, level)
    if level > 0 then
        end_alarm(c)
    end
    chase_tick(c, player, level)
    local dest = c.dest
    if dest == nil then
        return
    end
    local people = living(c)
    if not c.planned and distance(at, dest) < PLAN_AHEAD and people[1] ~= nil then
        c.planned = true
        Fare.plan_ahead(people[1].ped, dest, dest.front, nil, true)
    end
    local arrived = driver_in and at_house(c, at, dest) and all_in(c) or all_there(c, at, dest)
    if arrived and not hunted(player, level) and (c.top > 0 or not c.chased) then
        log(string.format("nobody sees them: %d stars, the nearest officer %.0f m", level, c.nearest))
        shoot(c, false)
        paid(c)
    end
end

local function drop(c: Crew)
    local at = table.find(loose, c)
    if at ~= nil then
        table.remove(loose, at)
    end
end

local function let_loose(c: Crew, phase: string)
    set_phase(c, phase)
    c.loose, c.up = true, 0
    table.insert(loose, c)
end

local function left_alone(c: Crew, player: string, dt: number): boolean
    if yes("PED::IS_PED_BEING_JACKED", "h->b", player) then
        c.dragged_at = U.clock
    end
    if not exists(c.cab) then
        return true
    elseif sits(c, player) then
        if c.back_by > 0 then
            log("the driver is back from refuelling")
        end
        c.up, c.back_by = 0, 0
    elseif Cabs.locked(c.cab) then
        if c.back_by == 0 then
            log("the cab is being refuelled: both stay seated")
        end
        c.up, c.back_by = 0, U.clock + SITS_AGAIN
    elseif U.clock > c.back_by then
        c.up += dt
    end
    return c.up > GETS_UP
end

local function on_foot(c: Crew)
    c.foot, c.foot_at, c.up, c.back_by, c.shooting = true, U.clock, 0, 0, false
    for _, p in living(c) do
        leave_group(p)
        p.follows, p.sat, p.off, p.told = true, false, 0, 0
        p.how = nil
    end
end

local function join(c: Crew, p: One, player: string)
    local own = group_for(p, player)
    if own == nil then
        return
    end
    Board.forget(p.ped)
    Walk.forget(p.ped)
    stop(p.ped)
    stand_fast(p, true)
    attribute(p.ped, LEAVES_CAR, false)
    in_group(p.ped, crew())
    may_fire(p)
    draw(p.ped)
    enter_group(c, p, own)
    p.out_at = U.clock
    log(string.format("robber %d goes along with the driver", p.n))
end

local function keep_in(c: Crew, p: One, player: string)
    local own = drivers_group(player)
    local ok, his = call("PED::GET_PED_GROUP_INDEX", "h->h", p.ped)
    if not ok or type(his) ~= "string" or own ~= nil and his == own then
        p.asks_at = U.clock + EVERY
        return
    end
    p.puts += 1
    if p.puts % 10 == 1 then
        local at, driver = position(p.ped), position(player)
        log(string.format("robber %d is no longer in the driver's group, %.0f m off: put back (%d)", p.n, if at ~= nil and driver ~= nil then distance(at, driver) else -1, p.puts))
    end
    leave_group(p)
    enter_group(c, p, group_for(p, player))
end

local function call_back(p: One, player: string, on_foot: boolean)
    local at, to = position(p.ped), position(player)
    local far = on_foot and at ~= nil and to ~= nil and distance(at, to) > FIGHTS_WITHIN
    if not far then
        hears(p)
    elseif p.member and p.low <= 0 and U.clock >= (p.back_at or 0) then
        if yes("PED::IS_PED_IN_COMBAT", "h,h->b", p.ped, NOBODY) then
            call_to(p, player)
        elseif p.back == "told" then
            p.back = "calm"
            deaf(p.ped, false)
        end
    end
end

local function team_tick(c: Crew, player: string, driver_in: boolean)
    local small = Seat.sits and not driver_in
    local next_car = if Seat.out > 0 then H.current_vehicle(player) else nil
    for _, p in living(c) do
        if not p.follows or not p.out then
            continue
        end
        local car = H.current_vehicle(p.ped)
        if car ~= nil and yes("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", p.ped, car, false, false, false) then
            local left = if Seat.inside then car ~= c.cab else c.foot and Seat.why == "foot" and (car ~= next_car or at_wheel(car, p.ped))
            if left and (speed(car) < ROLLS or U.clock - c.foot_at > BAIL_LIMIT) and U.clock - p.told > TOLD_AGAIN then
                leave_group(p)
                out_of(p, car)
            end
        elseif small then
            if p.member then
                leave_group(p)
                stop(p.ped)
                log(string.format("robber %d waits: too few seats", p.n))
            end
        elseif not p.member then
            join(c, p, player)
        elseif U.clock >= p.asks_at then
            keep_in(c, p, player)
        end
        if car ~= nil and yes("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", p.ped, false, false, false) then
            continue
        elseif driver_in and not c.foot and p.member then
            call_in(c, p, player)
        else
            call_back(p, player, c.foot and not Seat.sits)
        end
    end
end

local function driver_tick(c: Crew, player: string, dt: number, driver_in: boolean)
    if c.foot then
        if driver_in and sits(c, player) then
            c.foot = false
            for _, p in c.people do
                p.back_at = nil
            end
            log(string.format("the driver sits in a car again, %.0f s on foot", U.clock - c.foot_at))
        end
    elseif left_alone(c, player, dt) then
        log(string.format("%s (%s): the two go along", if U.clock - c.dragged_at < DRAGGED_FOR then "the driver was dragged out" else "the driver is out of the car", c.phase))
        on_foot(c)
    end
    team_tick(c, player, driver_in)
end

local function bail(c: Crew, player: string, why: string)
    c.dragged = U.clock - c.dragged_at < DRAGGED_FOR or Seat.fallen() ~= nil
    log(why)
    c.stood = 0
    for _, p in living(c) do
        p.told = 0
        leave_group(p)
        Board.forget(p.ped)
        Walk.forget(p.ped)
        Fare.back(p.ped)
    end
    Pick.cancel(c.choice)
    c.choice = nil
    let_loose(c, "bail")
end

local function bail_tick(c: Crew, dt: number)
    local slow, all = exists(c.cab) and speed(c.cab) < ROLLS, true
    c.stood += if slow then dt else 0
    for _, p in living(c) do
        if p.given then
            continue
        elseif in_cab(c, p.ped) and c.stood <= BAIL_LIMIT then
            all = false
            if slow and U.clock - p.told > TOLD_AGAIN then
                out_of(p, c.cab)
            end
            continue
        end
        local at = position(p.ped)
        local fights = c.dragged or at ~= nil and nearest_officer(at) < SHOOTS_AT
        local seated = yes("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", p.ped, false, false, false)
        log(string.format("robber %d is %s %.1f s after the driver: %s", p.n, if seated then "let go in the car" else "out", U.clock - c.since, if fights then "at the police" else "runs"))
        if fights then
            stand_fast(p, false)
            attribute(p.ped, DRIVE_BYS, false)
            deaf(p.ped, false)
            attribute(p.ped, STANDS, true)
            in_group(p.ped, crew())
            draw(p.ped)
            fire_at_police(p.ped)
        else
            in_group(p.ped, p.group)
            ordinary(p)
            Mind.flee(p.ped)
        end
        p.given = true
        Fare.own(p.ped)
    end
    if all then
        for _, p in c.people do
            give_back(p)
        end
        drop(c)
    end
end

local function go_in(c: Crew)
    local dest = c.dest :: Pick.Place
    local people = living(c)
    for _, p in c.people do
        if table.find(people, p) == nil then
            give_back(p)
        end
    end
    if #people == 0 then
        return
    end
    local g = Group.new(#people, c.cab)
    for i = 2, #people do
        table.insert(g.mates, { ped = people[i].ped } :: any)
    end
    Fare.release(people[1].ped, c.cab, dest.front, nil, true, dest.no_way_in)
    if #people > 1 then
        Group.part(g, people[1].ped, "release", { door = dest.front, home = true, no_way_in = dest.no_way_in }, false)
    end
end

local function wipe(c: Crew, player: string)
    local there: { string } = {}
    for _, ped in c.both do
        if exists(ped) then
            table.insert(there, ped)
        end
    end
    log(string.format("wiped: %d stars, crimes %s, %d of the robbers there", stars(player),
        tostring(yes("LAW::_HAS_ENTITY_CRIMES_FOR_FACTION", "h,u32,b->b", player, LAW, false)), #there))
    call("PLAYER::CLEAR_PLAYER_WANTED_LEVEL", "h->", player)
    call("LAW::_ABSOLVE_PED_RECOGNITION", "h,u32,h->", player, LAW, NOBODY)
    if yes("LAW::IS_LAW_INCIDENT_ACTIVE", "h,i32,b->b", player, 0, false) then
        local id = number_of("LAW::_GET_WANTED_INCIDENT_FOR_PED", "h,i32,b->i32", player, 0, false)
        if id >= 0 then
            call("MISC::DELETE_INCIDENT", "i32->", id)
        end
    end
    call("LAW::_ABSOLVE_PED_CRIMES", "h,i32,h->", player, 0, NOBODY)
    if exists(c.cab) then
        call("LAW::_ABSOLVE_PED_CRIMES", "h,i32,h->", c.cab, 0, NOBODY)
    end
    for i, car in c.cars do
        if car ~= c.cab and exists(car) and table.find(c.cars, car) == i then
            call("LAW::_ABSOLVE_PED_CRIMES", "h,i32,h->", car, 0, NOBODY)
        end
    end
    call("LAW::_CLEAR_CRIME_RECORD_FOR_PED", "h,b->", player, true)
    call("LAW::_CLEAR_CRIME_RECORD_FOR_PED", "h,b->", player, false)
    call("LAW::_DISCARD_CRIMES_OF_PED", "h->", player)
    call("LAW::_CLEAR_PED_LAW_RECORDS_FOR_FACTION", "h,u32,i32,i32->", player, LAW, 0, 1)
    for _, ped in there do
        call("LAW::_ABSOLVE_PED_CRIMES", "h,i32,h->", ped, 0, NOBODY)
    end
end

local function at_once(c: Crew): boolean
    return c.paid == true or c.quit == true or c.failed == true
end

local function heat_tick()
    local c, player = heat, H.player_ped()
    if c == nil or player == nil or Seat.fallen() ~= nil then
        return
    end
    if not at_once(c) then
        track(c, player, stars(player))
        if c.chased then
            return
        end
    end
    heat = nil
    wipe(c, player)
end

function M.heat(): boolean
    return heat ~= nil
end

function M.forget_heat()
    if heat ~= nil then
        heat = nil
        log("what the police have is not wiped any more")
    end
end

function M.wanted(): boolean
    local player = H.player_ped()
    return heat ~= nil or player ~= nil and stars(player) > 0
end

local function is_down(c: Crew, p: One): boolean
    if p.sat then
        return false
    end
    local health = number_of("ENTITY::GET_ENTITY_HEALTH", "h->i32", p.ped)
    return health >= 0 and health <= DOWN_AT and not yes("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", p.ped, c.cab, true, false, false)
end

function M.step(c: Crew, dt: number, driver_in: boolean): (string?, string?)
    local player = H.player_ped()
    if player == nil then
        return nil
    elseif c.phase == "in" or c.phase == "flight" then
        driver_tick(c, player, dt, driver_in)
    end
    local walks = c.foot or c.phase == "come" and not Seat.inside
    local at = position(if walks then player else c.cab)
    if at == nil then
        return nil
    end
    local canceled = Text.get(Text.TRIP_CANCELED)
    local left = 0
    for _, p in c.people do
        if not p.dead then
            local killed = dead(p)
            p.low = if not killed and c.phase ~= "out" and is_down(c, p) then p.low + dt else 0
            if killed or p.low > DOWN_FOR then
                p.dead = true
                leave_group(p)
                stand_fast(p, false)
                Board.forget(p.ped)
                Walk.forget(p.ped)
                log(if killed then string.format("robber %d is dead (%s), cause %08X", p.n, c.phase, number_of("PED::GET_PED_CAUSE_OF_DEATH", "h->u32", p.ped) % 0x100000000)
                    else string.format("robber %d is down (%s), health %d: not waited for", p.n, c.phase, number_of("ENTITY::GET_ENTITY_HEALTH", "h->i32", p.ped)))
            end
        end
        left += if p.dead then 0 else 1
    end
    if #c.people > 0 and left == 0 and c.phase ~= "out" and (#c.people == 2 or c.phase ~= "come") then
        log("none of the robbers is left")
        if c.phase == "come" and c.storm == nil then
            return "lost", canceled
        end
        return "failed", nil
    end
    local v = if walks then 0 else speed(c.cab)

    if c.phase == "come" then
        local d = distance(at, c.pickup)
        if c.storm == nil and U.clock - c.since > WAITS then
            log(string.format("%.0f m short after %d s: the robbers are gone", d, WAITS))
            return "lost", string.format("%s: %s", canceled, Text.get(Text.TOO_LATE))
        elseif c.arrived == nil and d < ARRIVED then
            c.arrived = U.clock
            log(string.format("at the shop after %.0f s, %s, %s", U.clock - c.since, since_let_go(c), if c.police_at ~= nil then string.format("the police %.1f s before", U.clock - c.police_at :: number)
                else "no police yet"))
        end
        seek_tick(c, at, dt)
        room_tick(c, d)
        settle(c, d)
        clothes_tick(c, dt, d)
        fit_tick(c, dt)
        local made = #c.people + #c.fitting
        if c.make.phase == "find" or made < 2 and c.indoors ~= nil and d <= MADE_AT then
            make_tick(c, dt, false)
        elseif made == 0 and c.indoors == nil and c.pickup.inside ~= nil and c.early < EARLY_TRIES then
            make_tick(c, dt, true)
        end
        held_tick(c, d)
        alarm_tick(c, at)
        if c.alarm_at ~= nil and d < POLICE_NEAR then
            look_round(c, at, 0)
        end
        for _, p in c.people do
            fall_tick(c, p, dt)
        end
        doors_tick(c, d)
        local waited = if c.arrived ~= nil then U.clock - (c.arrived :: number) else 0
        if waited > NOBODY_COMES and #c.people == 0 then
            log("nobody could be made at the shop")
            return "lost", canceled
        end
        local comes = Seat.why == "foot"
        local stands = (driver_in or comes) and v < COMES and math.min(d, distance(at, c.starts[1])) < NEAR
        has_to_stand(stands and driver_in)
        c.stood = if stands then c.stood + dt else 0
        fires_out(c, d)
        storm_tick(c, at, v, d, dt, driver_in or comes)
        if (#c.people == 2 or #c.people == 1 and waited > NOBODY_COMES) and stands and one_out(c) and (comes or they_come(c)) then
            if comes then
                log("the driver is there on foot: the two go along")
                set_phase(c, "in")
                on_foot(c)
            end
            Line.off("leg")
            Marks.clear()
        end
        return nil
    end

    local behind = if c.phase == "flight" or c.phase == "in" and c.foot_at > 0 then left_behind(c, at) or all_strayed(c, at, dt) else nil
    if behind ~= nil then
        bail(c, player, behind)
        return "failed", nil
    end

    if c.phase == "in" then
        for _, p in living(c) do
            if not (p.follows and p.out) then
                fall_tick(c, p, dt)
            end
        end
        if all_out(c) then
            give_room(c)
        else
            doors_tick(c, distance(at, c.pickup))
            come_out(c, dt)
        end
        local all = not c.foot and not aboard_tick(c, dt)
        local waited_for = false
        for _, p in living(c) do
            waited_for = waited_for or outside(c, p) or c.foot_at > 0 and not p.sat
        end
        has_to_stand(waited_for and driver_in)
        alarm_tick(c, at)
        look_round(c, at, 0)
        seek_tick(c, at, dt)
        if all then
            quiet(c)
            call("VEHICLE::SET_TAXI_LIGHTS", "h,b->", c.cab, false)
            c.chased = true
            set_phase(c, "flight")
        elseif c.foot_at > 0 then
            return nil
        elseif distance(at, c.starts[1]) > LOST_AT then
            log("the robbers did not get in: the cab is off without them")
            return "failed", nil
        elseif U.clock - c.since > BOARD_LIMIT then
            log("the robbers did not get in")
            return "lost", canceled
        end
        return nil
    end

    if c.phase == "out" then
        local still = false
        for _, p in living(c) do
            if in_cab(c, p.ped) then
                still = true
                if U.clock - p.told > TOLD_AGAIN and v < ROLLS then
                    out_of(p, c.cab)
                end
            end
        end
        Board.stop_line(still and driver_in, v)
        if still and U.clock - c.since < OUT_LIMIT then
            return nil
        end
        log(string.format("%s %.1f s after the stop", if still then "NOT all out" else "all out", U.clock - c.since))
        for i, p in living(c) do
            in_group(p.ped, p.group)
            call("TASK::TASK_TURN_PED_TO_FACE_ENTITY", "h,h,i32,f32,f32,f32->", p.ped, player, -1, -1.0, -1.0, -1.0)
            if i == 1 then
                Voice.say(p.ped, THANKS, 0, player)
            end
        end
        let_loose(c, "split")
        return "done", nil
    end

    c.driven, c.aboard = c.driven + v * dt, c.aboard + dt
    local waits = not c.foot and aboard_tick(c, dt)
    if waits and driver_in then
        has_to_stand(true)
    else
        Board.stop_line(false, v)
    end
    if c.foot or waits then
        c.again, c.leg_until = true, 0
        Line.off("leg")
    elseif c.again and c.dest ~= nil then
        c.again, c.leg_until = false, 0
        if not c.chased then
            M.leg(c, true)
        end
    end
    flight_tick(c, player, at, stars(player), dt, driver_in)
    return nil
end

function M.part(c: Crew)
    end_alarm(c)
    if c.let_go == nil and c.suspect ~= nil and exists(c.suspect) then
        call("LAW::_ABSOLVE_PED_CRIMES", "h,i32,h->", c.suspect, 0, NOBODY)
    end
    Pick.cancel(c.choice)
    c.choice = nil
    Line.off("lose")
    quiet(c)
    if c.make.phase == "find" then
        c.make.t = 0
        table.insert(strays, c.make)
        if c.make.clothes ~= nil then
            Covered.release(c.make.clothes)
        end
        c.make = { phase = "ask", t = 0, wait = 0, before = {}, used = {}, n = 0 }
    end
    for _, w in c.clothes do
        Covered.release(w)
    end
    for _, f in c.fitting do
        Covered.release(f.clothes)
        delete(f.ped)
    end
    c.clothes, c.fitting = {}, {}
    c.gone = true
    give_room(c)
    for _, p in c.people do
        if p.dead or dead(p) then
            give_back(p)
        end
    end
    if c.let_go ~= nil or c.wanted_at ~= nil then
        heat = c
        log("the ride is over: what the police have is wiped " .. if at_once(c) then "there and then" else "once they have lost the driver")
    end
    local player, fallen = H.player_ped(), Seat.fallen()
    if c.phase == "flight" and not c.loose and player ~= nil
        and (fallen ~= nil or not sits(c, player) or yes("ENTITY::IS_ENTITY_DEAD", "h->b", c.cab)) then
        bail(c, player, if fallen ~= nil then "the driver is " .. fallen else "the ride is over on the way")
    end
    if c.loose then
        give_group()
        return
    end
    shoot(c, false)
    for _, p in c.people do
        if p.given then
            continue
        end
        Board.forget(p.ped)
        Walk.forget(p.ped)
        if p.indoors and p.sent == nil then
            delete(p.ped)
            continue
        end
        Fare.back(p.ped)
        stop(p.ped)
        in_group(p.ped, p.group)
        ordinary(p)
        attribute(p.ped, LEAVES_CAR, true)
        Fare.release(p.ped, c.cab, nil, nil, nil, nil, true)
    end
    give_group()
    c.people = {}
end

function M.loose(): boolean
    return #loose > 0
end

function M.tick(dt: number)
    Text.tick()
    Covered.tick()
    for i = #strays, 1, -1 do
        local m = strays[i]
        m.t += dt
        local ped = born_of(m)
        if ped ~= nil then
            delete(ped)
        end
        if ped ~= nil or m.t > FIND_LIMIT then
            table.remove(strays, i)
        end
    end
    heat_tick()
    for _, c in table.clone(loose) do
        if c.phase == "bail" then
            bail_tick(c, dt)
        elseif U.clock - c.since > THANKS_FOR then
            go_in(c)
            drop(c)
        end
    end
end

function M.forget()
    Covered.forget()
end

function M.let_all_go()
    if holding ~= nil then
        lift(holding)
    end
    Text.give_back()
    Covered.let_all_go()
    for _, c in loose do
        for _, p in c.people do
            pcall(give_back, p)
        end
    end
    give_group()
    loose, strays, heat = {}, {}, nil
end

return M
