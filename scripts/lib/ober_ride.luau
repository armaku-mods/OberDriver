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
local Rush = require("ober_rush")
local U = require("ober_util")

local call, log, hud, handle_buffer = U.call, U.log, U.hud, U.handle_buffer
local distance, position, speed, exists, model_of = U.distance, U.position, U.speed, U.exists, U.model_of
Pick.init(call, log)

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
local RUSH_SHARE = 1 / 6
local SPAWN_RANGE = 150
local SHOW_FARE = 40
local BOARD_RANGE = 40
-- Stops keep 25 m from a crossing's centre: within this range the cab stands clear of it.
local ARRIVE_RANGE = 9
local STOPPED = 1.0 -- m/s
-- A lower speed gate comes too late: braking hard, the cab stands before the fare sets off.
local MEET_RANGE, MEET_SPEED, MEET_GIVE_UP = 25, 10.0, 14.0
-- Often and close: a runner is at the old place before a slower aim comes.
local MEET_AIM_EVERY, MEET_AIM_MOVED = 1, 3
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
local FIRST_FARE_DELAY = 3
local FIND_LIMIT = 5
local SEARCH_SAID = 4
local SPAWN_TRIES = 3
local RETRY_EVERY = 2
local BOARD_LIMIT = 30
-- Planned only near the stop: from farther off the cab's halt and the walk's start are not known yet.
local PLAN_AHEAD = 20
local PORCH_START = 80
local LEAVE_LIMIT = 10
-- The enter task alone over a long walk runs out of time or into obstacles.
local DOOR_ENTER = 12
-- A moment of slow rolling is no stop: the fare would step onto the road.
local STANDS_SECONDS, STANDS_NEAR = 1, 12
local MOVED_ON, SPOT_LEFT = 3, 4
local UPPER_FLOOR = Spot.UPPER_FLOOR
local SOURCE_RANGE = 120
-- SET_PED_CONFIG_FLAG ids: ePedScriptConfigFlags indices of 1.0.2.1.
local PCF_DISABLE_PANIC_IN_VEHICLE = 69
local PCF_DONT_CLOSE_VEHICLE_DOOR = 546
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
    door_cand: Point?,
    door_ask: number?,
    door_done: boolean?,
    spot_cleared: string?,
    door_cleared: string?,
    door_at: Point?,
    variant: string?,
    spawn_decided: boolean?,
    porch: boolean?,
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
    full: boolean?,
    seats_at: number?,
    locked: boolean?,
    lock_read: number?,
    from_door: boolean?,
    walking: boolean,
    meeting: Point?,
    meet_aim: number?,
    unwaiting: boolean?,
    unwait_at: number?,
    hails: boolean?,
    hailed: boolean?,
    hailed_at: number?,
    noticed: boolean?,
    door_after: Point?,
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
    seated_at: number?,
    danger_t: number?,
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
    no_way: boolean?,
    stood_at: Point?,
    still: number?,
    seat: number?,
    approach: boolean?,
    approached: boolean?,
    rush: boolean?,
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
type Plan = { pick: Pick.Choice, dest: Pick.Choice?, wide: boolean, wish: number, lo: number, hi: number,
    floor: number?, done: boolean, rush: boolean?, limit: number? }
-- After a decline the next offer waits (offer_at): hammering Decline must not spin through the town.
-- `parting`: when the last ride ended at its stop, until the goodbye there is over.
type Shift = { cab: string, next_at: number?, choosing: Plan?, offered: Plan?, alt: Plan?, ready: Plan?,
    offer_at: number?, searching: number?, stop: Place?, away: boolean?, parting: number?, seats_at: number?,
    hands_until: number? }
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
    if p == nil or not p.done or p.dest == nil then
        return nil, nil, nil
    end
    local d = p.dest :: Pick.Choice
    if d.result == nil or d.length == nil then
        return nil, nil, nil
    end
    return p.pick.result, d.result, d.length
end

local function current_cab(): (string?, string?)
    local ped = H.player_ped()
    if ped == nil then
        return nil, "no player"
    end
    local veh = H.current_vehicle(ped)
    if veh == nil then
        return nil, "not in a car"
    end
    local okd, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", veh, -1)
    if not okd or driver ~= ped then
        return nil, "not at the wheel"
    end
    -- A wreck is no cab: a shift begun in one ends with its first ride.
    local okx, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", veh)
    if okx and dead then
        return nil, "the car is destroyed"
    end
    return veh, nil
end

local function at_wheel(): boolean
    local ped = H.player_ped()
    if ped == nil then
        return false
    end
    local veh = H.current_vehicle(ped)
    if veh == nil then
        return false
    end
    local ok, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", veh, -1)
    return ok and driver == ped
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

local function end_job(text: string?, failed: boolean?, fled: boolean?, dragged: boolean?, angry: boolean?, own: boolean?)
    local j = job
    if j == nil then
        return
    end
    phone_off(j)
    Marks.clear_all()
    Line.off("leg")
    Line.off("stop")
    Line.off("full")
    Pick.cancel(j.choice)
    Pay.cancel()
    Rush.stop()
    Nav.drop(j.spot_ask)
    Nav.drop(j.door_ask)
    Spot.release()
    if failed and not fled and j.fare ~= nil then
        if angry then
            Voice.say(j.fare, if math.random() < 0.5 then Voice.FARE_FURIOUS else Voice.FARE_FURIOUS_TOO, 0, H.player_ped())
        else
            Voice.say(j.fare, Voice.FARE_CANCELLED)
        end
        Voice.say(H.player_ped(), Voice.DRIVER_CANCELLED, 1.5)
    end
    if j.fare ~= nil then
        Board.forget(j.fare :: string)
        Walk.forget(j.fare :: string)
        Exit.forget(j.fare :: string)
        if dragged then
            Fare.dragged(j.fare :: string, j.cab)
        elseif own then
            Fare.own(j.fare :: string)
        elseif fled then
            Fare.flee(j.fare :: string)
        else
            -- The last two: the ride broke off on the way; a rush ride's fare runs.
            Fare.release(j.fare :: string, j.cab, j.door_after, j.yard_after, j.home_after, j.no_way_after, j.phase ~= "leave",
                j.rush and j.phase == "leave")
        end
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
        if failed then
            -- Planned from a destination the cab never reached.
            plan_cancel(sh.choosing)
            sh.choosing = nil
        end
        sh.next_at = U.clock + (if failed then NEXT_AFTER_FAIL else NEXT_AFTER_DROP) + next_more()
        sh.parting = if failed then nil else U.clock
        sh.seats_at = U.clock + SEATS_AFTER_STOP
    end
end

local function stop_shift(text: string?, failed: boolean?)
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
    end_job(nil, failed)
    Donor.release()
    shift = nil
    Line.clear()
    if text ~= nil then
        Line.note(text, true)
    end
end

-- A spawned ped is invisible and unclothed until it takes the outfit of a ped of its model.
local function dress(fare: string, model: string?, source: string?, near: Point): boolean
    local src = source
    if src == nil or not exists(src) or model_of(src) ~= model then
        src = nil
        for _, p in Peds.walkers(near.x, near.y, near.z, SPAWN_RANGE) do
            if p ~= fare and model_of(p) == model then
                src = p
                break
            end
        end
    end
    if src == nil then
        log("no ped of model " .. tostring(model) .. " to copy an outfit from")
        return false
    end
    local okr, coll = call("MISC::_REQUEST_OUTFIT_COLLECTION", "->u32")
    if not okr or bit32.band(coll :: number, 0xFFFF) == 0xFFFF then
        log("no outfit collection")
        return false
    end
    local okc, copied = call("MISC::_COPY_APPEARANCE_OF_PED_TO_OUTFIT_COLLECTION", "h,u32->b", src, coll)
    if not okc or not copied then
        okc, copied = call("MISC::_COPY_PED_OUTFIT_TO_COLLECTION", "h,u32->b", src, coll)
    end
    local applied = false
    if okc and copied then
        local oka, a = call("MISC::_FORCE_APPLY_OUTFIT_AND_OVERRIDES_FROM_COLLECTION_TO_PED",
            "u32,u64,h,u64,u64,u32->b", coll, 0, fare, 0, 0, 0)
        applied = oka and a == true
        if not applied then
            local okb, b = call("MISC::_FORCE_APPLY_OUTFIT_FROM_COLLECTION_TO_PED", "u32,u64,h,u32->b", coll, 0, fare, 0)
            applied = okb and b == true
        end
    end
    call("MISC::_RELEASE_OUTFIT_COLLECTION", "u32->", coll)
    call("ENTITY::RESET_ENTITY_ALPHA", "h->", fare)
    call("ENTITY::SET_ENTITY_VISIBLE", "h,b->", fare, true)
    log(string.format("outfit copied=%s applied=%s", tostring(copied), tostring(applied)))
    return applied
end

-- Open grounds are houses in the data but have a name: not a home.
local function own_house(p: Place): boolean
    return p.home == true and (p.label or 0) == 0
end

-- In the player's relationship group: let go otherwise, fares attack.
local function befriend(ped: string)
    local player = H.player_ped()
    if player == nil then
        return
    end
    local okp, group = call("PED::GET_PED_RELATIONSHIP_GROUP_HASH", "h->u32", player)
    local okf, was = call("PED::GET_PED_RELATIONSHIP_GROUP_HASH", "h->u32", ped)
    if not okp then
        return
    end
    call("PED::SET_PED_RELATIONSHIP_GROUP_DEFAULT_HASH", "h,u32->", ped, group)
    call("PED::SET_PED_RELATIONSHIP_GROUP_HASH", "h,u32->", ped, group)
    Mind.remember(ped, if okf then was :: number else nil)
    log(string.format("fare relationship group %08X -> %08X (the player's)", if okf then was :: number else 0,
        group :: number))
end

-- A rush ride's fare runs to the cab.
local ENTER_RUN = 2.0
local function pace_of(j: Job): number?
    return if j.rush then 2 else nil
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

local function unwait(j: Job, fare: string): boolean
    if keeps(j) then
        if not j.phone_kept then
            j.phone_kept = true
            log("the fare keeps the phone in the hand")
        end
        return true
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
    if not j.hails or j.hailed or not in_sight(fare, cab) then
        return
    end
    j.hailed, j.hailed_at = true, U.clock
    log(string.format("the fare greets the cab from %.0f m", d))
    Voice.say(fare, Voice.FARE_HAILS, 0, H.player_ped())
end

local function wait_on(j: Job, fare: string): string
    local how = Fare.wait(fare, j.phone_away or j.noticed, j.rush)
    j.on_phone = how == Fare.ON_PHONE
    return how
end

local function take_fare(j: Job, ped: string, how: string)
    j.fare = ped
    call("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", ped, true, true)
    call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, true)
    -- A panicking passenger leaves a moving car.
    call("PED::SET_PED_CONFIG_FLAG", "h,i32,b->", ped, PCF_DISABLE_PANIC_IN_VEHICLE, true)
    call("PED::SET_PED_CONFIG_FLAG", "h,i32,b->", ped, PCF_DONT_CLOSE_VEHICLE_DOOR, false)
    -- As the game's scripts turn gestures on for someone who speaks to the player.
    call("PED::SET_PED_CAN_PLAY_GESTURE_ANIMS", "h,b,i32->", ped, true, 2)
    j.hails = math.random() < HAIL_SHARE
    j.phone_ride = not j.rush and math.random() < PHONE_SHARE
    j.keeps_phone = math.random() < PHONE_KEEP
    befriend(ped)
    -- A spawned ped without a task hangs a little above the ground until it gets one.
    call("ENTITY::PLACE_ENTITY_ON_GROUND_PROPERLY", "h,b->b", ped, false)
    local how_wait: string
    local spot = j.spot
    local born = position(ped)
    local up = if born ~= nil and spot ~= nil then born.z - (spot :: Point).z else 0
    if how == "spawned" and j.porch then
        how_wait = "at the door until the cab stops, " .. wait_on(j, ped)
    elseif how == "spawned" and (j.spawn_at ~= nil or up > UPPER_FLOOR) and spot ~= nil
        and Walk.start(ped, spot :: Point, 0.5, false, if up > UPPER_FLOOR then 1.0 else nil, pace_of(j)) then
        j.walking = true
        j.from_door = j.variant == "door"
        how_wait = if j.from_door then "comes out of the door"
            elseif j.spawn_at ~= nil then "walks to the spot"
            else string.format("walks down from %.1f m above the spot", up)
    else
        j.porch = false
        how_wait = wait_on(j, ped)
    end
    j.phase = "wait"
    j.timer = 0
    local model = model_of(ped)
    local fp = position(ped)
    log(string.format("fare %s (model %s, %s, %.0f m from the spot), waits: %s", how, tostring(model),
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

-- Far from the player the road nodes may not be loaded: one start at the pickup itself then.
local function plan_ride(from: Point, rush: boolean?): Plan
    math.randomseed(math.floor(U.clock * 1000 + from.x * 7 + from.y * 13) + Pick.session * 7919)
    if rush then
        return { pick = Pick.pickup_choice(from, Donor.get() ~= nil), dest = nil, wide = false,
            wish = (Pick.RUSH_MIN + Pick.RIDE_MAX) / 2, lo = Pick.RUSH_MIN, hi = Pick.RIDE_MAX, done = false, rush = true }
    end
    local band, wish = draw_wish()
    return { pick = Pick.pickup_choice(from, Donor.get() ~= nil), dest = nil, wide = false, wish = wish,
        lo = band.lo, hi = band.hi, done = false }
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
        p.done = true
        return
    end
    local d = p.dest
    if d == nil then
        local q = pickup :: Place
        ride_over_way(p, p.pick.length)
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
    if p.rush and (c.result == nil or c.length == nil) then
        local band, wish = draw_wish()
        p.rush, p.lo, p.hi, p.wish, p.floor, p.dest = nil, band.lo, band.hi, wish, nil, nil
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
    job = {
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

local function begin_pickup(sh: Shift, from: Point, rush: boolean?)
    sh.choosing = plan_ride(from, rush)
end

local function plan_ahead(sh: Shift, dest: Place)
    local rush = math.random() < RUSH_SHARE
    begin_pickup(sh, start_from(dest, dest), rush)
    log(if rush then "next ride planned ahead from the destination: a rush ride" else "next ride planned ahead from the destination")
end

-- At a stop the cab plans from that stop's gate: from the end of a track every route comes back empty.
local function from_cab(sh: Shift, here: Point): Point
    return if sh.stop ~= nil then start_from(here, sh.stop :: Place) else here
end

-- No route on the map: it would run from the cab, not from the pickup.
local function offer(sh: Shift, p: Plan)
    local here = position(sh.cab)
    local pickup, dest, length = planned(p)
    local q, d = pickup :: Place, dest :: Place
    sh.offered = p
    sh.searching = nil
    Line.off("search")
    Pick.mark(q)
    Pick.mark(d)
    local limit = if p.rush then Pay.limit(length :: number, p.pick.length) else nil
    p.limit = limit
    log(string.format("offer: %s %.1f km to %s at %.1f %.1f, pickup %s at %.1f %.1f (%s from the cab)",
        if limit ~= nil then string.format("rush ride (a place of kind %d, limit %.0f s)", d.rush or 0, limit) else "ride",
        (length :: number) / 1000, d.name, d.x, d.y, q.name, q.x, q.y,
        if p.pick.length ~= nil then string.format("%.1f km", (p.pick.length :: number) / 1000) else "?"))
    Offer.start(Text.offer(q, p.pick.length, d, length :: number, limit), q, d)
    if sh.alt == nil and here ~= nil then
        sh.alt = plan_ride(from_cab(sh, here :: Point))
    end
end

local function offer_tick(sh: Shift, dt: number)
    local alt = sh.alt
    if alt ~= nil then
        plan_tick(alt, dt)
    end
    local answer = Offer.tick(dt, Seat.sits, sh.cab)
    if answer == nil then
        return
    end
    local p = sh.offered :: Plan
    sh.offered = nil
    if answer ~= "decline" then
        plan_cancel(alt)
        sh.alt = nil
        start_ride(sh.cab, p)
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
    if p == nil then
        local here = position(sh.cab)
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
    if U.clock < (sh.offer_at or 0) then
        sh.ready = p
        return
    end
    offer(sh, p)
end

-- At a shift's start an item in the driver's hand goes at once; the phone is still on its way out of the hand for a
-- moment, hence the seconds.
local HANDS_AT_START = 6

local function start_shift()
    local cab, why = current_cab()
    if cab == nil then
        log("no shift: " .. tostring(why))
        return
    end
    shift = { cab = cab, next_at = U.clock + FIRST_FARE_DELAY, hands_until = U.clock + HANDS_AT_START }
    hud(6, Text.TITLE, 4)
    Line.hold(4.5)
    log("shift started")
end

local function cab_lost(cab: string): boolean
    local why = nil
    if not exists(cab) then
        why = "gone from the world"
    else
        local okd, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", cab)
        why = if okd and dead then "destroyed" else nil
    end
    if why == nil then
        return false
    end
    -- Not read while paused: said once.
    if dismissed == nil then
        log("cab " .. (why :: string) .. ": shift ends")
        dismissed = "the cab is " .. (why :: string)
    end
    return true
end

-- None of a fare's seats is free when a ride is to be looked for or offered: the shift ends with the game's words
-- for it. Asked of the game once a second.
local function no_seat(sh: Shift): boolean
    if U.clock < (sh.seats_at or 0) then
        return false
    end
    sh.seats_at = U.clock + SEATS_EVERY
    if #Cabs.free_seats(sh.cab, nil) > 0 then
        return false
    end
    if dismissed == nil then
        log("no seat of a fare's is free when a ride is to be looked for: the shift ends")
        dismissed = "no seat of a fare's is free"
        dismissed_words = string.format("%s: %s", Text.get(Text.SIGNED_OUT), Text.get(Text.NO_SEATS))
    end
    return true
end

local function shift_tick(dt: number)
    local sh = shift
    if sh == nil or job ~= nil or cab_lost(sh.cab) then
        return
    end
    Marks.away(if Seat.inside then nil else sh.cab)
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
        end
        return
    end
    if not Seat.inside then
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
    -- asked here and not during the wait: the fare of the ride before holds their seat until they are out of the cab;
    -- and only with the driver seated (the seats are read through the one who sits in the car)
    if Seat.sits and no_seat(sh) then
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
        if not j.spawn_decided then
            j.spawn_decided = true
            if (j.variant == "door" or j.variant == "porch") and j.door_at ~= nil then
                if Nav.visible(j.door_at :: Point, 1.5) then
                    log("the door is in view: the fare waits at the street instead")
                    j.variant = "street"
                else
                    j.spawn_at = j.door_at
                    j.porch = j.variant == "porch"
                end
            end
        end
        if j.spawn_at == nil and cab_at ~= nil and distance(cab_at, spot) < Spot.SPAWN_GAP then
            j.spawn_at = Spot.away_spawn(spot, cab_at, j.door_at)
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
            street_heading(j, born))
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
    if Board.around(fare, cab, side, pace_of(j)) then
        j.around = seat
        log(string.format("fare walks around the cab to seat %d", seat))
        return true
    end
    j.round = (j.round or 0) + 1
    local door = Board.beside(cab, side)
    if (j.round :: number) <= ROUND_TRIES and door ~= nil and Walk.start(fare, door :: Point, 0.3, false, nil, pace_of(j)) then
        j.approach = true
        log(string.format("no end of the cab is free: the game's own walk to its %s side", side))
        return true
    end
    return false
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
    call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", fare, cab, 30000, seat, if j.rush then ENTER_RUN else 1.0, 0)
    log(string.format("enter task, seat %d (%d more to try)", s, #seats))
end

local function waits_again(j: Job, fare: string, fp: Point, why: string)
    j.phase = "wait"
    j.around, j.approach, j.approached, j.round, j.no_way, j.still = nil, false, nil, nil, nil, 0
    Board.forget(fare)
    Walk.forget(fare)
    call("TASK::CLEAR_PED_TASKS", "h,b->", fare, false)
    Marks.target(Marks.STYLE_FARE, fp, fare, Marks.NAME_FARE)
    -- The cab only rolled on: sent back to the spot, the fare would turn away from a cab a few metres off.
    local at, v = position(j.cab), speed(j.cab)
    if Seat.sits and at ~= nil and distance(at, fp) < MEET_RANGE and v < MEET_GIVE_UP then
        if v >= STOPPED and Walk.start(fare, at, 3, false, nil, pace_of(j)) then
            j.meeting, j.meet_aim = at, 0
            log(string.format("%s: the fare comes after it (%.1f m/s, %.0f m)", why, v, distance(at, fp)))
        else
            log(string.format("%s: it stands %.0f m off, the fare stays where they are", why, distance(at, fp)))
        end
        return
    end
    local back = distance(fp, j.spot :: Point)
    if back > SPOT_LEFT and Walk.start(fare, j.spot :: Point, 0.5) then
        j.walking = true
        j.from_door = false
        log(string.format("%s: the fare goes back to the spot, %.0f m", why, back))
    else
        log(string.format("%s: the fare waits again: %s", why, wait_on(j, fare)))
    end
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

-- Garage doors give every passenger of the player's car this task (53): a riding fare cancels it.
local TASK_LEAVE_ANY_VEHICLE = 53
local function keep_seated(fare: string)
    local ok, st = call("TASK::GET_SCRIPT_TASK_STATUS", "h,i32->i32", fare, TASK_LEAVE_ANY_VEHICLE)
    if ok and (st == 0 or st == 1) then
        call("TASK::CLEAR_PED_TASKS", "h,b->", fare, false)
        log(string.format("fare told to leave the cab by the game (task status %d): cancelled", st))
    end
end

local function leg_line(j: Job)
    if not Seat.inside then
        return
    end
    local here = position(j.cab)
    if j.phase == "ride" then
        Line.leg(Text.ride_to(j.dest :: Place, here))
    elseif j.phase == "pickup" or j.phase == "find" or j.phase == "wait" then
        Line.leg(Text.go_to(j.pickup, here))
    end
end

local function step(j: Job, dt: number)
    j.timer += dt
    local cab = j.cab
    if cab_lost(cab) then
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
    Marks.away(if Seat.inside then nil else cab)
    Marks.tick(dt)
    if j.fare ~= nil then
        local fare = j.fare :: string
        local okf, gone = call("PED::IS_PED_DEAD_OR_DYING", "h,b->b", fare, true)
        if not exists(fare) or (okf and gone) then
            log(if exists(fare) then "fare dead (" .. death_of(fare) .. ")" else "fare gone from the world")
            Board.forget(fare)
            Exit.forget(fare)
            Fare.lost(fare)
            j.fare = nil
            end_job(Text.get(Text.TRIP_CANCELED), true)
            return
        end
        -- The bit holds while they are pulled; a dragged-out fare never gets in again.
        local okj, pulled = call("PED::IS_PED_BEING_JACKED", "h->b", fare)
        if okj and pulled == true then
            local okw, who = call("PED::GET_PEDS_JACKER", "h->h", fare)
            local by_driver = okw and ped ~= nil and who == ped
            log(string.format("the fare is dragged out of the cab by %s (%s): the ride is over", if by_driver then "the driver"
                else "someone else", j.phase))
            if by_driver then
                end_job(nil, true, true, true)
                dismissed = "the fare was dragged out of the cab"
            else
                end_job(Text.get(Text.TRIP_CANCELED), true, true)
            end
            return
        end
        if j.phase == "wait" or j.phase == "board" then
            j.danger_t = (j.danger_t or 0) + dt
            if (j.danger_t :: number) >= Fare.DANGER_EVERY then
                j.danger_t = 0
                local okv, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", fare, false, false, false)
                local fp = position(fare)
                local why = if fp ~= nil and not (okv and riding) then Fare.danger(fp :: Point, ped) else nil
                if why ~= nil then
                    log(string.format("danger near the waiting fare (%s, %s): they flee, ride cancelled", why, j.phase))
                    end_job(Text.get(Text.TRIP_CANCELED), true, true)
                    return
                end
            end
        end
    end
    -- The last of a fare's seats taken on the way to them: ride and shift end at once, with the game's words for it.
    -- Asked once a second with the driver at the wheel (the seats are read through the one who sits in the car), until
    -- the fare is to get in: from there the boarding has the seats.
    if in_cab and (j.phase == "pickup" or j.phase == "find" or j.phase == "wait") and U.clock >= (j.seats_at or 0) then
        j.seats_at = U.clock + SEATS_EVERY
        if #Cabs.free_seats(cab, nil) == 0 then
            log(string.format("no seat of a fare's is free on the way to them (%s): ride and shift end", j.phase))
            dismissed = "no seat of a fare's is free"
            dismissed_words = string.format("%s: %s", Text.get(Text.SIGNED_OUT), Text.get(Text.NO_SEATS))
            return
        end
    end
    local at = position(cab)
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
        if j.spot == nil or not j.door_done then
            local state = Spot.settle(j, distance(at, j.pickup))
            if state == "failed" then
                end_job(Text.get(Text.TRIP_CANCELED), true)
                return
            end
            if state ~= "done" then
                return
            end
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
            if dress(ped_found :: string, j.model, j.source, spot) then
                Donor.release(j.source)
                take_fare(j, ped_found :: string, "spawned")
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

    if j.phase == "wait" then
        local fare = j.fare :: string
        local fp = position(fare)
        if fp == nil then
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
        -- The stop stays the target until the fare is in sight: the route does not jump at the last corner.
        if not j.shown and d < SHOW_FARE then
            j.shown = true
            Marks.target(Marks.STYLE_FARE, fp, fare, Marks.NAME_FARE)
        end
        if j.on_phone and not keeps(j) and in_cab and d < PHONE_AWAY and not j.porch and unwait(j, fare) then
            j.phone_away = true
            j.noticed = true
            log(string.format("the cab is near (%.0f m): the phone is away, %s", d, wait_on(j, fare)))
        end
        if not j.noticed and in_cab and not j.porch and not j.on_phone and not j.unwaiting and d < HAIL_FAR and j.meeting == nil
            and not j.walking then
            j.noticed = true
            log(string.format("the cab is near (%.0f m): the fare turns to it, %s", d, wait_on(j, fare)))
        end
        if j.porch and not j.walking and in_cab and distance(at, j.spot :: Point) < PORCH_START
            and unwait(j, fare) then
            j.porch = false
            local up = fp.z - (j.spot :: Point).z
            if Walk.start(fare, j.spot :: Point, 0.5, false, if up > UPPER_FLOOR then 1.0 else nil, pace_of(j)) then
                j.walking = true
                j.from_door = true
                log(string.format("the cab is near: the fare walks out from the door, %.0f m", distance(fp, j.spot :: Point)))
            end
        end
        -- After a crash the cab rolls on without its driver: the fare waits for the player.
        if j.meeting ~= nil then
            if not in_cab or v > MEET_GIVE_UP or d > BOARD_RANGE * 1.5 then
                j.meeting = nil
                Walk.forget(fare)
                call("TASK::CLEAR_PED_TASKS", "h,b->", fare, false)
                log(string.format("%s (%.1f m/s, %.0f m): fare waits again: %s",
                    if in_cab then "cab went on" else "driver off the cab", v, d, wait_on(j, fare)))
                Marks.target(Marks.STYLE_FARE, fp, fare, Marks.NAME_FARE)
            else
                Walk.tick(fare, dt)
                j.meet_aim = (j.meet_aim or 0) + dt
                if (j.meet_aim :: number) > MEET_AIM_EVERY and distance(j.meeting :: Point, at) > MEET_AIM_MOVED then
                    j.meet_aim = 0
                    j.meeting = at
                    Walk.start(fare, at, 3, false, nil, pace_of(j))
                end
            end
        elseif in_cab and not j.walking and d < MEET_RANGE and v >= STOPPED and v < MEET_SPEED
            and unwait(j, fare) then
            if Walk.start(fare, at, 3, false, nil, pace_of(j)) then
                j.porch = false
                j.meeting = at
                j.meet_aim = 0
                log(string.format("fare %s toward the rolling cab (%.1f m/s, %.0f m)", if j.rush then "runs" else "walks", v, d))
                -- The distance at the mark goes with the route: none once the fare comes.
                Marks.end_route()
                hail(j, fare, cab, d)
            end
        end
        Board.stop_line(in_cab and (j.meeting ~= nil or j.walking) and d < MEET_RANGE, v)
        local far_out = j.walking and (math.abs(fp.z - at.z) > UPPER_FLOOR or (j.from_door and d > DOOR_ENTER))
        j.still = if v < STOPPED then (j.still or 0) + dt else 0
        local stands = in_cab and d < BOARD_RANGE and v < STOPPED and (d < STANDS_NEAR or (j.still :: number) >= STANDS_SECONDS)
            and not j.porch and not far_out
        -- The cab stands for the fare and none of their seats is free: they wait on and the line says why. No seat is
        -- ever guessed: sent to "any seat" a fare goes for a place on the cab's body.
        local seats: { number }, side = {}, "unknown side"
        if stands then
            seats, side = rear_seats(cab, fare)
            if #seats == 0 and not j.full then
                log("the cab stands for the fare and no seat of a fare's is free: they wait")
            end
            j.full = #seats == 0
        end
        if j.full and stands then
            Line.set("full", Text.get(Text.NO_SEATS))
        elseif j.full ~= nil then
            j.full = nil
            Line.off("full")
        end
        if stands and #seats > 0 and unwait(j, fare) then
            j.seats = seats
            j.side = side
            log(string.format("fare on the %s, %.0f m away, seats %s", side, d, table.concat(seats, ",")))
            if j.walking or j.meeting ~= nil then
                -- The walk outlives the enter task: seated, the fare would get out to finish it.
                j.walking = false
                j.meeting = nil
                Walk.forget(fare)
                call("TASK::CLEAR_PED_TASKS", "h,b->", fare, false)
            end
            j.stood_at = at
            enter(j, fare, cab)
            hail(j, fare, cab, d)
            Marks.end_route()
            j.phase = "board"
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
        j.held_at = if held then j.held_at or j.timer else nil
        Board.stop_line(in_cab and not held, speed(cab))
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
        if seated then
            local seats = {}
            for s = -1, Cabs.LAST_SEAT do
                local okp, who = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", cab, s)
                if okp and who == fare then
                    table.insert(seats, tostring(s))
                end
            end
            Marks.clear()
            log(string.format("fare seated in seat %s after %.1f s (on it after %.1f s)", table.concat(seats, ","), j.timer,
                j.held_at or j.timer))
            Spot.release()
            if j.dest == nil then
                local driver = H.player_ped()
                local greeting = Voice.DRIVER_GREETS[math.random(1, #Voice.DRIVER_GREETS)]
                local driver_first = math.random() < 0.5
                if driver == nil or math.random() >= HELLO_TALK then
                    local gap = talk_gap()
                    Voice.say(driver, greeting, if driver_first then 0 else gap, fare)
                    Voice.say(fare, Voice.FARE_GREET, if driver_first then gap else 0, driver)
                else
                    local hello: Turn = { who = "driver", ped = driver, context = greeting, to = fare, gap = talk_gap() }
                    local old: Turn = { who = "fare", ped = fare, context = Voice.FARE_GREET, to = driver }
                    local turns: { Turn } = {
                        { who = "fare", ped = fare, context = Voice.FARE_ASKS, to = driver, gap = talk_gap(),
                            or_else = if driver_first then { old } else { old, hello } },
                        { who = "driver", ped = driver, context = Voice.DRIVER_ANSWERS, to = fare,
                            after = if j.hailed_at ~= nil then j.hailed_at + HAIL_MEMORY else nil },
                        { who = "fare", ped = fare, context = Voice.FARE_AGREES, to = driver },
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
            j.seated_at = U.clock
            j.doors_at = U.clock + 1.5
            if j.dest ~= nil then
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
        if fp ~= nil and not held and distance(at, j.stood_at :: Point) > MOVED_ON then
            waits_again(j, fare, fp, "the cab moved on")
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
                local side = if at_side ~= nil then Board.beside(cab, at_side :: string) else nil
                if side ~= nil and Walk.start(fare, side :: Point, 1.0, false, nil, pace_of(j)) then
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
            keep_seated(j.fare :: string)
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
        j.dest = dest
        j.route_m = c.length or distance(at, dest)
        Pay.start(cab, j.route_m :: number)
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
            distance(at, dest) / 1000, if c.length then string.format("%.1f km", (c.length :: number) / 1000) else "?"))
        leg_line(j)
        local sh = shift
        if sh ~= nil then
            sh.stop = dest
        end
        if sh ~= nil and sh.choosing == nil then
            plan_ahead(sh, dest)
        end
        return
    end

    if j.phase == "ride" then
        local fare = j.fare :: string
        local dest = j.dest :: Place
        keep_seated(fare)
        if Seat.inside == (j.loose == true) then
            j.loose, j.loose_at = not Seat.inside, U.clock
            call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", fare, not j.loose)
            log(if j.loose then "the driver is out of the cab: the fare's events are free" else "the driver is back in the cab: the fare's events are blocked again")
        end
        local v = speed(cab)
        j.driven, j.aboard = (j.driven or 0) + v * dt, (j.aboard or 0) + dt
        if v >= STOPPED then
            j.rolled, j.stood, j.stand_warned = (j.rolled or 0) + dt, 0, nil
        else
            j.stood = (j.stood or 0) + dt
        end
        phone_tick(j, fare, dt, distance(at, dest))
        Pay.tick(dt)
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
        if sh ~= nil and sh.choosing ~= nil then
            plan_tick(sh.choosing :: Plan, dt)
        end
        if j.doors_at ~= nil and U.clock >= (j.doors_at :: number) then
            j.doors_at = nil
            Fare.shut_doors(cab)
        end
        -- The check reads false for single frames (a bump): only a lasting "not seated" counts.
        local oks, seated = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", fare, cab)
        if oks and not seated then
            if j.unseated == 0 then
                log("fare not seated (watching): " .. fare_state(fare, cab))
            end
            j.unseated += dt
            if j.unseated > UNSEATED_LIMIT then
                log("fare out on the way: " .. fare_state(fare, cab))
                local _, fleeing = call("PED::IS_PED_FLEEING", "h->b", fare)
                local _, fighting = call("PED::IS_PED_IN_COMBAT", "h,h->b", fare, H.player_ped() or fare)
                local fp = position(fare)
                local freed = j.loose == true or (j.loose_at ~= nil and U.clock - (j.loose_at :: number) < LOOSE_MEMORY)
                if fleeing or fighting or freed then
                    local me = H.player_ped()
                    local mp = if me ~= nil then position(me) else nil
                    log(string.format("the fare left the cab by themselves (fleeing %s, fighting %s, their events free %s, the driver %s m from the cab): the game's from here",
                        tostring(fleeing), tostring(fighting), tostring(freed), if mp ~= nil then string.format("%.0f", distance(at, mp)) else "?"))
                    end_job(Text.get(Text.TRIP_CANCELED), true, true, nil, nil, true)
                    return
                end
                if fp == nil or distance(at, fp) > REBOARD_RANGE then
                    log(string.format("no boarding again: fleeing %s, fighting %s, %s m away", tostring(fleeing),
                        tostring(fighting), if fp ~= nil then string.format("%.0f", distance(at, fp)) else "?"))
                    end_job(Text.get(Text.TRIP_CANCELED), true)
                    return
                end
                j.phase = "wait"
                j.unseated = 0
                j.stood = 0
                Marks.target(Marks.STYLE_FARE, fp :: Point, fare, Marks.NAME_FARE)
                return
            end
        elseif j.unseated > 0 then
            log(string.format("fare seated again after %.2f s", j.unseated))
            j.unseated = 0
        end
        if not j.walk_planned and distance(at, dest) < PLAN_AHEAD then
            j.walk_planned = true
            if dest.home and dest.door == nil then
                Fare.plan_ahead(fare, dest, nil, dest.yard, own_house(dest))
            else
                Fare.plan_ahead(fare, dest, dest.front, nil, own_house(dest))
            end
        end
        if distance(at, dest) < ARRIVE_RANGE and speed(cab) < STOPPED then
            local route_m = j.route_m or distance(j.pickup, dest)
            local fare_price, tip = Pay.finish(cab, route_m)
            Rush.stop()
            local rolled = j.rolled or 0
            if rolled >= 10 then
                pace_m += route_m
                pace_s += rolled
                log(string.format("pace: %.1f km in %.0f s of driving, %.1f m/s; the session's %.1f m/s", route_m / 1000, rolled,
                    route_m / rolled, pace()))
            end
            local driver = H.player_ped()
            local turns: { Turn } = { { who = "fare", ped = fare, context = Voice.FARE_BYE, to = driver, hand = true, out = fare } }
            if driver ~= nil then
                table.insert(turns, { who = "driver", ped = driver, context = stop_answer(driver, fare, tip, fare_price), to = fare,
                    gap = BYE_GAP })
            end
            Voice.talk("goodbye", turns)
            local driven, aboard = j.driven or 0, j.aboard or 0
            Stats.add(route_m, fare_price + tip, Text.area_label(dest), driven, aboard)
            log(string.format("with the fare aboard: %.2f km driven in %.0f s, %.1f m/s; the save's %.1f m/s", driven / 1000, aboard,
                if aboard > 0 then driven / aboard else 0, Stats.speed() or 0))
            local _, in_cash = Pay.credit(fare_price + tip)
            local yard = dest.yard
            Exit.start(fare, cab, if dest.home and dest.door == nil then (if yard ~= nil then yard.back else nil)
                else dest.front, dest.traffic)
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
            hud(11, Text.income(fare_price, tip, in_cash), 3)
            Marks.clear()
            j.phase = "leave"
            j.timer = 0
        end
        return
    end

    if j.phase == "leave" then
        local fare = j.fare :: string
        local sliding = Exit.sliding(fare, dt, speed(cab) < STOPPED)
        Board.stop_line(sliding and in_cab, speed(cab))
        if sliding then
            j.timer = 0
            return
        end
        local oks, seated = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", fare, cab)
        if (oks and not seated) or j.timer > LEAVE_LIMIT then
            end_job(nil)
        end
    end
end

function M.doing(): string
    return if job ~= nil then "ride: " .. (job :: Job).phase elseif shift ~= nil then "between rides" else "no shift"
end

function M.on_shift(): boolean
    return shift ~= nil
end

function M.busy(): boolean
    return shift ~= nil or job ~= nil
end

function M.fare_aboard(): boolean
    local j = job
    return j ~= nil and j.fare ~= nil and (j.phase == "ride" or j.phase == "choose_dest")
end

function M.on_ride(): boolean
    return job ~= nil
end

function M.cab(): string?
    return if shift ~= nil then (shift :: Shift).cab else nil
end

function M.patience(): (number, number)
    return WAITS_SECONDS * (if M.fare_aboard() then 0.5 else 1), WAITS_METRES
end

M.WAITS_METRES = WAITS_METRES

function M.lose_ride()
    end_job(Text.get(Text.TRIP_CANCELED), true)
end

function M.back()
    local j = job
    if j == nil then
        return
    end
    leg_line(j)
    if M.fare_aboard() then
        back_line(j.fare)
    end
end

function M.can_start(): boolean
    return current_cab() ~= nil
end

M.at_wheel = at_wheel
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
    local sh = shift
    if sh ~= nil then
        local p = position(sh.cab)
        if p ~= nil then
            Donor.tick(p, dt)
        end
    end
end

function M.ride_tick(dt: number)
    local j = job
    if j ~= nil then
        step(j, dt)
    end
end

return M
