--!strict
-- A shift and its rides: one fare after another, from the pickup to the stop.

local H = require("vise_helpers")
local Pick = require("ober_pick")
local Peds = require("ober_peds")
local Cabs = require("ober_cabs")
local Board = require("ober_board")
local Fare = require("ober_fare")
local Walk = require("ober_walk")
local Nav = require("ober_nav")
local Donor = require("ober_donor")
local Pay = require("ober_pay")
local Text = require("ober_text")
local Marks = require("ober_marks")
local Voice = require("ober_voice")
local Mind = require("ober_mind")
local Stats = require("ober_stats")
local Doors = require("ober_doors")
local Spot = require("ober_spot")
local Line = require("ober_line")
local Seat = require("ober_seat")
local Offer = require("ober_offer")
local Hands = require("ober_hands")
local Exit = require("ober_exit")
local Bench = require("ober_bench")
local Rush = require("ober_rush")
local Person = require("ober_person")
local Group = require("ober_group")
local Stops = require("ober_stops")
local Getaway = require("ober_getaway")
local Team = require("ober_team")
local U = require("ober_util")

local call, log, hud, handle_buffer = U.call, U.log, U.hud, U.handle_buffer
local distance, position, speed, exists, model_of = U.distance, U.position, U.speed, U.exists, U.model_of

local M = {}

-- A shuffled deck of bands: declines run through every length, and no length comes many times in a row.
type Band = { cards: number, lo: number, hi: number }
local RIDE_BANDS: { Band } = {
    { cards = 4, lo = Pick.RIDE_MIN, hi = 2000 },
    { cards = 4, lo = 2000, hi = 3500 },
    { cards = 3, lo = 3500, hi = Pick.RIDE_MAX },
}
local deck: { Band } = {}
-- Only the ride planned ahead while another one runs can be a rush ride: skipping through offers never brings one.
local RUSH_SHARE = 3 / 10
local SPAWN_RANGE = 150
local SHOW_FARE = 40
local BOARD_RANGE = 40
-- Stops keep 25 m from a crossing's centre: within this range the cab stands clear of it.
local ARRIVE_RANGE = 9
local STOPPED = 1.0 -- m/s
local COMES_RANGE, COMES_SPEED, COMES_OVER = 25, 10.0, 14.0
local CREEPS_SAID = 3
-- A fare on the phone needs some seconds to put it away.
local PHONE_AWAY = 45
local HAIL_SHARE, HAIL_FAR = 0.5, 40
-- A tip of this share of the highest tip or more is thanked; below it, and without a tip, the driver says goodbye.
local THANKS_SHARE = 0.5
local BYE_GAP = 0.3
local BACK_SHARE = 0.5
-- Phone states that play well on a seated fare; cars only (on a motorbike the game takes none). A fare with
-- a phone in hand does not move to the radio, so the phone gets its part of the ride and no more.
local PHONE_SHARE, PHONE_LOOKS, PHONE_STOP = 0.5, { 0, 15, 6, 1, 17 }, 80
-- No phone on a ride expected shorter than this; else out at this share of its expected seconds of driving,
-- unless the stop is within PHONE_ROOM by then.
local PHONE_MIN_RIDE, PHONE_FROM, PHONE_TO, PHONE_ROOM = 60, 0.5, 0.7, 300
-- Share of phone fares who keep it and get in with it: such a phone is theirs, nothing is asked of it. Once the
-- game reports none for PHONE_GONE s the ride's plan holds again, PHONE_PAUSE s of driving later at the earliest.
local PHONE_KEEP, PHONE_GONE, PHONE_PAUSE = 0.5, 2, 20
-- The session's pace (route metres over seconds of driving) estimates a ride's time, weighed against PACE_START
-- as if PACE_PRIOR seconds had been driven at it.
local PACE_START, PACE_PRIOR, PACE_MIN, PACE_MAX = 20, 120, 10, 30
local pace_m, pace_s = 0, 0
-- A cab that stands this long with the fare aboard loses the ride; at STAND_WARN the line says where to again.
local STAND_LIMIT, STAND_WARN = 60, 40
-- With the driver out the fare's events are free. A fare who leaves the cab then, this soon after, or fleeing
-- or fighting, is the game's: the ride is over.
local LOOSE_MEMORY = 5
local last_answer: number? = nil
-- Two lines that answer each other start this far apart: close together, never a pause between them.
local TALK_GAP_MIN, TALK_GAP_MAX = 0.4, 1.0
local HELLO_TALK = 0.5
-- Within 10 s of the fare's greeting the game's rules give the driver a remark on them instead of the answer.
local HAIL_MEMORY = 10.5
local WAITS_SECONDS, WAITS_METRES = 120, 50
local LAPSES = 300
local FIRST_FARE_DELAY = 3
local FIND_LIMIT = 5
local SEARCH_SAID = 4
local SPAWN_TRIES = 3
local RETRY_EVERY = 2
local BOARD_LIMIT = 30
-- Planned only near the stop: from farther off the cab's halt and the walk's start are not known yet.
local PLAN_AHEAD = 20
local LEAVE_LIMIT = 10
-- At a stop on the way the ride goes on at the latest this long after all are out, their door shut or not.
local DOOR_LIMIT = 2
local PAID_SECONDS = 7
-- A moment of slow rolling is no stop: the fare would step onto the road.
local STANDS_SECONDS, STANDS_NEAR = 1, 12
local SPOT_LEFT = 4
local UPPER_FLOOR = Spot.UPPER_FLOOR
local SOURCE_RANGE = 120
local PASSENGER_DOORS = Fare.PASSENGER_DOORS

type Point = { x: number, y: number, z: number }
type Place = Pick.Place
type Turn = Voice.Turn

type Job = {
    phase: string,
    cab: string,
    pickup: Place,
    spot: Point?,
    spawn_at: Point?,
    spot_cand: Point?,
    spot_ask: number?,
    spot_cleared: string?,
    on_phone: boolean?,
    phone_away: boolean?,
    phone_ride: boolean?,
    phone_out: boolean?,
    phone_over: boolean?,
    phone_at: number?,
    phone_look: number?,
    keeps_phone: boolean?,
    phone_kept: boolean?,
    kept_gone: number?,
    rolled: number?,
    stood: number?,
    driven: number?,
    aboard: number?,
    stand_warned: boolean?,
    loose: boolean?,
    loose_at: number?,
    short: number?,
    seats_at: number?,
    another: boolean?,
    carless: number?,
    lapsed: boolean?,
    locked: boolean?,
    lock_read: number?,
    walking: boolean,
    comes: boolean?,
    creeps: number?,
    creeps_said: boolean?,
    left: boolean?,
    no_way_rolled: boolean?,
    begun: boolean?,
    unwaiting: boolean?,
    unwait_at: number?,
    hails: boolean?,
    hailed: boolean?,
    hailed_at: number?,
    noticed: boolean?,
    door_after: Pick.Door?,
    yard_after: Pick.Yard?,
    home_after: boolean?,
    no_way_after: boolean?,
    shown: boolean?,
    walk_planned: boolean?,
    spot_said: boolean?,
    dest: Place?,
    fare: string?,
    model: string?,
    source: string?,
    before: { [string]: boolean }?,
    route_m: number?,
    choice: Pick.Choice?,
    wish: number?,
    band_lo: number?,
    band_hi: number?,
    dest_tries: number?,
    dest_marked: boolean?,
    dest_retry_at: number?,
    doors_at: number?,
    danger_t: number?,
    runs: number?,
    danger_at: number?,
    nobody_said: boolean,
    timer: number,
    tries: number,
    held_at: number?,
    waiting_said: boolean,
    unseated: number,
    seats: { number }?,
    closest: number,
    stuck: number,
    beside: number?,
    on_seat: number?,
    side: string?,
    around: number?,
    round: number?,
    across: boolean?,
    behind: number?,
    no_way: boolean?,
    still: number?,
    seat: number?,
    approach: boolean?,
    approached: boolean?,
    rush: boolean?,
    along_at: number?,
    was_out: boolean?,
    out_told: number?,
    member: string?,
    member_at: number?,
    up: number?,
    fuels_until: number?,
    -- several people: the others beside `fare` (ober_group), until when `fare` lets those who go round the cab set out first,
    -- and which of the others the mark is on
    group: Group.Group?,
    hold_until: number?,
    awaited: string?,
    -- several stops (ober_stops): `dest` is the next one, `outs` who gets out there, `leaves` those told to at the last one and still in
    -- the cab, `out_since` when all of them were out. `fare` is always one of the last stop.
    stops: Stops.Chain?,
    outs: { string }?,
    leaves: { string }?,
    out_since: number?,
    crew: Getaway.Crew?,
}

local job: Job? = nil
local NEXT_DELAY = 6
local NEXT_AFTER_DROP = 1.5
local NEXT_AFTER_FAIL = 9
-- Added to NEXT_AFTER_DROP or NEXT_AFTER_FAIL, and once the driver sits again after a ride that ended with
-- them out: an offer never comes at a fixed moment nor the instant the driver sits down. After a drop-off it
-- counts once more from the end of the stop's goodbye: the ride ends before the fare is out of the cab and speaks.
local NEXT_MORE_MIN, NEXT_MORE_MAX = 1, 2
local function next_more(): number
    return NEXT_MORE_MIN + math.random() * (NEXT_MORE_MAX - NEXT_MORE_MIN)
end
local UNSEATED_LIMIT = 2
local DEST_RETRY_WAIT = 3
-- A ride planned whole before it is offered: a pickup near the cab, then its destination from the pickup (with a
-- checked route: its length is what the offer shows and what the fare pays for).
-- `floor`: the way to the pickup, where the ride's band had to be raised to it. `rush`: a rush ride, `limit` the
-- seconds its offer named. `stops`: a ride with several stops, `dest` the search for the next one, once done the last stop and the whole
-- way.
type Plan = { pick: Pick.Choice, dest: Pick.Choice?, wide: boolean, wish: number, lo: number, hi: number,
    floor: number?, done: boolean, people: number?, rush: boolean?, limit: number?, stops: Stops.Chain?, crew: boolean? }
-- `choosing`: the next ride, planned from the destination while a ride runs, or from the cab between rides.
-- `offered`: a ride offered to the player by its destination (ober_offer), `alt`: the next one, planned while it shows;
-- after a decline the next offer waits until `offer_at` (`ready` holds it meanwhile), so hammering Decline does not
-- spin through the town. `searching`: seconds without a ride found. `away`: the driver was out of the cab between rides.
-- `parting`: when the last ride ended at its stop, until the goodbye there is over.
type Shift = { cab: string?, full: boolean?, empty_at: number?, next_at: number?, choosing: Plan?, offered: Plan?, alt: Plan?, ready: Plan?,
    offer_at: number?, searching: number?, stop: Place?, away: boolean?, parting: number?, seats_at: number?,
    hands_until: number?, donors: number, again_at: number? }
local DECLINE_PAUSE = 3
local shift: Shift? = nil
local dismissed: string? = nil
local dismissed_words: string? = nil
-- A seat reads taken for about 2 s after its ped begins to get out: after a ride's end the seats are not asked before
-- the fare is well out of the cab.
local SEATS_EVERY, SEATS_AFTER_STOP = 1, 5

local function plan_cancel(p: Plan?)
    if p ~= nil then
        Pick.cancel(p.pick)
        Pick.cancel(p.dest)
    end
end

local function planned(p: Plan?): (Place?, Place?, number?)
    if p ~= nil and p.done and p.crew then
        return p.pick.result, nil, nil
    end
    if p == nil or not p.done or p.dest == nil then
        return nil, nil, nil
    end
    local d = p.dest :: Pick.Choice
    if d.result == nil or d.length == nil then
        return nil, nil, nil
    end
    return p.pick.result, d.result, d.length
end

local function held(j: Job?): boolean
    if j == nil then
        return false
    elseif j.crew ~= nil then
        return j.crew.phase ~= "come" and not j.crew.foot
    elseif j.phase == "along" then
        return false
    elseif j.phase == "wait" then
        return j.dest ~= nil or (j.begun == true and j.group ~= nil and Group.aboard(j.group))
    end
    return j.phase ~= "pickup" and j.phase ~= "find"
end

local function lost(cab: string): string?
    if not exists(cab) then
        return "gone from the world"
    end
    local okd, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", cab)
    return if okd and dead then "destroyed" else nil
end

local function cab_light(cab: string, free: boolean)
    call("VEHICLE::SET_TAXI_LIGHTS", "h,b->", cab, free)
end

local function survey_doors(what: string, p: Place)
    local kind = if p.door ~= nil then "door" elseif p.home then "mailbox" else "entrance"
    Doors.survey(string.format("%s %s (%s)", what, p.name, kind), p.door or p.front or p)
end

local function offline_text(): string
    return Text.get(Text.TRIP_CANCELED)
end

local function death_of(fare: string): string
    local oks, src = call("PED::GET_PED_SOURCE_OF_DEATH", "h->h", fare)
    local okc, cause = call("PED::GET_PED_CAUSE_OF_DEATH", "h->u32", fare)
    local who = "unknown"
    if oks and type(src) == "string" and exists(src) then
        local okp, isped = call("ENTITY::IS_ENTITY_A_PED", "h->b", src)
        local okv, isveh = call("ENTITY::IS_ENTITY_A_VEHICLE", "h->b", src)
        who = if src == H.player_ped() then "the player" elseif okp and isped then "a ped " .. Peds.describe(src)
            elseif okv and isveh then "a vehicle" else "an object"
    end
    return string.format("by %s, cause %08X", who, if okc and type(cause) == "number" then cause else 0)
end

local function phone_off(j: Job)
    if j.phone_out and j.fare ~= nil and exists(j.fare) then
        call("MOBILE::_DESTROY_MOBILE_PHONE_FOR_PED", "h,b,b->", j.fare, false, false)
        log("the fare puts the phone away")
    end
    j.phone_out, j.phone_over = false, true
end

local function pace(): number
    return math.clamp((PACE_START * PACE_PRIOR + pace_m) / (PACE_PRIOR + pace_s), PACE_MIN, PACE_MAX)
end

local function has_phone(ped: string): (boolean, number)
    local ok, state = call("MOBILE::_GET_MOBILE_PHONE_STATE_FOR_PED", "h->i32", ped)
    local n = if ok and type(state) == "number" then state else -1
    return n >= 0 and n < 0x80000000, n
end

local function ride_begins(j: Job)
    j.rolled, j.stood, j.stand_warned = 0, 0, nil
    if j.phone_kept and j.fare ~= nil then
        local _, state = has_phone(j.fare)
        log(string.format("the fare brought the phone from the kerb: the game reports phone state %d on the seat", state))
    end
    if not j.phone_ride or j.phone_over then
        return
    end
    local seconds = (j.route_m or 0) / pace()
    if Cabs.is_bike(j.cab) or seconds < PHONE_MIN_RIDE then
        j.phone_over = true
        log(string.format("no phone on this ride: about %.0f s at %.1f m/s%s", seconds, pace(), if seconds < PHONE_MIN_RIDE then "" else ", a motorbike"))
        return
    end
    j.phone_at = seconds * (PHONE_FROM + math.random() * (PHONE_TO - PHONE_FROM))
    j.phone_look = PHONE_LOOKS[math.random(#PHONE_LOOKS)]
    log(string.format("the phone's plan: a ride of about %.0f s at %.1f m/s, phone state %d after %.0f s of driving", seconds, pace(),
        j.phone_look :: number, j.phone_at :: number))
end

local function phone_tick(j: Job, fare: string, dt: number, to_stop: number)
    if j.phone_kept then
        if has_phone(fare) then
            j.kept_gone = nil
            return
        end
        j.kept_gone = (j.kept_gone or 0) + dt
        if (j.kept_gone :: number) < PHONE_GONE then
            return
        end
        j.phone_kept = nil
        log(string.format("the phone the fare brought is away after %.0f s of driving", j.rolled or 0))
        if j.phone_at ~= nil then
            j.phone_at = math.max(j.phone_at :: number, (j.rolled or 0) + PHONE_PAUSE)
        end
    end
    if not j.phone_ride or j.phone_over then
        return
    end
    if to_stop < PHONE_STOP then
        phone_off(j)
        return
    end
    if j.phone_out or j.phone_at == nil or (j.rolled or 0) < (j.phone_at :: number) or Voice.busy() then
        return
    end
    if to_stop < PHONE_ROOM then
        j.phone_over = true
        log(string.format("no phone any more: %.0f m to the stop when its time came", to_stop))
        return
    end
    -- ped, unused, phone state, time (none), flag, phone model (default), flag
    call("MOBILE::_CREATE_MOBILE_PHONE_FOR_PED", "h,i32,i32,f32,b,u64,b->", fare, 0, j.phone_look :: number, -1.0, false, 0, false)
    j.phone_out = true
    log(string.format("the fare takes the phone out (state %d) after %.0f s of driving", j.phone_look :: number, j.rolled or 0))
end

local function no_run(j: Job)
    if j.runs ~= nil then
        j.runs = nil
        local people = if j.group ~= nil then Group.others(j.group) else {}
        table.insert(people, j.fare :: string)
        for _, ped in people do
            Fare.frighten(ped, nil)
            Walk.hurry(ped, false)
        end
    end
end

local function no_member(j: Job)
    if j.member ~= nil then
        Team.remove(j.member :: string)
        j.member = nil
    end
end

-- `who`: the one who was dragged out or left by themselves, when it may be another than `fare`.
local function end_job(text: string?, failed: boolean?, fled: boolean?, dragged: boolean?, angry: boolean?, own: boolean?, who: string?)
    local j = job
    if j == nil then
        return
    end
    phone_off(j)
    no_member(j)
    if j.along_at ~= nil then
        Team.give_back()
    end
    Marks.clear_all()
    Line.off("leg")
    Line.off("stop")
    Line.off("full")
    Pick.cancel(j.choice)
    Pay.cancel()
    Rush.stop()
    Nav.drop(j.spot_ask)
    Spot.release()
    if j.crew ~= nil then
        Getaway.part(j.crew)
    end
    if failed and not fled and not j.lapsed and j.fare ~= nil then
        if angry then
            Voice.say(j.fare, if math.random() < 0.5 then Voice.FARE_FURIOUS else Voice.FARE_FURIOUS_TOO, 0, H.player_ped())
        else
            Voice.say(j.fare, Voice.FARE_CANCELLED)
        end
        Voice.say(H.player_ped(), Voice.DRIVER_CANCELLED, 1.5)
    end
    if j.fare ~= nil then
        no_run(j)
        Board.forget(j.fare :: string)
        Walk.forget(j.fare :: string)
        Exit.forget(j.fare :: string)
        Bench.forget(j.fare :: string)
        local other = who ~= nil and who ~= j.fare
        local inside = false
        if j.group ~= nil and who ~= j.fare then
            local oki, yes = call("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", j.fare, j.cab, false, false, false)
            inside = oki and yes == true
        end
        if dragged and not other then
            Fare.dragged(j.fare :: string, j.cab)
        elseif own and not other then
            Fare.own(j.fare :: string)
        elseif fled and not inside then
            Fare.flee(j.fare :: string)
        else
            -- The last two: the ride broke off on the way; a rush ride's fare runs.
            Fare.release(j.fare :: string, j.cab, j.door_after, j.yard_after, j.home_after, j.no_way_after, j.phase ~= "leave",
                j.rush and j.phase == "leave", if j.group ~= nil then Group.lead_waits(j.group, j.fare :: string) else nil)
        end
    end
    local g = j.group
    if g ~= nil then
        -- a fare who was dragged out goes their own way
        local lead = if dragged and (who == nil or who == j.fare) then nil else j.fare
        if who ~= nil and who ~= j.fare then
            Group.remove(g, who :: string)
            if dragged then
                Fare.dragged(who :: string, j.cab)
            elseif own then
                Fare.own(who :: string)
            else
                Fare.flee(who :: string)
            end
        end
        Group.part(g, lead, if own then "own" elseif fled then "flee" else "release", { door = j.door_after, yard = j.yard_after,
            home = j.home_after, no_way_in = j.no_way_after, stranded = j.phase ~= "leave" }, j.phase == "leave" and j.dest ~= nil
            and (j.dest :: Place).hangs == true)
    end
    if exists(j.cab) then
        cab_light(j.cab, true)
    end
    job = nil
    if text ~= nil then
        Line.note(text, failed)
    end
    local sh = shift
    if sh ~= nil then
        if j.crew ~= nil and sh.cab ~= nil and lost(sh.cab :: string) == nil and not Cabs.takes(sh.cab :: string) then
            sh.cab = nil
        end
        if failed then
            -- Planned from a destination the cab never reached.
            plan_cancel(sh.choosing)
            sh.choosing = nil
        end
        sh.again_at = nil
        sh.next_at = U.clock + (if failed then NEXT_AFTER_FAIL else NEXT_AFTER_DROP) + next_more()
        sh.parting = if failed then nil else U.clock
        sh.empty_at = U.clock + SEATS_AFTER_STOP
        sh.seats_at, sh.full = sh.empty_at, nil
    end
end

local function stop_shift(text: string?, failed: boolean?, by_hand: boolean?)
    if shift == nil and job == nil then
        return
    end
    if shift ~= nil then
        local sh = shift :: Shift
        plan_cancel(sh.choosing)
        plan_cancel(sh.alt)
        plan_cancel(sh.ready)
        Offer.stop()
        Marks.clear_all()
    end
    local j = job
    if j ~= nil and j.crew ~= nil then
        j.crew.quit = by_hand
    end
    end_job(nil, failed)
    Donor.release()
    shift = nil
    Line.clear()
    if text ~= nil then
        Line.note(text, true)
    end
end

local function getaway_failed(j: Job)
    if (j.crew :: Getaway.Crew).paid then
        end_job(nil)
        return
    end
    (j.crew :: Getaway.Crew).failed = true
    end_job(nil, true)
    dismissed = "the getaway ride has failed"
    dismissed_words = Text.ride_failed()
end

-- A fare lives there (open grounds count as houses in the data, but have a name): they have the key, and it is their lot.
local function own_house(p: Place): boolean
    return p.home == true and (p.label or 0) == 0
end

local ENTER_RUN = 2.0
local function pace_of(j: Job): number?
    return if j.rush then 2 else nil
end

local CALM_AFTER = 8
local function run_to_cab(j: Job, fare: string, from: Point?)
    j.danger_at = U.clock
    if j.runs ~= nil then
        return
    end
    j.runs = U.clock
    local people = if j.group ~= nil then Group.others(j.group, true) else {}
    table.insert(people, fare)
    for _, ped in people do
        Fare.frighten(ped, from)
        Walk.hurry(ped, true)
        Board.hurry(ped)
        Bench.hurry(ped)
    end
end

local function no_rush(j: Job)
    if j.rush then
        j.rush = nil
        Pay.rush_off()
        Rush.stop()
        log("the destination is planned anew: no rush ride any more")
    end
end

-- Seen to its end once begun: dropped half-way, the fare would stand without a task.
local function keeps(j: Job): boolean
    return j.on_phone == true and j.keeps_phone == true and not Cabs.is_bike(j.cab)
end

-- Out of the waiting scenario, for whatever comes next. Once begun it is seen to its end, else the fare stands without a
-- task. A fare who keeps the phone is not taken out of it: the next task is given as they are.
local function unwait(j: Job, fare: string): boolean
    if keeps(j) then
        if not j.phone_kept then
            j.phone_kept = true
            log("the fare keeps the phone in the hand")
        end
        return true
    end
    if j.group ~= nil then
        Group.lead_off(j.group, fare)
    end
    j.unwait_at = U.clock
    j.unwaiting = not Fare.unwait(fare)
    return not j.unwaiting
end

local function in_sight(of: string, what: string): boolean
    local ok, clear = call("ENTITY::HAS_ENTITY_CLEAR_LOS_TO_ENTITY", "h,h,b,b->b", of, what, true, true)
    return ok and clear == true
end

local function is_man(ped: string): boolean
    local ok, male = call("PED::IS_PED_MALE", "h->b", ped)
    return ok and male == true
end

local function byes_for(driver: string, fare: string): { number }
    local byes: { number } = {}
    local to_man = is_man(fare)
    if to_man then
        table.insert(byes, Voice.DRIVER_BYE_MAN)
    end
    if not is_man(driver) then
        table.insert(byes, Voice.DRIVER_BYE_ANY)
        if not to_man then
            table.insert(byes, Voice.DRIVER_BYE_WOMAN)
        end
    end
    return byes
end

-- The man has no goodbye for a woman and is never silent: to her he thanks, grudgingly without a tip.
local function stop_answer(driver: string, fare: string, tip: number, fare_price: number): number
    local plain = { Voice.DRIVER_THANKS, Voice.DRIVER_THANKS_TOO }
    local lists: { { number } }
    if tip > 0 and tip >= fare_price * Pay.TIP_MAX * THANKS_SHARE then
        lists = { { Voice.DRIVER_THANKS_BIG }, plain }
    else
        local byes = byes_for(driver, fare)
        if #byes > 0 then
            lists = { byes }
        elseif tip > 0 then
            lists = { plain }
        else
            return Voice.DRIVER_THANKS_MEH
        end
    end
    for _, lines in lists do
        local fresh: { number } = {}
        for _, c in lines do
            if c ~= last_answer then
                table.insert(fresh, c)
            end
        end
        if #fresh > 0 then
            last_answer = fresh[math.random(1, #fresh)]
            return last_answer :: number
        end
    end
    -- the one goodbye the driver has for this fare was the stop before's: said again
    return lists[1][1]
end

local function back_line(fare: string?)
    local driver = H.player_ped()
    if driver ~= nil and fare ~= nil and is_man(driver) and math.random() < BACK_SHARE then
        Voice.say(driver, Voice.DRIVER_BACK, 0.5, fare)
    end
end

local function talk_gap(): number
    return TALK_GAP_MIN + math.random() * (TALK_GAP_MAX - TALK_GAP_MIN)
end

local function hail(j: Job, fare: string, cab: string, d: number)
    if not j.hails or j.hailed or j.runs ~= nil or not in_sight(fare, cab) then
        return
    end
    j.hailed, j.hailed_at = true, U.clock
    log(string.format("the fare greets the cab from %.0f m", d))
    Voice.say(Group.someone(j.group, fare), Voice.FARE_HAILS, 0, H.player_ped())
end

local function wait_on(j: Job, fare: string): string
    if j.group ~= nil then
        local at_it = Group.waits(j.group, fare, j.phone_away or j.noticed)
        j.on_phone = at_it == Group.BUSY
        return at_it
    end
    local how = Fare.wait(fare, j.phone_away or j.noticed, j.rush)
    j.on_phone = how == Fare.ON_PHONE
    return how
end

local function take_fare(j: Job, ped: string)
    j.fare = ped
    Person.take(ped)
    j.hails = math.random() < HAIL_SHARE
    j.phone_ride = not j.rush and math.random() < PHONE_SHARE
    j.keeps_phone = j.group == nil and math.random() < PHONE_KEEP
    local how_wait: string
    local spot = j.spot
    local born = position(ped)
    local up = if born ~= nil and spot ~= nil then born.z - (spot :: Point).z else 0
    if (j.spawn_at ~= nil or up > UPPER_FLOOR) and spot ~= nil
        and Walk.start(ped, spot :: Point, 0.5, false, if up > UPPER_FLOOR then 1.0 else nil, pace_of(j)) then
        j.walking = true
        how_wait = if j.spawn_at ~= nil then "walks to the spot"
            else string.format("walks down from %.1f m above the spot", up)
    else
        how_wait = wait_on(j, ped)
    end
    j.phase = "wait"
    j.timer = 0
    local model = model_of(ped)
    local fp = position(ped)
    log(string.format("fare spawned (model %s, %s, %.0f m from the spot), waits: %s", tostring(model),
        Peds.describe(ped), if fp ~= nil and spot ~= nil then distance(fp, spot) else -1, how_wait))
end

local function draw_wish(): (Band, number)
    if #deck == 0 then
        for _, b in RIDE_BANDS do
            for _ = 1, b.cards do
                table.insert(deck, b)
            end
        end
        for i = #deck, 2, -1 do
            local k = math.random(i)
            deck[i], deck[k] = deck[k], deck[i]
        end
    end
    local band = table.remove(deck) :: Band
    return band, band.lo + math.random() * (band.hi - band.lo)
end

-- The next ride, planned whole: a pickup around `from`, then its destination from the pickup, so the offer can name
-- where the ride goes and how long it is. Far from the player the road nodes may not be loaded: one start at the
-- pickup itself then.
-- `rush`: a rush ride, any length from Pick.RUSH_MIN on; it takes no card of the deck. `seats`: a ride with several stops for a cab with
-- that many of a fare's seats, from a place where people stand about together.
local function plan_ride(from: Point, rush: boolean?, seats: number?): Plan
    math.randomseed(math.floor(U.clock * 1000 + from.x * 7 + from.y * 13) + Pick.session * 7919)
    if rush then
        return { pick = Pick.pickup_choice(from, Donor.get() ~= nil), dest = nil, wide = false,
            wish = (Pick.RUSH_MIN + Pick.RIDE_MAX) / 2, lo = Pick.RUSH_MIN, hi = Pick.RIDE_MAX, done = false, rush = true }
    end
    if seats ~= nil then
        return { pick = Pick.pickup_choice(from, Donor.get() ~= nil, true), dest = nil, wide = false, wish = Pick.RIDE_MAX / 2, lo = Pick.RIDE_MIN,
            hi = Pick.RIDE_MAX, done = false, stops = Stops.new(Group.draw(seats, true)) }
    end
    local band, wish = draw_wish()
    return { pick = Pick.pickup_choice(from, Donor.get() ~= nil), dest = nil, wide = false, wish = wish,
        lo = band.lo, hi = band.hi, done = false }
end

local function getaway_plan(from: Point): Plan
    return { pick = Pick.shop_choice(from), dest = nil, wide = false, wish = 0, lo = 0, hi = 0, done = false, crew = true }
end

-- From a lot or a lane no route plans; its gate does.
local function start_from(at: Point, stop: Place): Point
    local there = distance(at, stop) < BOARD_RANGE
    return { x = at.x, y = at.y, z = at.z, gate = if there then stop.gate else nil,
        gate_m = if there then stop.gate_m else nil } :: any
end

local function ride_over_way(p: Plan, way: number?)
    if p.floor ~= nil or way == nil or way <= p.lo then
        return
    end
    p.lo = math.min(way, Pick.RIDE_MAX * 0.8)
    p.floor = p.lo
    p.hi = math.max(p.hi, p.lo * 1.4)
    p.wish = math.max(p.wish, p.lo + math.random() * (p.hi - p.lo))
    log(string.format("%.1f km to the pickup: the ride at least as long, wish %.1f km", way / 1000, p.wish / 1000))
end

-- The plan of a ride with several stops ends where its last stop is.
local function ends(p: Plan)
    local s, c = p.stops :: Stops.Chain, p.dest :: Pick.Choice
    c.result, c.length = Stops.last(s).place, Stops.length(s)
end

-- What was to be another kind of ride is an ordinary one from this pickup.
local function ordinary(p: Plan)
    local band, wish = draw_wish()
    p.rush, p.stops, p.lo, p.hi, p.wish, p.floor, p.dest = nil, nil, band.lo, band.hi, wish, nil, nil
end

-- No destination with a route from the pickup: once more at any distance, then the plan has none.
local function plan_tick(p: Plan, dt: number)
    if p.done then
        return
    end
    if not p.pick.done then
        Pick.choose_tick(p.pick, dt)
        if not p.pick.done then
            return
        end
    end
    local pickup = p.pick.result
    if pickup == nil then
        if p.stops ~= nil or p.crew then
            log(if p.crew then "no shop in reach for a getaway ride: an ordinary ride"
                else "no place where people stand about in reach: an ordinary ride")
            local o = plan_ride(p.pick.from)
            p.pick, p.stops, p.crew, p.lo, p.hi, p.wish = o.pick, nil, nil, o.lo, o.hi, o.wish
            return
        end
        p.done = true
        return
    end
    if p.crew then
        p.done = true
        return
    end
    local d = p.dest
    if d == nil then
        local q = pickup :: Place
        if p.stops ~= nil then
            p.dest = Stops.search(p.stops, q)
            return
        end
        ride_over_way(p, p.pick.length)
        if p.rush and p.pick.length == nil then
            ordinary(p)
            log(string.format("the way to the pickup %s is not known: no rush ride", q.name))
        end
        if p.rush then
            local c = Pick.destination_choice(start_from(q, q), p.wish, q, p.lo, p.hi, false, p.floor, true)
            p.dest = c
            log(string.format("a rush ride of %.1f km or more, destination planned from the pickup %s (%d starts, first %.0f m off)",
                p.lo / 1000, q.name, #c.starts, distance(c.starts[1], q)))
            return
        end
        local c = Pick.destination_choice(start_from(q, q), p.wish, q,
            if p.wide then math.max(p.wish * 0.8, p.floor or 0) else p.lo, if p.wide then p.wish * 1.2 else p.hi, p.wide, p.floor)
        p.dest = c
        log(string.format("ride wish %.1f km, destination planned from the pickup %s (%d starts, first %.0f m off)%s",
            p.wish / 1000, q.name, #c.starts, distance(c.starts[1], q), if p.wide then ", wider" else ""))
        return
    end
    local c = d :: Pick.Choice
    Pick.choose_tick(c, dt)
    if not c.done then
        return
    end
    if p.stops ~= nil then
        local how = Stops.take(p.stops, c)
        if how == "done" then
            ends(p)
            p.done = true
        elseif how == "more" then
            p.dest = nil
        else
            ordinary(p)
            log(string.format("no two stops from the pickup %s: an ordinary ride", (pickup :: Place).name))
        end
        return
    end
    if p.rush and (c.result == nil or c.length == nil) then
        -- no place a rush ride goes to has a route of its length from this pickup: an ordinary ride from it
        ordinary(p)
        log(string.format("no destination for a rush ride from the pickup %s: an ordinary ride", (pickup :: Place).name))
        return
    end
    if (c.result == nil or c.length == nil) and not p.wide then
        p.wide = true
        p.dest = nil
        return
    end
    if c.result == nil then
        log(string.format("no destination from the pickup %s: not drawn again this session", (pickup :: Place).name))
        Pick.skip(pickup :: Place)
    end
    p.done = true
end

local function start_ride(cab: string, p: Plan)
    local here = position(cab)
    local pickup = p.pick.result :: Place
    if here == nil then
        return
    end
    local free = #Cabs.free_seats(cab, nil)
    local people = if p.crew then 1 else math.clamp(p.people or 1, 1, math.max(1, free))
    log(string.format("%d people ride along, %d seats free%s", if p.crew then 2 else people, free, if p.rush then " (a rush ride)" elseif p.crew then " (a getaway ride)"
        elseif p.stops ~= nil then string.format(" (%d stops)", #(p.stops :: Stops.Chain).stops) else ""))
    job = {
        group = if people > 1 then Group.new(people, cab) else nil,
        phase = "pickup",
        cab = cab,
        pickup = pickup,
        choice = p.dest,
        wish = p.wish,
        band_lo = p.lo,
        band_hi = p.hi,
        dest_marked = true,
        timer = 0,
        tries = 0,
        waiting_said = false,
        unseated = 0,
        closest = math.huge,
        stuck = 0,
        nobody_said = false,
        walking = false,
        rush = p.rush,
        stops = p.stops,
        crew = if p.crew then Getaway.new(cab, pickup) else nil,
    }
    if shift ~= nil then
        (shift :: Shift).stop = pickup
    end
    if p.rush and p.limit ~= nil then
        Pay.rush(p.limit :: number)
    end
    cab_light(cab, true)
    log(string.format("ride at %.1f %.1f, pickup %s at %.1f %.1f %.1f", here.x, here.y, pickup.name, pickup.x,
        pickup.y, pickup.z))
    Marks.target(Marks.STYLE_PLACE, pickup, nil, Marks.NAME_PICKUP)
    Line.leg(Text.go_to(pickup, here))
end

local function begin_pickup(sh: Shift, from: Point, rush: boolean?, seats: number?)
    sh.choosing = plan_ride(from, rush, seats)
end

-- The ride after this one, planned ahead from its destination while it runs: by a draw a rush ride or one with several
-- stops, that one never twice in a row and only for a cab with two of a fare's seats (who sits in them now is on their
-- way out; how many are free is looked at when it is offered).
local function plan_ahead(sh: Shift, dest: Place)
    local cab = sh.cab :: string
    if Getaway.draws() and Getaway.fits(cab) then
        sh.choosing = getaway_plan(start_from(dest, dest))
        log("next ride planned ahead from the destination: a getaway ride")
        return
    end
    local rush = math.random() < RUSH_SHARE
    local seats: number? = nil
    if not rush and (job == nil or (job :: Job).stops == nil) and Stops.draws(RUSH_SHARE) then
        local n = #Cabs.fare_seats(cab)
        seats = if n >= 2 then n else nil
    end
    begin_pickup(sh, start_from(dest, dest), rush, seats)
    log("next ride planned ahead from the destination" .. (if rush then ": a rush ride" elseif seats ~= nil then ": one with several stops" else ""))
end

local function next_ride_tick(sh: Shift, dest: Place, dt: number)
    local p = sh.choosing
    if p ~= nil then
        plan_tick(p, dt)
        if p.done and planned(p) == nil then
            sh.choosing, sh.again_at = nil, U.clock + NEXT_DELAY
        end
    elseif sh.again_at ~= nil and U.clock >= (sh.again_at :: number) then
        sh.again_at = nil
        plan_ahead(sh, dest)
    end
end

-- At a stop the cab plans from that stop's gate: from the end of a track every route comes back empty.
local function from_cab(sh: Shift, here: Point): Point
    return if sh.stop ~= nil then start_from(here, sh.stop :: Place) else here
end

-- No route on the map: it would run from the cab, not from the pickup.
local function offer(sh: Shift, p: Plan)
    local cab = sh.cab :: string
    local here = position(cab)
    if p.crew then
        local q = p.pick.result :: Place
        if not Getaway.fits(cab, true) then
            log("no two seats are free for a getaway ride: another one")
            sh.next_at = U.clock
            return
        elseif Getaway.wanted() then
            log("no getaway ride while the police are after the driver: another one")
            sh.next_at = U.clock + NEXT_DELAY
            return
        end
        local way = math.max(p.pick.length or 0, if here ~= nil then distance(here, q) * 1.2 else 0)
        sh.offered = p
        sh.searching = nil
        Line.off("search")
        Pick.mark(q)
        log(string.format("offer: getaway ride, pickup %s at %.1f %.1f (%.1f km from the cab)", q.name, q.x, q.y, way / 1000))
        Offer.start(Text.offer_getaway(q, way), q, nil)
        if sh.alt == nil and here ~= nil then
            sh.alt = plan_ride(from_cab(sh, here))
        end
        return
    end
    local s = p.stops
    local free = #Cabs.free_seats(cab, nil)
    if s ~= nil then
        Stops.seats(s :: Stops.Chain, free)
        ends(p)
        if #(s :: Stops.Chain).stops < 2 then
            s, p.stops = nil, nil
        end
    end
    -- a rush ride is one person's: three take too long to get in
    local people = if p.rush or Cabs.is_bike(cab) then 1 elseif s ~= nil then (s :: Stops.Chain).people else Group.draw(free)
    p.people = people
    local pickup, dest, length = planned(p)
    local q, d = pickup :: Place, dest :: Place
    sh.offered = p
    sh.searching = nil
    Line.off("search")
    Pick.mark(q)
    Pick.mark(d)
    local limit = if p.rush then Pay.limit(length :: number, p.pick.length) else nil
    p.limit = limit
    log(string.format("offer: %s %.1f km to %s at %.1f %.1f, pickup %s at %.1f %.1f (%s from the cab), guests: %d",
        if limit ~= nil then string.format("rush ride (a place of kind %d, limit %.0f s)", d.rush or 0, limit)
            elseif s ~= nil then string.format("ride with %d stops for %d people", #(s :: Stops.Chain).stops, (s :: Stops.Chain).people) else "ride",
        (length :: number) / 1000, d.name, d.x, d.y, q.name, q.x, q.y,
        if p.pick.length ~= nil then string.format("%.1f km", (p.pick.length :: number) / 1000) else "?", people))
    if s ~= nil then
        for i = 1, #s.stops - 1 do
            Pick.mark(s.stops[i].place)
        end
        log("stops: " .. Stops.words(s))
    end
    -- the second mark is the next stop's, not the last one's
    Offer.start(Text.offer(q, p.pick.length, d, length :: number, limit), q,
        if s ~= nil then s.stops[1].place else d)
    if sh.alt == nil and here ~= nil then
        sh.alt = plan_ride(from_cab(sh, here :: Point))
    end
end

local function offer_tick(sh: Shift, dt: number)
    local alt = sh.alt
    if alt ~= nil then
        plan_tick(alt, dt)
    end
    local cab = sh.cab :: string
    local answer = Offer.tick(dt, Seat.sits, cab)
    if answer == nil then
        return
    end
    local p = sh.offered :: Plan
    sh.offered = nil
    if answer ~= "decline" then
        plan_cancel(alt)
        sh.alt = nil
        start_ride(cab, p)
        return
    end
    sh.offer_at = U.clock + DECLINE_PAUSE
    sh.alt = nil
    if alt ~= nil and planned(alt) ~= nil then
        sh.ready = alt
        return
    end
    sh.choosing = if alt ~= nil and not alt.done then alt else nil
    sh.next_at = U.clock
end

local function choose_pickup(sh: Shift, dt: number)
    local p = sh.choosing
    local here = position(sh.cab :: string)
    if p ~= nil and not p.done and here ~= nil and distance(here, p.pick.from) > Pick.PICKUP_MIN then
        log(string.format("the cab is %.0f m on: the next ride is looked for from here", distance(here, p.pick.from)))
        plan_cancel(p)
        p, sh.choosing = nil, nil
    end
    if p == nil then
        if here ~= nil then
            begin_pickup(sh, from_cab(sh, here))
        end
        return
    end
    plan_tick(p, dt)
    if not p.done then
        return
    end
    sh.choosing = nil
    if planned(p) == nil then
        sh.next_at = U.clock + NEXT_DELAY
        return
    end
    -- how many come goes by the free seats: not before the ones of the ride before are out of theirs
    sh.offer_at = math.max(sh.offer_at or 0, sh.empty_at or 0)
    if U.clock < (sh.offer_at or 0) then
        sh.ready = p
        return
    end
    offer(sh, p)
end

-- At a shift's start an item in the driver's hand goes at once; the phone is still on its way out of the hand for a
-- moment, hence the seconds.
local HANDS_AT_START = 6

local function offer_back(sh: Shift)
    if sh.offered ~= nil then
        Offer.stop()
        sh.ready, sh.offered = sh.offered, nil
    end
end

local function take_cab(sh: Shift)
    local j = job
    if held(j) then
        return
    end
    local why = if sh.cab ~= nil then lost(sh.cab :: string) else nil
    if why ~= nil then
        log(string.format("the car is %s, nobody of ours in it: on without one", why :: string))
        offer_back(sh)
        sh.cab = nil
        return
    end
    local cab = Seat.car
    if cab == nil or cab == sh.cab then
        return
    end
    local car, seats = Cabs.describe(cab)
    log("vehicle: " .. car)
    log("seats: " .. seats)
    offer_back(sh)
    sh.cab, sh.donors = cab, math.clamp(#Cabs.fare_seats(cab), 1, 3)
    sh.seats_at, sh.empty_at, sh.full = nil, nil, nil
    Line.off("full")
    if j ~= nil then
        log(string.format("the ride goes on in this car (%s)", if j.crew ~= nil then j.crew.phase else j.phase))
        j.cab, j.another, j.seats_at, j.still = cab, true, nil, 0
        if j.group ~= nil then
            j.group.cab = cab
        end
        if j.crew ~= nil then
            Getaway.change(j.crew, cab)
        end
        cab_light(cab, j.crew == nil or j.crew.phase ~= "flight")
        return
    end
    local here = position(cab)
    local function near(p: Plan?): Plan?
        if p ~= nil and here ~= nil and distance(here, p.pick.from) > Pick.PICKUP_MIN then
            plan_cancel(p)
            return nil
        end
        return p
    end
    sh.ready, sh.alt, sh.choosing = near(sh.ready), near(sh.alt), near(sh.choosing)
    local at = U.clock + next_more()
    sh.offer_at, sh.next_at = math.max(sh.offer_at or 0, at), math.max(sh.next_at or 0, at)
end

local function start_shift()
    local sh: Shift = { next_at = U.clock + FIRST_FARE_DELAY, hands_until = U.clock + HANDS_AT_START, donors = 1 }
    shift = sh
    -- a longer title would drag
    hud(6, Text.TITLE, 4)
    Line.hold(4.5)
    log("shift started")
    take_cab(sh)
end

local function no_seat(sh: Shift): boolean
    if Seat.sits and U.clock >= (sh.seats_at or 0) then
        sh.seats_at = U.clock + SEATS_EVERY
        local cab = sh.cab :: string
        local full = #Cabs.free_seats(cab, nil) == 0
        if full ~= (sh.full == true) then
            log(if full then "no seat of a fare's is free: nothing is looked for" else "a seat of a fare's is free again")
            log((select(2, Cabs.describe(cab))))
        end
        sh.full = full
    end
    if sh.full then
        sh.searching = nil
        Line.off("search")
        Line.set("full", Text.no_seats(1))
    else
        Line.off("full")
    end
    return sh.full == true
end

local function shift_tick(dt: number)
    local sh = shift
    if sh == nil then
        return
    end
    take_cab(sh)
    if job ~= nil then
        return
    end
    Marks.tick(dt)
    if U.clock < (sh.hands_until or 0) and Seat.sits then
        Hands.busy()
    end
    if sh.offered ~= nil then
        offer_tick(sh, dt)
        return
    end
    if sh.ready ~= nil then
        if Seat.sits and U.clock >= (sh.offer_at or 0) and not no_seat(sh) then
            local r = sh.ready :: Plan
            sh.ready = nil
            offer(sh, r)
        elseif not Seat.inside then
            Line.off("full")
        end
        return
    end
    if not Seat.inside or sh.cab == nil then
        Line.off("search")
        Line.off("full")
        sh.away = true
        return
    end
    if sh.away then
        if not Seat.sits then
            return
        end
        sh.away = nil
        if sh.next_at ~= nil then
            sh.next_at = math.max(sh.next_at :: number, U.clock + next_more())
        end
    end
    if sh.parting ~= nil then
        if Voice.busy() then
            return
        end
        local more = next_more()
        log(string.format("the stop's goodbye is over %.1f s after the ride: the next ride %.1f s on at the earliest",
            U.clock - (sh.parting :: number), more))
        sh.parting = nil
        if sh.next_at ~= nil then
            sh.next_at = math.max(sh.next_at :: number, U.clock + more)
        end
    end
    if sh.searching ~= nil then
        sh.searching += dt
        if (sh.searching :: number) > SEARCH_SAID then
            Line.set("search", Text.searching())
        end
    end
    if sh.next_at == nil or U.clock < (sh.next_at :: number) then
        return
    end
    -- asked here and not during the wait: the fare of the ride before holds their seat until they are out of the cab
    if no_seat(sh) then
        return
    end
    sh.searching = sh.searching or 0
    choose_pickup(sh, dt)
    if sh.offered ~= nil then
        sh.next_at = nil
    end
end

-- Turned toward the kerb stop: with heading 0 many face a wall.
local function street_heading(j: Job, at: Point): number
    local p = j.pickup
    local from = at
    if distance(at, p) < 1.5 and p.front ~= nil then
        from = p.front :: Point
    end
    local dx, dy = p.x - from.x, p.y - from.y
    if dx * dx + dy * dy < 0.01 then
        return 0
    end
    return math.deg(math.atan2(-dx, dy)) % 360
end

local function make_fare(j: Job): boolean
    local spot = j.spot :: Point
    local t0 = vise.time.clock()
    local source = Peds.passer_by(spot.x, spot.y, spot.z, SOURCE_RANGE)
    if source == nil then
        local ped = H.player_ped()
        local here = if ped ~= nil then position(ped) else nil
        if here ~= nil then
            source = Peds.passer_by(here.x, here.y, here.z, SOURCE_RANGE)
        end
    end
    if source == nil then
        source = Donor.get()
        if source ~= nil then
            log("outfit from the donor held on the way")
        end
    end
    local model = if source ~= nil then model_of(source) else nil
    local ta = vise.time.clock()
    if source ~= nil and model ~= nil and j.tries < SPAWN_TRIES then
        j.source = source
        local cab_at = position(j.cab)
        if j.spawn_at == nil and cab_at ~= nil and distance(cab_at, spot) < Spot.SPAWN_GAP then
            j.spawn_at = Spot.away_spawn(spot, cab_at)
        end
        local place = if j.group ~= nil then Group.lead_place(j.group) else nil
        if place ~= nil and j.group ~= nil then
            if j.spawn_at ~= nil then
                Group.comes_from(j.group, j.spawn_at :: Point)
                place = Group.lead_place(j.group) or place
            end
            j.spot = place :: Point
            spot = place :: Point
        end
        local before: { [string]: boolean } = {}
        local born = j.spawn_at or spot
        local t1 = vise.time.clock()
        for _, p in Peds.of_model(born.x, born.y, born.z, 8, model) do
            before[p] = true
        end
        j.before = before
        local t2 = vise.time.clock()
        local okc, queued = call("VISE::_CREATE_PED", "u64,v3,f32->i32", model, born.x, born.y, born.z,
            if place ~= nil and j.spawn_at == nil then math.deg(place.h) % 360 else street_heading(j, born))
        local t3 = vise.time.clock()
        if t3 - t0 > 0.004 then
            log(string.format("making the fare took %.1f ms: whose clothes %.1f, where to appear %.1f, who is there %.1f, VISE's create %.1f",
                (t3 - t0) * 1000, (ta - t0) * 1000, (t1 - ta) * 1000, (t2 - t1) * 1000, (t3 - t2) * 1000))
        end
        if okc and queued == 1 then
            j.model = model
            j.phase = "find"
            j.timer = 0
            j.tries += 1
            log(string.format("fare asked for at %.1f %.1f %.1f, model %s (try %d)", born.x, born.y, born.z, model,
                j.tries))
            return true
        end
        log("spawn refused, model " .. model)
    end
    if not j.nobody_said then
        j.nobody_said = true
        log(if source == nil then string.format("no fare yet: nobody within %d m of the spot or the player", SOURCE_RANGE)
            else string.format("no fare yet: %d spawns failed", j.tries))
    end
    j.tries = 0
    return false
end

local REBOARD_RANGE = 60

local function rear_seats(cab: string, fare: string): ({ number }, string)
    local side = Board.side_of(cab, fare)
    return Cabs.free_seats(cab, side), side or "unknown side"
end

-- A fare who stops short cannot reach that seat (the car may lack it).
local STUCK_SECONDS, STUCK_RANGE = 4, 2.5
-- At the car and not sitting: no way in from there (a van's rear bench).
local BESIDE_SECONDS = 5
-- On some bikes the game never reports sitting.
local ON_SEAT_SECONDS = 2
local ROUND_RANGE, ROUND_TRIES = 8, 2

local function walk_round(j: Job, fare: string, cab: string, seat: number, side: string): boolean
    local at, fp = position(cab), position(fare)
    j.seat = seat
    if (j.round or 0) > ROUND_TRIES then
        return false
    end
    if at ~= nil and fp ~= nil and distance(at, fp) > ROUND_RANGE then
        local near = Board.near(cab, fare)
        if near ~= nil and Walk.start(fare, near :: Point, 0.5, false, nil, pace_of(j)) then
            j.approach = true
            log(string.format("fare walks up to the cab first, %.0f m, then to seat %d", distance(at, fp), seat))
            return true
        end
    end
    if Board.around(fare, cab, side, Cabs.door_of_seat(cab, seat), pace_of(j)) then
        j.around = seat
        log(string.format("fare walks around the cab to seat %d", seat))
        return true
    end
    if Cabs.locked(cab) then
        j.locked = true
        return true
    end
    if not j.across and Bench.across(fare, cab, seat, if j.rush then ENTER_RUN else 1.0) then
        j.across = true
        return true
    end
    j.round = (j.round or 0) + 1
    local door = Board.beside(cab, side, Cabs.door_of_seat(cab, seat))
    if (j.round :: number) <= ROUND_TRIES and door ~= nil and Walk.start(fare, door :: Point, 0.3, false, nil, pace_of(j)) then
        j.approach = true
        log(string.format("no end of the cab is free: the game's own walk to its %s side", side))
        return true
    end
    return false
end

local function straight_in(cab: string, fare: string): boolean
    local side, _, off = Board.side_of(cab, fare)
    local seat = if side ~= nil and off and not Cabs.is_bike(cab) then Cabs.free_seats(cab, side)[1] else nil
    return seat ~= nil and Cabs.side_of_seat(cab, seat) == side
end
local function enter(j: Job, fare: string, cab: string, seat: number?)
    local seats = j.seats :: { number }
    seat = seat or table.remove(seats, 1)
    if seat == nil then
        -- never "any seat": the game then sends them to a place on the cab's body
        j.no_way = true
        log("no seat of a fare's is left to try: waits for the cab to move")
        return
    end
    local s = seat :: number
    j.around = nil
    Bench.forget(fare)
    if Bench.passing(fare, s) then
        j.behind = s
        return
    end
    j.closest = math.huge
    j.stuck = 0
    j.beside = 0
    j.on_seat = 0
    j.timer = 0
    -- A bike has no doors: the fare mounts from their own side.
    local wants = if Cabs.is_bike(cab) then nil else Cabs.side_of_seat(cab, s)
    local side, clear = Board.side_of(cab, fare)
    if wants ~= nil and side ~= nil and (side ~= wants or not clear) then
        if not walk_round(j, fare, cab, s, wants :: string) then
            j.no_way = true
            log(string.format("no way to the cab's %s side for seat %d: waits for it to move", wants :: string, s))
        end
        return
    end
    j.side = side
    j.seat = seat
    if Cabs.locked(cab) then
        -- a task given now does nothing and is gone: it is given once the cab is open again (the board phase)
        j.locked = true
        log(string.format("the cab is locked: the fare waits at the door for seat %d", s))
        return
    end
    if not j.phone_kept then
        Fare.unwait(fare)
    end
    Bench.enter(fare, cab, s, if j.rush then ENTER_RUN else 1.0)
    log(string.format("enter task, seat %d (%d more to try)", s, #seats))
end

local function waits_again(j: Job, fare: string, fp: Point, why: string)
    j.phase = "wait"
    j.around, j.approach, j.approached, j.round, j.no_way, j.no_way_rolled, j.still = nil, false, nil, nil, nil, nil, 0
    j.across, j.behind = nil, nil
    Board.forget(fare)
    Bench.forget(fare)
    Walk.forget(fare)
    call("TASK::CLEAR_PED_TASKS", "h,b->", fare, false)
    Marks.target(Marks.STYLE_FARE, fp, fare, Marks.NAME_FARE)
    j.noticed, j.left = true, true
    log(string.format("%s: the fare stops where they are: %s", why, wait_on(j, fare)))
end

local function changes(j: Job): boolean
    if not j.rush or j.dest == nil then
        return false
    elseif j.phase == "along" or j.phase == "wait" or j.phase == "board" then
        return true
    end
    return j.phase == "ride" and (Pay.left() or 0) > 0
end

local GETS_UP, SITS_AGAIN = 0.15, 3
local function driver_up(j: Job, cab: string, wreck: boolean, dt: number): boolean
    if wreck then
        return true
    elseif Seat.sits or j.phase ~= "ride" and Seat.inside then
        j.up = 0
    elseif Cabs.locked(cab) then
        j.up, j.fuels_until = 0, U.clock + SITS_AGAIN
    elseif U.clock > (j.fuels_until or 0) then
        j.up = (j.up or 0) + dt
    end
    return (j.up or 0) > GETS_UP
end

local function go_along(j: Job, fare: string, why: string)
    log(why .. ": the guest goes along")
    if j.phase ~= "ride" then
        Marks.target(Marks.STYLE_PLACE, j.dest :: Place, nil, Marks.NAME_DEST)
    end
    j.phase, j.along_at, j.was_out, j.out_told, j.up = "along", U.clock, false, nil, 0
    j.around, j.approach, j.approached, j.round, j.no_way, j.no_way_rolled = nil, false, nil, nil, nil, nil
    j.across, j.behind, j.hold_until, j.locked, j.held_at, j.left, j.still = nil, nil, nil, nil, nil, nil, 0
    j.walking, j.hailed, j.loose, j.loose_at, j.carless, j.stood = false, true, nil, nil, 0, 0
    phone_off(j)
    no_run(j)
    Board.forget(fare)
    Bench.forget(fare)
    Walk.forget(fare)
    Fare.back(fare)
    j.walk_planned = nil
    call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", fare, true)
    call("PED::SET_PED_CAN_RAGDOLL", "h,b->", fare, true)
    Line.off("stop")
end

local function fare_state(fare: string, cab: string): string
    local function b(name: string, sig: string, ...: any): string
        local ok, v = call(name, sig, ...)
        return if ok then tostring(v) else "?"
    end
    local seats, doors = {}, {}
    for s = 0, Cabs.LAST_SEAT do
        local okp, who = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", cab, s)
        if okp and who == fare then
            table.insert(seats, tostring(s))
        end
    end
    for _, d in PASSENGER_DOORS do
        local okd, r = call("VEHICLE::GET_VEHICLE_DOOR_ANGLE_RATIO", "h,i32->f32", cab, d)
        table.insert(doors, if okd and type(r) == "number" then string.format("%.2f", r) else "?")
    end
    local at, fp = position(cab), position(fare)
    local okh, heading = call("ENTITY::GET_ENTITY_HEADING", "h->f32", cab)
    return string.format("pulled=%s ragdoll=%s jumping_out=%s fleeing=%s in_car=%s in_any=%s seat=%s doors=%s water=%s "
        .. "cab_speed=%.1f cab=%.1f,%.1f,%.1f heading=%.2f fare=%.1f,%.1f,%.1f",
        b("PED::IS_PED_BEING_JACKED", "h->b", fare), b("PED::IS_PED_RAGDOLL", "h->b", fare),
        b("PED::IS_PED_JUMPING_OUT_OF_VEHICLE", "h->b", fare),
        b("PED::IS_PED_FLEEING", "h->b", fare), b("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", fare, cab, false, false, false),
        b("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", fare, false, false, false),
        if #seats > 0 then table.concat(seats, ",") else "none", table.concat(doors, "/"),
        b("ENTITY::IS_ENTITY_IN_WATER", "h->b", cab), speed(cab), if at then at.x else 0, if at then at.y else 0,
        if at then at.z else 0, if okh and type(heading) == "number" then heading else -1, if fp then fp.x else 0,
        if fp then fp.y else 0, if fp then fp.z else 0)
end

-- Where the ride goes now, on the line; on foot it waits for the driver to be back (M.back).
local function leg_line(j: Job)
    if not Seat.inside then
        return
    end
    if j.crew ~= nil then
        Getaway.leg(j.crew)
        return
    end
    local me = H.player_ped()
    local here = if me ~= nil then position(me) else nil
    if j.phase == "ride" then
        local s = j.stops
        Line.leg(Text.ride_to(j.dest :: Place, here, if s ~= nil and #s.stops > 1 then s.made + 1 else nil))
    elseif j.phase == "pickup" or j.phase == "find" or j.phase == "wait" then
        Line.leg(Text.go_to(j.pickup, here))
    end
end

-- The fare or one of those with them (`who`) is out of the seat on the way.
local function out_on_the_way(j: Job, who: string, at: Point)
    log("fare out on the way: " .. fare_state(who, j.cab))
    local _, fleeing = call("PED::IS_PED_FLEEING", "h->b", who)
    local _, fighting = call("PED::IS_PED_IN_COMBAT", "h,h->b", who, H.player_ped() or who)
    local fp = position(who)
    local freed = j.loose == true or (j.loose_at ~= nil and U.clock - (j.loose_at :: number) < LOOSE_MEMORY)
    if fleeing or fighting or freed then
        local me = H.player_ped()
        local mp = if me ~= nil then position(me) else nil
        log(string.format("the fare left the cab by themselves (fleeing %s, fighting %s, their events free %s, the driver %s m from the cab): the game's from here",
            tostring(fleeing), tostring(fighting), tostring(freed), if mp ~= nil then string.format("%.0f", distance(at, mp)) else "?"))
        end_job(Text.get(Text.TRIP_CANCELED), true, true, nil, nil, true, who)
        return
    end
    if fp == nil or distance(at, fp) > REBOARD_RANGE then
        log(string.format("no boarding again: fleeing %s, fighting %s, %s m away", tostring(fleeing),
            tostring(fighting), if fp ~= nil then string.format("%.0f", distance(at, fp)) else "?"))
        end_job(Text.get(Text.TRIP_CANCELED), true)
        return
    end
    -- Calm and near: wait for the cab to stop beside them, then they get in again.
    j.phase = if who == j.fare then "wait" else "board"
    j.unseated = 0
    j.stood = 0
    Marks.target(Marks.STYLE_FARE, fp :: Point, who, Marks.NAME_FARE)
end

-- The fare sits, one of the others does not yet: the mark is on that one.
local function others_awaited(j: Job, fare: string)
    Person.keep_seated(fare)
    j.timer, j.hold_until = 0, nil
    local out = Group.others(j.group :: Group.Group, true)[1]
    local p = if out ~= nil then position(out) else nil
    if p ~= nil and j.awaited ~= out then
        j.awaited = out
        Marks.target(Marks.STYLE_FARE, p :: Point, out, Marks.NAME_FARE)
        Marks.end_route()
    end
end

-- With the driver out of the cab the events of those aboard are free, back in it they are blocked again.
local function loosen(j: Job, fare: string)
    if Seat.inside == (j.loose == true) then
        j.loose, j.loose_at = not Seat.inside, U.clock
        call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", fare, not j.loose)
        for _, o in if j.group ~= nil then Group.others(j.group) else {} do
            call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", o, not j.loose)
        end
        log(if j.loose then "the driver is out of the cab: the fare's events are free"
            else "the driver is back in the cab: the fare's events are blocked again")
    end
end

-- Nothing from the seat. The fare says goodbye the moment they are out, still at the cab, and now and then raises a
-- hand; they never thank as well. The driver answers once that line is over: a thanks only for a tip of half the
-- highest or more, else a goodbye (`stop_answer`).
local function goodbye(says: string, tip: number, fare_price: number)
    local driver = H.player_ped()
    local turns: { Turn } = { { who = "fare", ped = says, context = Voice.FARE_BYE, to = driver, hand = true, out = says } }
    if driver ~= nil then
        table.insert(turns, { who = "driver", ped = driver, context = stop_answer(driver, says, tip, fare_price), to = says,
            gap = BYE_GAP })
    end
    Voice.talk("goodbye", turns)
end

local function people_of(j: Job): number
    return if j.group ~= nil then #Group.others(j.group) + 1 else 1
end

-- On to the next stop of a ride with several.
local function to_next_stop(j: Job, s: Stops.Chain)
    local stop = Stops.now(s)
    j.dest = stop.place
    j.phase, j.timer, j.unseated, j.stood, j.stand_warned = "ride", 0, 0, 0, nil
    j.walk_planned, j.outs, j.out_since = nil, nil, nil
    if shift ~= nil then
        (shift :: Shift).stop = stop.place
    end
    Line.off("stop")
    Marks.target(Marks.STYLE_PLACE, stop.place, nil, Marks.NAME_DEST)
    log(string.format("stop %d of %d: %s at %.1f %.1f, %.1f km from the last, %d get out there", s.made + 1, #s.stops, stop.place.name,
        stop.place.x, stop.place.y, stop.m / 1000, stop.out))
    leg_line(j)
end

-- A stop on the way: paid at once, and who gets out here is ober_fare's from the first moment, on their way home as any
-- fare whatever becomes of the ride. The others stay seated without being told.
local function stop_on_the_way(j: Job, s: Stops.Chain, dest: Place)
    local cab, g, stop = j.cab, j.group :: Group.Group, Stops.now(s)
    local outs = j.outs or Group.first_out(g, stop.out, dest.front)
    local price, each, own = Pay.stop(cab, stop.m, stop.gone, #outs, s.made + 1, #s.stops, Stops.way(Stops.after(s) :: Stops.Stop))
    goodbye(outs[math.random(#outs)], each, own)
    local tips = each * #outs
    Stats.earn(price + tips)
    local _, in_cash, shown = Pay.credit(price + tips)
    if not shown then
        hud(11, Text.income(price, tips, in_cash), PAID_SECONDS)
    end
    Line.off("leg")
    Marks.clear()
    survey_doors("stop on the way", dest)
    local few = Group.apart(g, outs)
    Fare.release(outs[1], cab, dest.front, nil, own_house(dest), dest.no_way_in)
    Group.part(few, outs[1], "release", { door = dest.front, home = own_house(dest), no_way_in = dest.no_way_in }, false)
    j.leaves = table.move(outs, 1, #outs, #(j.leaves or {}) + 1, j.leaves or {})
    Stops.go_on(s)
    if shift ~= nil then
        (shift :: Shift).stop = dest
    end
    j.phase, j.timer = "stop", 0
end

-- Whether someone told to get out at a stop on the way still is in the cab.
local function still_in(j: Job): boolean
    local list = j.leaves
    if list == nil then
        return false
    end
    for i = #list, 1, -1 do
        local ok, inside = call("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", list[i], j.cab, false, false, false)
        if not (ok and inside == true) then
            table.remove(list, i)
        end
    end
    if #list == 0 then
        j.leaves = nil
    end
    return #list > 0
end

local function arrive(j: Job, fare: string, cab: string, dest: Place, on_foot: boolean?)
    local s = j.stops
    local route_m = j.route_m or distance(j.pickup, dest)
    local fare_price, tip, each, own
    if s ~= nil then
        local stop, n = Stops.now(s), people_of(j)
        fare_price, each, own = Pay.stop(cab, stop.m, stop.gone, n, s.made + 1, #s.stops, nil)
        tip = each * n
    else
        fare_price, tip = Pay.finish(cab, route_m)
        each, own = tip, fare_price
    end
    Rush.stop()
    local rolled = j.rolled or 0
    if rolled >= 10 then
        pace_m += route_m
        pace_s += rolled
        log(string.format("pace: %.1f km in %.0f s of driving, %.1f m/s; the session's %.1f m/s", route_m / 1000, rolled,
            route_m / rolled, pace()))
    end
    goodbye(Group.someone(j.group, fare), each, own)
    local driven, aboard = j.driven or 0, j.aboard or 0
    Stats.add(route_m, fare_price + tip, Text.area_label(dest), driven, aboard)
    log(string.format("with the fare aboard: %.2f km driven in %.0f s, %.1f m/s; the save's %.1f m/s", driven / 1000, aboard,
        if aboard > 0 then driven / aboard else 0, Stats.speed() or 0))
    local _, in_cash, shown = Pay.credit(fare_price + tip)
    local yard = dest.yard
    local goal = if dest.home and dest.door == nil then (if yard ~= nil then yard.back else nil) else dest.front
    if j.group ~= nil then
        Group.gets_out(j.group, fare, goal, dest.traffic)
    elseif not on_foot then
        Exit.start(fare, cab, goal, dest.traffic)
    end
    Line.off("leg")
    Line.note(Text.get(Text.TRIP_COMPLETE))
    survey_doors("drop-off", dest)
    j.home_after = own_house(dest)
    if dest.home and dest.door == nil then
        j.yard_after = dest.yard
        log(if dest.yard ~= nil then string.format("no door at this house: %d spots on the lot, back %.1f %.1f",
            #(dest.yard :: Pick.Yard).spots, (dest.yard :: Pick.Yard).back.x, (dest.yard :: Pick.Yard).back.y)
            else "no door at this house")
    else
        j.door_after = dest.front
        j.no_way_after = dest.no_way_in
    end
    if not shown then
        hud(11, Text.income(fare_price, tip, in_cash), PAID_SECONDS)
    end
    Marks.clear()
    j.phase = "leave"
    j.timer = 0
    if on_foot then
        end_job(nil)
    end
end

local ROLLS, BAILS, OUT_AGAIN, MEMBER_EVERY = 2, 8, 3, 1
local function along_tick(j: Job, fare: string, cab: string, sits: boolean, at: Point)
    local player, fp, dest = H.player_ped(), position(fare), j.dest :: Place
    if player == nil or fp == nil then
        return
    end
    local car = H.current_vehicle(fare)
    if car ~= nil and not U.yes("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", fare, car, false, false, false) then
        car = nil
    end
    j.was_out = j.was_out or car == nil
    Board.stop_line(sits and car ~= cab, speed(cab))
    if sits and Board.on_seat(fare, cab) and (j.was_out or U.yes("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", fare, cab)) then
        Person.keep_seated(fare)
        j.seats, j.seat, j.side = rear_seats(cab, fare)
        j.phase, j.timer, j.closest, j.stuck, j.beside, j.on_seat = "board", 0, math.huge, 0, 0, 0
    elseif distance(fp, at) > Team.RANGE then
        log(string.format("the guest is left behind, %.0f m off: the ride is off", distance(fp, at)))
        end_job(Text.get(Text.TRIP_CANCELED), true)
    elseif car ~= nil then
        local drivers = if Seat.inside then cab elseif Seat.out > 0 then H.current_vehicle(player) else nil
        local okw, wheel = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", car, -1)
        if (car ~= drivers or okw and wheel == fare) and (speed(car) < ROLLS or U.clock - (j.along_at :: number) > BAILS)
            and U.clock - (j.out_told or -math.huge) > OUT_AGAIN then
            j.out_told = U.clock
            no_member(j)
            call("TASK::TASK_LEAVE_VEHICLE", "h,h,i32,u64,u64,u64,i32->", fare, car, 0, 0, 0, 0, 0)
        end
    elseif not Seat.inside and distance(at, dest) < ARRIVE_RANGE and distance(fp, dest) < ARRIVE_RANGE then
        log("at the destination on foot")
        arrive(j, fare, cab, dest, true)
    elseif sits and speed(cab) < Board.GETS_IN and distance(position(cab) or at, fp) < BOARD_RANGE then
        no_member(j)
        call("TASK::CLEAR_PED_TASKS", "h,b->", fare, false)
        j.phase, j.noticed, j.still = "wait", true, 0
    elseif U.clock >= (j.member_at or 0) then
        j.member_at = U.clock + MEMBER_EVERY
        local own = Team.group(player) or Team.make(player)
        if own ~= nil and not Team.has(fare, own) then
            log(string.format("the guest %s, %.0f m from the driver", if j.member == nil then "is out and with the driver" else "is put back into the driver's group", distance(fp, at)))
            if j.member == nil then
                call("TASK::CLEAR_PED_TASKS", "h,b->", fare, false)
            end
            Team.add(fare, own)
            j.member = fare
        end
    end
end

local function guests(j: Job): number
    return if j.crew ~= nil then Getaway.people(j.crew) elseif j.group ~= nil then j.group.n else 1
end

local function needs(j: Job): number
    return if j.crew == nil and j.group ~= nil then #j.group.mates + 1 else guests(j)
end

local function has_car(j: Job, sits: boolean, dt: number): boolean
    if sits and U.clock >= (j.seats_at or 0) then
        j.seats_at = U.clock + SEATS_EVERY
        local short
        if j.crew ~= nil then
            short = not Getaway.seats(j.crew)
        else
            local free, g = #Cabs.free_seats(j.cab, nil), j.group
            if g ~= nil and free > 0 then
                Group.fits(g, free)
            end
            short = free < (if j.another then needs(j) else 1) and not (j.phase == "along" and Board.on_seat(j.fare :: string, j.cab))
        end
        if short ~= (j.short ~= nil) then
            log(if short then "too few seats are free for the ride" else "the car has seats enough for the ride")
            log((select(2, Cabs.describe(j.cab))))
        end
        j.short = if short then needs(j) else nil
        j.another = j.another and short
    end
    if sits and j.short ~= nil then
        Line.set("full", Text.no_seats(j.short :: number))
    else
        Line.off("full")
    end
    local fits = sits and j.short == nil
    j.carless = if fits or j.crew ~= nil and j.crew.foot then 0 else (j.carless or 0) + dt
    if (j.carless :: number) >= LAPSES then
        log(string.format("%d s without a car for the ride: it lapses", LAPSES))
        j.lapsed = true
        end_job(Text.get(Text.TRIP_CANCELED), true)
    end
    return fits
end

local function step(j: Job, dt: number)
    j.timer += dt
    local cab = j.cab
    local free, wreck = not held(j), lost(cab)
    if wreck == nil and j.phase == "ride" and not changes(j) and Cabs.dry(cab) then
        wreck = "out of petrol"
    end
    if wreck ~= nil and not free and (j.crew == nil or j.crew.paid) and not changes(j) then
        local fare = j.fare
        local fp = if fare ~= nil then position(fare :: string) else nil
        if j.phase == "board" and j.dest == nil and j.held_at == nil and fp ~= nil and (j.group == nil or not Group.aboard(j.group)) then
            waits_again(j, fare :: string, fp :: Point, "the car is " .. wreck)
            if j.group ~= nil then
                Group.stays(j.group)
            end
        elseif j.crew ~= nil then
            log("cab " .. wreck .. " on a getaway ride")
            getaway_failed(j)
        elseif dismissed == nil then
            -- Not read while paused: said once.
            log("cab " .. wreck .. ": shift ends")
            dismissed = "the cab is " .. wreck
        end
        return
    end
    if j.rush then
        Pay.rush_tick(dt)
        local left = Pay.left()
        if left ~= nil then
            Rush.tick(left)
        end
    end
    local ped = H.player_ped()
    local in_cab = Seat.sits
    Marks.away(if Seat.inside or free then nil else cab)
    Marks.tick(dt)
    if free then
        in_cab = has_car(j, Seat.sits and wreck == nil, dt)
        if j.lapsed then
            return
        elseif j.phase == "wait" and not exists(cab) then
            Line.off("wait")
            Line.off("stop")
            return
        end
    end
    if j.crew ~= nil then
        local c = j.crew
        local over, words = Getaway.step(c, dt, in_cab)
        if over == "failed" then
            getaway_failed(j)
        elseif over ~= nil then
            if over == "done" and shift ~= nil then
                (shift :: Shift).stop = c.dest
            end
            end_job(words, over ~= "done")
        end
        return
    end
    if j.fare ~= nil then
        local fare = j.fare :: string
        local broke = j.phase ~= "leave"
        local okf, gone = call("PED::IS_PED_DEAD_OR_DYING", "h,b->b", fare, true)
        if not exists(fare) or (okf and gone) then
            log(if exists(fare) then "fare dead (" .. death_of(fare) .. ")" else "fare gone from the world")
            Board.forget(fare)
            Exit.forget(fare)
            Fare.lost(fare)
            j.fare = nil
            end_job(if broke then Text.get(Text.TRIP_CANCELED) else nil, broke)
            return
        end
        -- Dragged out of the cab: no fare gets in again after that. The game's bit holds while they are pulled.
        local hurt: string?, how = nil, ""
        if j.group ~= nil then
            hurt, how = Group.hurt(j.group, j.leaves)
        end
        if hurt ~= nil and how == "dead" then
            log(string.format("one of them is %s (%s): the ride is over", if exists(hurt) then "dead, " .. death_of(hurt :: string)
                else "gone from the world", j.phase))
            Group.remove(j.group :: Group.Group, hurt :: string)
            Fare.lost(hurt :: string)
            end_job(if broke then Text.get(Text.TRIP_CANCELED) else nil, broke)
            return
        end
        local okj, pulled = call("PED::IS_PED_BEING_JACKED", "h->b", fare)
        local victim = if okj and pulled == true then fare else hurt
        if victim ~= nil then
            local okw, who = call("PED::GET_PEDS_JACKER", "h->h", victim)
            local by_driver = okw and ped ~= nil and who == ped
            log(string.format("the fare is dragged out of the cab by %s (%s): the ride is over", if by_driver then "the driver"
                else "someone else", j.phase))
            if by_driver then
                -- the fare may be gone with the cab in a moment, and it costs the driver the shift at least
                end_job(nil, true, true, true, nil, nil, victim)
                dismissed = "the fare was dragged out of the cab"
            else
                end_job(Text.get(Text.TRIP_CANCELED), true, true, nil, nil, nil, victim)
            end
            return
        end
        if (j.phase == "wait" or j.phase == "board") and not changes(j) then
            j.danger_t = (j.danger_t or 0) + dt
            if (j.danger_t :: number) >= Fare.DANGER_EVERY then
                j.danger_t = 0
                local okv, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", fare, false, false, false)
                local fp = position(fare)
                if okv and riding and j.group ~= nil then
                    local other = Group.others(j.group, true)[1]
                    fp, riding = if other ~= nil then position(other) else nil, false
                end
                local cp = position(cab)
                local why, from, mine
                if fp ~= nil and not (okv and riding) then
                    why, from, mine = Fare.danger(fp :: Point, ped)
                end
                if why ~= nil and not mine and in_cab and cp ~= nil and distance(cp, fp :: Point) < BOARD_RANGE then
                    if j.runs == nil then
                        log(string.format("danger near the waiting fare (%s, %s), the cab %.0f m off: they run to it", why, j.phase,
                            distance(cp, fp :: Point)))
                    end
                    run_to_cab(j, fare, from)
                elseif why ~= nil then
                    log(string.format("danger near the waiting fare (%s, %s): they flee, ride cancelled", why, j.phase))
                    end_job(Text.get(Text.TRIP_CANCELED), true, true)
                    return
                elseif j.runs ~= nil and j.phase == "wait" and U.clock - (j.danger_at or 0) > CALM_AFTER then
                    log("no danger any more: they wait as before")
                    no_run(j)
                end
            end
        end
    end
    if j.phase ~= "along" and changes(j) and driver_up(j, cab, wreck ~= nil, dt) then
        go_along(j, j.fare :: string, if wreck ~= nil then "the car is " .. wreck else "the driver is out of the car")
        in_cab = false
    end
    local at = position(if ped ~= nil and (j.phase == "along" or j.phase == "pickup" and not Seat.inside) then ped else cab)
    if at == nil then
        return
    end
    if j.choice ~= nil and j.phase ~= "choose_dest" then
        Pick.choose_tick(j.choice :: Pick.Choice, dt)
    end

    if j.phase == "pickup" then
        if distance(at, j.pickup) > SPAWN_RANGE or j.timer < 0 then
            return
        end
        if j.spot == nil then
            local state = Spot.settle(j, distance(at, j.pickup))
            if state == "failed" then
                end_job(Text.get(Text.TRIP_CANCELED), true)
                return
            end
            if state ~= "done" then
                return
            end
        end
        if j.group ~= nil and not Group.settle(j.group, j.spot :: Point, j.pickup, math.rad(j.pickup.heading or 0)) then
            return
        end
        if not make_fare(j) then
            j.timer = -RETRY_EVERY
            if not j.waiting_said then
                j.waiting_said = true
                leg_line(j)
            end
        end
        return
    end

    if j.phase == "find" then
        local spot = j.spot :: Point
        local born = j.spawn_at or spot
        local ped_found: string? = nil
        for _, p in Peds.of_model(born.x, born.y, born.z, 8, j.model :: string) do
            if not (j.before :: { [string]: boolean })[p] and Peds.ours(p) then
                ped_found = p
                break
            end
        end
        if ped_found ~= nil then
            log("spawn found: " .. Peds.describe(ped_found))
            if Person.dress(ped_found :: string, j.model, j.source, spot) then
                if j.group ~= nil then
                    Group.wears(j.group, j.source)
                end
                Donor.release(j.source)
                take_fare(j, ped_found :: string)
                return
            end
            call("ENTITY::DELETE_ENTITY", "buf->", handle_buffer(ped_found :: string))
            j.phase = "pickup"
            j.timer = -RETRY_EVERY
            return
        end
        if j.timer > FIND_LIMIT then
            log("spawned fare not found near the spot")
            j.phase = "pickup"
            j.timer = 0
        end
        return
    end

    if j.phase == "along" then
        along_tick(j, j.fare :: string, cab, in_cab, at)
        return
    end

    if j.phase == "wait" then
        local fare = j.fare :: string
        local fp = position(fare)
        if fp == nil then
            return
        elseif changes(j) and distance(at, fp) > BOARD_RANGE then
            go_along(j, fare, "the car is off without them")
            return
        end
        if j.walking then
            local state = Walk.tick(fare, dt)
            if state ~= "walking" then
                j.walking = false
                log(string.format("fare walk done: %s, %.0f m from the spot, %.1f m above it, waits: %s", state,
                    distance(fp, j.spot :: Point), fp.z - (j.spot :: Point).z, wait_on(j, fare)))
            end
        end
        local d = distance(at, fp)
        local v = speed(cab)
        if j.group ~= nil then
            Group.wait_tick(j.group, fare, in_cab and d < PHONE_AWAY, dt)
            if Group.gone_with(j.group, d) then
                log("the cab is off with only some of them: the ride is off")
                end_job(Text.get(Text.TRIP_CANCELED), true)
                return
            end
        end
        -- the stop stays the target until the fare can be made out: the route no longer jumps at the last corner
        if not j.shown and d < SHOW_FARE then
            j.shown = true
            Marks.target(Marks.STYLE_FARE, fp, fare, Marks.NAME_FARE)
        end
        if j.on_phone and not keeps(j) and in_cab and d < PHONE_AWAY and unwait(j, fare) then
            j.phone_away = true
            j.noticed = true
            log(string.format("the cab is near (%.0f m): the phone is away, %s", d, wait_on(j, fare)))
        end
        if not j.noticed and in_cab and not j.on_phone and not j.unwaiting and d < HAIL_FAR and not j.walking then
            j.noticed = true
            log(string.format("the cab is near (%.0f m): the fare turns to it, %s", d, wait_on(j, fare)))
        end
        if j.left and d > BOARD_RANGE and not j.walking then
            j.left = nil
            local back = distance(fp, j.spot :: Point)
            if j.group == nil and back > SPOT_LEFT and Walk.start(fare, j.spot :: Point, 0.5) then
                j.walking = true
                log(string.format("the cab is gone: the fare goes back to the spot, %.0f m", back))
            end
        end
        local stopped, slow = Board.stands(cab), not Board.too_fast(v) and v < Board.GETS_IN
        j.comes = in_cab and d < COMES_RANGE and v < (if j.comes then COMES_OVER else COMES_SPEED)
        Board.stop_line(j.comes == true, v, stopped)
        local crept = j.creeps or 0
        j.creeps = if j.comes and v < STOPPED and not stopped then crept + dt else 0
        if (j.creeps :: number) > CREEPS_SAID and not j.creeps_said then
            j.creeps_said = true
            log(string.format("the cab is slower than %.0f m/s for %d s (%.3f m/s now) and the game does not call it standing", STOPPED, CREEPS_SAID, v))
        end
        local far_out = j.walking and math.abs(fp.z - at.z) > UPPER_FLOOR
        local hurries = j.rush or (j.runs ~= nil and j.group == nil)
        local ready = stopped or slow and (hurries or d < STANDS_NEAR and (if j.group ~= nil then v < STOPPED else straight_in(cab, fare)))
        j.still = if ready then (j.still or 0) + dt else 0
        local stands = in_cab and d < BOARD_RANGE and ready and (d < STANDS_NEAR or j.runs ~= nil or (j.still :: number) >= STANDS_SECONDS)
            and not far_out
        -- No seat is ever guessed: sent to "any seat" a fare goes for a place on the cab's body.
        local seats: { number }, side = {}, "unknown side"
        if stands then
            seats, side = rear_seats(cab, fare)
        end
        if not free then
            if stands and #seats == 0 then
                Line.set("full", Text.no_seats(1))
            else
                Line.off("full")
            end
        end
        if stands and #seats > 0 and unwait(j, fare) then
            j.seats = seats
            j.side = side
            log(string.format("fare on the %s, %.0f m away, seats %s, the cab at %.2f m/s (slower than %.0f for %.1f s before)", side, d,
                table.concat(seats, ","), v, STOPPED, crept))
            if j.walking then
                -- The walk outlives the enter task: seated, the fare would get out to finish it.
                j.walking = false
                Walk.forget(fare)
                call("TASK::CLEAR_PED_TASKS", "h,b->", fare, false)
            end
            j.left = nil
            j.hold_until = nil
            if j.group ~= nil then
                local seat, rest, after = Group.board(j.group, fare)
                if seat ~= nil then
                    table.insert(rest, 1, seat :: number)
                end
                j.seats, j.seat, j.on_seat = rest, nil, 0
                j.hold_until = U.clock + after
            else
                enter(j, fare, cab)
            end
            hail(j, fare, cab, d)
            Marks.end_route()
            j.phase, j.begun = "board", true
        elseif j.unwaiting and j.unwait_at ~= U.clock and Fare.unwait(fare) then
            j.unwaiting = false
            log("nothing came of it: the fare waits again: " .. wait_on(j, fare))
        end
        return
    end

    if j.phase == "board" then
        local fare = j.fare :: string
        local oks, seated = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", fare, cab)
        seated = oks and seated == true
        local held = seated or Board.on_seat(fare, cab)
        local v = speed(cab)
        j.held_at = if held then j.held_at or j.timer else nil
        Board.stop_line(in_cab and (not held or (j.group ~= nil and #Group.others(j.group, true) > 0)), v, Board.stands(cab))
        if not seated then
            local okv, inside = call("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", fare, cab, false, false, false)
            local holds = false
            for s = 0, Cabs.LAST_SEAT do
                local okp, who = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", cab, s)
                holds = holds or (okp and who == fare)
            end
            j.on_seat = if okv and inside and holds then (j.on_seat or 0) + dt else 0
            if (j.on_seat :: number) > ON_SEAT_SECONDS then
                log(string.format("fare in a seat for %.0f s, never reported sitting: seated", j.on_seat :: number))
                seated = true
            end
        end
        if j.group ~= nil then
            local all_in, off = Group.boards(j.group, held, dt)
            if off ~= nil then
                log(string.format("%s: the ride is off", off :: string))
                end_job(Text.get(Text.TRIP_CANCELED), true)
                return
            elseif seated and not all_in then
                others_awaited(j, fare)
                return
            end
            j.awaited = nil
        end
        if seated then
            local seats = {}
            for s = -1, Cabs.LAST_SEAT do
                local okp, who = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", cab, s)
                if okp and who == fare then
                    table.insert(seats, tostring(s))
                end
            end
            Marks.clear()
            no_run(j)
            no_member(j)
            log(string.format("fare seated in seat %s after %.1f s (on it after %.1f s)", table.concat(seats, ","), j.timer,
                j.held_at or j.timer))
            Spot.release()
            if j.dest == nil then
                local driver = H.player_ped()
                local says = Group.someone(j.group, fare)
                local greeting = Voice.DRIVER_GREETS[math.random(1, #Voice.DRIVER_GREETS)]
                local driver_first = math.random() < 0.5
                if driver == nil or math.random() >= HELLO_TALK then
                    local gap = talk_gap()
                    Voice.say(driver, greeting, if driver_first then 0 else gap, says)
                    Voice.say(says, Voice.FARE_GREET, if driver_first then gap else 0, driver)
                else
                    local hello: Turn = { who = "driver", ped = driver, context = greeting, to = says, gap = talk_gap() }
                    local old: Turn = { who = "fare", ped = says, context = Voice.FARE_GREET, to = driver }
                    local turns: { Turn } = {
                        { who = "fare", ped = says, context = Voice.FARE_ASKS, to = driver, gap = talk_gap(),
                            or_else = if driver_first then { old } else { old, hello } },
                        { who = "driver", ped = driver, context = Voice.DRIVER_ANSWERS, to = says,
                            after = if j.hailed_at ~= nil then j.hailed_at + HAIL_MEMORY else nil },
                        { who = "fare", ped = says, context = Voice.FARE_AGREES, to = driver },
                    }
                    if driver_first then
                        table.insert(turns, 1, hello)
                    end
                    Voice.talk("hello", turns)
                end
                log(string.format("the fare is %s, model %s", Mind.who(fare), tostring(j.model)))
            else
                back_line(fare)
            end
            -- No ragdoll while riding: a crash would throw the fare out. On a bike a fall belongs to it.
            if not Cabs.is_bike(cab) then
                call("PED::SET_PED_CAN_RAGDOLL", "h,b->", fare, false)
            end
            j.doors_at = U.clock + 1.5
            if j.dest ~= nil then
                -- back in after getting out on the way: same destination
                if j.stops ~= nil then
                    Stops.fit(j.stops, people_of(j))
                    j.dest = Stops.now(j.stops).place
                    j.walk_planned, j.outs = nil, nil
                end
                local back = j.dest :: Place
                j.phase = "ride"
                j.timer = 0
                j.unseated = 0
                cab_light(cab, false)
                Marks.target(Marks.STYLE_PLACE, back, nil, Marks.NAME_DEST)
                log("fare back in, on to " .. back.name)
                leg_line(j)
                return
            end
            local c = j.choice
            if c ~= nil and c.done and c.length == nil then
                log("destination planned ahead has no checked route: planned again from here")
                c = nil
                j.dest_marked = false
            elseif c ~= nil and not c.done then
                log("destination planned ahead: still planning")
            end
            if c == nil then
                local band, wish = draw_wish()
                log(string.format("ride wish %.1f km", wish / 1000))
                c = Pick.destination_choice(start_from(at, j.pickup), wish, j.pickup, band.lo, band.hi)
                j.wish, j.band_lo, j.band_hi = wish, band.lo, band.hi
                no_rush(j)
            end
            j.choice = c
            j.phase = "choose_dest"
            j.timer = 0
            return
        end
        local fp = position(fare)
        local fast, rolls = Board.too_fast(v), v >= STOPPED
        if fp ~= nil and not held and (fast or (rolls and distance(at, fp) > BOARD_RANGE)) then
            waits_again(j, fare, fp, string.format("the cab goes off (%.1f m/s, %.0f m)", v, distance(at, fp)))
            if j.group ~= nil then
                Group.stays(j.group)
            end
            return
        end
        if j.hold_until ~= nil then
            if U.clock >= (j.hold_until :: number) and Group.sets_out(j.group :: any, fare, j.hold_until :: number) then
                j.hold_until = nil
                enter(j, fare, cab)
            end
            return
        end
        if j.behind ~= nil then
            if not Bench.passing(fare, j.behind :: number) then
                local s = j.behind
                j.behind = nil
                enter(j, fare, cab, s)
            end
            return
        end
        -- The game locks the cab while the driver refuels. Meanwhile nothing is counted against the fare; once it is
        -- open they get the task for their seat again, the one given before is gone.
        local lock = Cabs.lock(cab)
        if lock ~= j.lock_read then
            j.lock_read = lock
            log("the cab's lock reads " .. tostring(lock))
        end
        local locked = Cabs.locked(cab)
        if rolls then
            j.timer, j.closest, j.stuck, j.beside = 0, math.huge, 0, 0
        end
        if locked then
            j.locked = true
            j.timer = 0
        elseif j.locked then
            j.locked = nil
            if not held and j.around == nil and not j.approach and not j.no_way and j.seat ~= nil then
                log(string.format("the cab is open again: the enter task for seat %d once more", j.seat :: number))
                enter(j, fare, cab, j.seat)
                return
            end
        end
        if j.no_way then
            if rolls then
                j.no_way_rolled = true
            elseif j.no_way_rolled and fp ~= nil and Board.stands(cab) then
                waits_again(j, fare, fp, "the cab stands elsewhere")
                if j.group ~= nil then
                    Group.stays(j.group)
                end
                return
            end
            if j.timer > BOARD_LIMIT then
                log("no way to a seat: " .. fare_state(fare, cab))
                end_job(Text.get(Text.TRIP_CANCELED), true)
            end
            return
        end
        if j.around ~= nil then
            local state = Board.tick(fare, dt)
            if state == "there" then
                enter(j, fare, cab, j.around)
            elseif state == "stuck" and not walk_round(j, fare, cab, j.around :: number, Cabs.side_of_seat(cab, j.around :: number) :: string) then
                j.no_way = true
            end
            return
        end
        if j.approach then
            local state = Walk.tick(fare, dt)
            if state == "walking" then
                return
            end
            j.approach = false
            Walk.forget(fare)
            call("TASK::CLEAR_PED_TASKS", "h,b->", fare, false)
            log("fare walk to the cab's side: " .. state)
            if state == "stuck" then
                j.round = (j.round or 0) + 1
            end
            enter(j, fare, cab, j.seat)
            return
        end
        if locked then
            j.stuck, j.beside = 0, 0
            return
        end
        local okj, jacking = call("PED::IS_PED_JACKING", "h->b", fare)
        local okc, fighting = call("PED::IS_PED_IN_COMBAT", "h,h->b", fare, H.player_ped() or fare)
        local cp = position(cab)
        local d = if fp ~= nil and cp ~= nil then distance(cp, fp) else 0
        if (okj and jacking) or (okc and fighting) or (j.closest < 10 and d > 20) then
            local held = {}
            for s = -1, Cabs.LAST_SEAT do
                local okp, who = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", cab, s)
                if okp and exists(who) then
                    table.insert(held, string.format("%d:%s", s, if who == H.player_ped() then "player"
                        elseif who == fare then "fare" else "other"))
                end
            end
            log(string.format("fare gave up boarding: jacking %s, combat %s, %.0f m away, seat %s, seats held %s",
                tostring(jacking), tostring(fighting), d, tostring(j.seat), table.concat(held, ",")))
            log(fare_state(fare, cab))
            end_job(Text.get(Text.TRIP_CANCELED), true)
            return
        end
        if fp ~= nil and cp ~= nil then
            if d < j.closest - 0.3 then
                j.closest = d
                j.stuck = 0
            elseif d > STUCK_RANGE then
                j.stuck += dt
            end
            if j.stuck > STUCK_SECONDS and d < 15 and not j.approached then
                -- The same seat after the walk: a switched seat sends the fare to the other side and back.
                j.approached = true
                local at_side = if Cabs.is_bike(cab) then j.side else Cabs.side_of_seat(cab, j.seat :: number) or j.side
                local side = if at_side ~= nil then Board.beside(cab, at_side :: string, Cabs.door_of_seat(cab, j.seat :: number)) else nil
                if side ~= nil and Walk.start(fare, side :: Point, 1.0, false, nil, pace_of(j)) then
                    Bench.forget(fare)
                    j.approach = true
                    j.stuck = 0
                    j.closest = math.huge
                    log(string.format("fare stuck %.1f m from the cab: walks to its side first", d))
                    return
                end
            end
            if j.stuck > STUCK_SECONDS and d < 15 and #(j.seats :: { number }) > 0 then
                log(string.format("fare stuck %.1f m from the cab", d))
                enter(j, fare, cab)
                return
            end
            -- Getting in (door open, climbing in) is not standing beside the cab.
            local oke, entering = call("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", fare, cab, true, false, false)
            local door_open = false
            for _, door in PASSENGER_DOORS do
                local okr, r = call("VEHICLE::GET_VEHICLE_DOOR_ANGLE_RATIO", "h,i32->f32", cab, door)
                door_open = door_open or (okr and type(r) == "number" and r > 0.05)
            end
            local idle = d <= STUCK_RANGE and not (oke and entering) and not door_open
            j.beside = if idle then (j.beside or 0) + dt else 0
            if (j.beside :: number) > BESIDE_SECONDS and Bench.goes_over(fare) then
                log(string.format("fare beside the cab for %.0f s, nothing came of the way over the bench", j.beside :: number))
                enter(j, fare, cab, j.seat)
                return
            end
            if (j.beside :: number) > BESIDE_SECONDS and #(j.seats :: { number }) > 0 then
                log(string.format("fare beside the cab for %.0f s, not seated: next seat", j.beside :: number))
                enter(j, fare, cab)
                return
            end
        end
        if j.timer > BOARD_LIMIT then
            log("fare did not get in: " .. fare_state(fare, cab))
            end_job(Text.get(Text.TRIP_CANCELED), true)
        end
        return
    end

    if j.phase == "choose_dest" then
        if j.fare ~= nil then
            Person.keep_seated(j.fare :: string)
        end
        if j.group ~= nil then
            Group.ride_tick(j.group, math.huge, dt)
        end
        if j.choice == nil then
            if U.clock < (j.dest_retry_at or 0) then
                return
            end
            local wish = j.wish or 1500
            j.choice = Pick.destination_choice(start_from(at, j.pickup), wish, j.pickup, j.band_lo or wish * 0.8, j.band_hi or wish * 1.2,
                true)
            no_rush(j)
        end
        local c = j.choice :: Pick.Choice
        Pick.choose_tick(c, dt)
        if not c.done then
            return
        end
        j.choice = nil
        if c.result == nil then
            local n = (j.dest_tries or 0) + 1
            j.dest_tries = n
            j.dest_retry_at = U.clock + (if n == 1 then 0 else DEST_RETRY_WAIT)
            log(string.format("no destination with a route (search %d): searching wider from the cab", n))
            return
        end
        local dest = c.result :: Place
        local route = c.length
        local s = j.stops
        if s ~= nil then
            Stops.fit(s, people_of(j))
            dest, route = Stops.now(s).place, Stops.way(Stops.now(s))
            log(string.format("%d stops: %s", #s.stops, Stops.words(s)))
        end
        j.dest = dest
        j.route_m = c.length or distance(at, dest)
        Pay.start(cab, route or j.route_m :: number)
        ride_begins(j)
        if not j.dest_marked then
            Pick.mark(dest)
        end
        j.phase = "ride"
        j.timer = 0
        cab_light(cab, false)
        Marks.second(nil)
        Marks.target(Marks.STYLE_PLACE, dest, nil, Marks.NAME_DEST)
        log(string.format("destination %s at %.1f %.1f, %.1f km straight, route %s", dest.name, dest.x, dest.y,
            distance(at, dest) / 1000, if route then string.format("%.1f km", (route :: number) / 1000) else "?"))
        leg_line(j)
        local sh = shift
        if sh ~= nil and s == nil then
            sh.stop = dest
        end
        if sh ~= nil and sh.choosing == nil then
            plan_ahead(sh, if s ~= nil then Stops.last(s).place else dest)
        end
        return
    end

    if j.phase == "ride" then
        local fare = j.fare :: string
        local dest = j.dest :: Place
        local s = j.stops
        local more = s ~= nil and Stops.after(s) ~= nil
        Person.keep_seated(fare)
        loosen(j, fare)
        local v = speed(cab)
        j.driven, j.aboard = (j.driven or 0) + v * dt, (j.aboard or 0) + dt
        if v >= STOPPED then
            j.rolled, j.stood, j.stand_warned = (j.rolled or 0) + dt, 0, nil
        else
            j.stood = (j.stood or 0) + dt
        end
        phone_tick(j, fare, dt, distance(at, if s ~= nil then Stops.last(s).place else dest))
        Pay.tick(dt)
        if j.leaves ~= nil then
            Board.stop_line(still_in(j) and in_cab, v)
        end
        local stood = j.stood or 0
        if stood >= STAND_LIMIT and distance(at, dest) >= ARRIVE_RANGE then
            log(string.format("the cab stood %.0f s with the fare aboard: the fare leaves", stood))
            end_job(Text.get(Text.TRIP_CANCELED), true, nil, nil, true)
            return
        elseif stood >= STAND_WARN and not j.stand_warned then
            j.stand_warned = true
            log(string.format("the cab stands %.0f s with the fare aboard: the line says where to again", stood))
            leg_line(j)
        end
        local sh = shift
        if sh ~= nil then
            next_ride_tick(sh, if s ~= nil then Stops.last(s).place else dest, dt)
        end
        if j.doors_at ~= nil and U.clock >= (j.doors_at :: number) then
            j.doors_at = nil
            Fare.shut_doors(cab)
        end
        -- The check reads false for single frames (a bump): only a lasting "not seated" counts.
        local oks, seated = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", fare, cab)
        if oks and not seated and (j.on_seat or 0) > ON_SEAT_SECONDS then
            oks, seated = call("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", fare, cab, false, false, false)
        end
        if oks and not seated then
            if j.unseated == 0 then
                log("fare not seated (watching): " .. fare_state(fare, cab))
            end
            j.unseated += dt
            if j.unseated > UNSEATED_LIMIT then
                out_on_the_way(j, fare, at)
                return
            end
        elseif j.unseated > 0 then
            log(string.format("fare seated again after %.2f s", j.unseated))
            j.unseated = 0
        end
        local gone = if j.group ~= nil then Group.ride_tick(j.group, UNSEATED_LIMIT, dt) else nil
        if gone ~= nil then
            out_on_the_way(j, gone :: string, at)
            return
        end
        if not j.walk_planned and distance(at, dest) < PLAN_AHEAD then
            j.walk_planned = true
            if more and j.group ~= nil then
                j.outs = Group.first_out(j.group, Stops.now(s :: Stops.Chain).out, dest.front)
                Fare.plan_ahead((j.outs :: { string })[1], dest, dest.front, nil, own_house(dest))
            elseif dest.home and dest.door == nil then
                Fare.plan_ahead(fare, dest, nil, dest.yard, own_house(dest), people_of(j))
            else
                Fare.plan_ahead(fare, dest, dest.front, nil, own_house(dest))
            end
        end
        if distance(at, dest) < ARRIVE_RANGE and speed(cab) < STOPPED then
            if more then
                stop_on_the_way(j, s :: Stops.Chain, dest)
                return
            end
            arrive(j, fare, cab, dest)
        end
        return
    end

    if j.phase == "stop" then
        local fare = j.fare :: string
        local s = j.stops :: Stops.Chain
        Person.keep_seated(fare)
        Group.ride_tick(j.group :: Group.Group, math.huge, dt)
        loosen(j, fare)
        Pay.tick(dt)
        local inside = still_in(j)
        Board.stop_line(inside and in_cab, speed(cab))
        if inside then
            if j.timer > LEAVE_LIMIT then
                log(string.format("still in the cab %.0f s after the stop: the ride goes on", j.timer))
                to_next_stop(j, s)
            end
            return
        end
        j.out_since = j.out_since or U.clock
        if not Fare.door_open(cab) or U.clock - (j.out_since :: number) > DOOR_LIMIT then
            log(string.format("out %.1f s after the stop: the ride goes on", j.timer))
            to_next_stop(j, s)
        end
        return
    end

    if j.phase == "leave" then
        local fare = j.fare :: string
        local out, slides = true, false
        if j.group ~= nil then
            local yard = j.yard_after
            out, slides = Group.all_out(j.group, j.door_after or (if yard ~= nil then yard.back else nil), (j.dest :: Place).traffic,
                speed(cab) < STOPPED, dt)
        end
        local sliding = Exit.sliding(fare, dt, speed(cab) < STOPPED) or slides
        Board.stop_line(sliding and in_cab, speed(cab))
        if sliding then
            j.timer = 0
            return
        end
        local oks, seated = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", fare, cab)
        if not out and j.timer <= LEAVE_LIMIT then
            return
        end
        if (oks and not seated) or j.timer > LEAVE_LIMIT then
            end_job(nil)
        end
    end
end

function M.doing(): string
    local crew = if job ~= nil then (job :: Job).crew else nil
    return if crew ~= nil then "getaway ride: " .. crew.phase elseif job ~= nil then "ride: " .. (job :: Job).phase elseif shift ~= nil then "between rides" else "no shift"
end

function M.on_shift(): boolean
    return shift ~= nil
end

function M.busy(): boolean
    return shift ~= nil or job ~= nil
end

local function fare_aboard(): boolean
    local j = job
    return j ~= nil and j.fare ~= nil and (j.phase == "ride" or j.phase == "stop" or j.phase == "choose_dest")
end

function M.on_ride(): boolean
    return job ~= nil
end

function M.held(): boolean
    return held(job)
end

function M.team(): boolean
    local crew = if job ~= nil then (job :: Job).crew else nil
    return crew ~= nil and crew.foot == true
end

function M.with_two(): boolean
    local crew = if job ~= nil then (job :: Job).crew else nil
    return crew ~= nil and Getaway.with_driver(crew)
end

function M.cab(): string?
    return if shift ~= nil and (Seat.inside or held(job)) then (shift :: Shift).cab else nil
end

function M.last_cab(): string?
    return if shift ~= nil then (shift :: Shift).cab else nil
end

function M.lapses_in(): number?
    local j = job
    return if j ~= nil and not held(j) then LAPSES - (j.carless or 0) else nil
end

function M.near_fare(): number?
    local j, ped = job, H.player_ped()
    if j == nil or j.fare == nil or ped == nil or held(j) or j.phase == "along" then
        return nil
    end
    local at, fp = position(ped), position(j.fare :: string)
    return if at ~= nil and fp ~= nil and distance(at, fp) < BOARD_RANGE then guests(j) else nil
end

function M.patience(): (number, number)
    return WAITS_SECONDS * (if fare_aboard() then 0.5 else 1), WAITS_METRES
end

function M.lose_ride()
    local j = job
    if j ~= nil and j.crew ~= nil and held(j) then
        getaway_failed(j)
    else
        end_job(Text.get(Text.TRIP_CANCELED), true)
    end
end

function M.back()
    local j = job
    if j == nil then
        return
    end
    leg_line(j)
    if fare_aboard() then
        back_line(j.fare)
    end
end

M.start_shift = start_shift
M.stop_shift = stop_shift

function M.dismissal(): (string?, string?)
    local why, words = dismissed, dismissed_words
    dismissed, dismissed_words = nil, nil
    return why, words
end
M.offline_text = offline_text

function M.shift_tick(dt: number)
    U.real_tick()
    shift_tick(dt)
    local sh, cab = shift, M.cab()
    local p = if cab ~= nil then position(cab) else nil
    if sh ~= nil and p ~= nil then
        Donor.tick(p, dt, sh.donors)
    end
end

function M.ride_tick(dt: number)
    Group.tick(dt)
    local j = job
    if j ~= nil then
        step(j, dt)
    end
    Getaway.tick(dt)
    Exit.tick()
    Bench.tick()
end

return M
