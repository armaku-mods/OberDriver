--!strict
-- A shift and its rides: once started at the wheel of a car, one fare after another. A fare waits near a drop
-- point, gets in once the cab stops beside them, names a destination and gets out there.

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
local Stats = require("ober_stats")
local Doors = require("ober_doors")
local Spot = require("ober_spot")
local Prompt = require("ober_prompt")
local U = require("ober_util")

local call, log, hud, say, handle_buffer = U.call, U.log, U.hud, U.say, U.handle_buffer
local distance, position, speed, exists, model_of = U.distance, U.position, U.speed, U.exists, U.model_of
Pick.init(call, log)

local M = {}

-- Ride length by road: a band from a shuffled deck, a wish within it, then a place whose route lies in the band (or
-- the one closest to the wish). The player declines what they do not want, so offers run through every length from
-- the first on; the deck keeps one length from coming up many times in a row.
type Band = { cards: number, lo: number, hi: number }
local RIDE_BANDS: { Band } = {
    { cards = 4, lo = 800, hi = 2000 },
    { cards = 4, lo = 2000, hi = 3500 },
    { cards = 2, lo = 3500, hi = 5500 },
}
local deck: { Band } = {}
local SPAWN_RANGE = 150
local BOARD_RANGE = 40
-- The fare gets out only this near the stop: stops keep 25 m from a crossing's centre (dropoints_build JUNCTION_GAP),
-- so the cab stands at least 10 m from it (a fare got out on a junction of the Keys' main road with 30 m).
local ARRIVE_RANGE = 15
local STOPPED = 1.0 -- m/s
-- A tip of this share of the fare or more is thanked warmly (the tip goes up to half the fare).
local BIG_TIP = 0.3
-- Within MEET_RANGE and slower than MEET_SPEED the fare walks toward the rolling cab, and "Stop the vehicle"
-- shows while it still rolls; faster than MEET_GIVE_UP again (or far off): they wait. A 6 m/s threshold came too
-- late: braking hard, the cab stood before the fare set off.
local MEET_RANGE, MEET_SPEED, MEET_GIVE_UP = 25, 10.0, 14.0
-- Backstop only: the 20 s out-of-car rule of the ready state ends a shift first.
local AWAY_LIMIT = 30
-- Shift start -> first fare.
local FIRST_FARE_DELAY = 3
local FIND_LIMIT = 5
local SPAWN_TRIES = 3
local RETRY_EVERY = 2
local BOARD_LIMIT = 30
-- The fare's walk after the ride is planned from this far out: from 120 m the stop was not where the cab stopped (13 m
-- off) and the walk had no route from there (user 12-14: shortly before arrival is enough).
local PLAN_AHEAD = 20
-- A fare at a door walks out to the kerb once the cab is this near, so they meet there (user 12-14: out of the house
-- faster; they used to wait for the cab to stop).
local PORCH_START = 80
local LEAVE_LIMIT = 10
local STREET_RANGE = 60
-- A fare walking out from a door gets in once this close to the stopped cab (the enter task alone over a long
-- walk ran out of time or into a railing).
local DOOR_ENTER = 12
local UPPER_FLOOR = Spot.UPPER_FLOOR
local SOURCE_RANGE = 120
-- Seats 1 and 2 are rear left and right; a fare takes the rear seat on their side of the cab (getting in on the
-- far side, they climbed across and left that door open).
local SEAT_LEFT, SEAT_RIGHT = { 1, 2, 0 }, { 2, 1, 0 }
-- SET_PED_CONFIG_FLAG ids (ePedScriptConfigFlags of 1.0.2.1, names from the game's own hash table).
local PCF_DISABLE_PANIC_IN_VEHICLE = 69
local PCF_DONT_CLOSE_VEHICLE_DOOR = 546
local PASSENGER_DOORS = Fare.PASSENGER_DOORS

type Point = { x: number, y: number, z: number }
type Place = Pick.Place

type Job = {
    phase: string,
    cab: string,
    pickup: Place,
    spot: Point?,
    -- a fare from a house comes out of its door: spawned here, walks to the spot
    spawn_at: Point?,
    -- the fare spot: a candidate at the street, then the walk from the kerb to it (the spot is its last point)
    spot_cand: Point?,
    spot_ask: number?,
    -- a house's door with a walk to the spot (its first point), and how this fare comes: "street" (waits there),
    -- "door" (walks out of the door) or "porch" (waits at the door, walks out when the cab stops)
    door_cand: Point?,
    door_ask: number?,
    door_done: boolean?,
    -- loose objects in the walk from the kerb / the door: "looked", or "blocked" and the walk asked again (ober_clear)
    spot_cleared: string?,
    door_cleared: string?,
    door_at: Point?,
    variant: string?,
    spawn_decided: boolean?,
    porch: boolean?,
    from_door: boolean?,
    walking: boolean,
    meeting: Point?,
    meet_aim: number?,
    door_after: Point?,
    yard_after: Pick.Yard?,
    walk_planned: boolean?,
    spot_said: boolean?,
    dest: Place?,
    fare: string?,
    model: string?,
    source: string?,
    before: { [string]: boolean }?,
    route_m: number?,
    choice: Pick.Choice?,
    -- the ride wish and its band; searches for a destination after the first found none, and when the next starts
    wish: number?,
    band_lo: number?,
    band_hi: number?,
    dest_tries: number?,
    -- the destination offered was marked fresh then (one planned again at boarding is marked when it stands)
    dest_marked: boolean?,
    dest_retry_at: number?,
    doors_at: number?,
    seated_at: number?,
    danger_t: number?,
    nobody_said: boolean,
    timer: number,
    away: number,
    tries: number,
    told: boolean,
    waiting_said: boolean,
    unseated: number,
    seats: { number }?,
    closest: number,
    stuck: number,
    beside: number?,
    on_seat: number?,
    side: string?,
    around: number?,
    seat: number?,
    approach: boolean?,
    approached: boolean?,
}

local job: Job? = nil
-- After a cancel, so its text can be read; after a drop-off the next pickup is planned already and its route
-- follows as soon as the fare is out.
local NEXT_DELAY, NEXT_AFTER_DROP = 6, 1.5
local UNSEATED_LIMIT = 2
-- Seconds between wider destination searches after the second, while the cab moves on to other starts.
local DEST_RETRY_WAIT = 3
-- A ride planned whole before it is offered: a pickup near the cab, then its destination from the pickup (with a
-- checked route: its length is what the offer shows and what the fare pays for).
type Plan = { pick: Pick.Choice, dest: Pick.Choice?, wide: boolean, wish: number, lo: number, hi: number,
    done: boolean }
-- `choosing`: the next ride, planned from the destination while a ride runs, or from the cab between rides.
-- `offer`: a ride offered to the player by its destination (Accept / Decline at the bottom right; the ring running
-- out accepts), `alt`: the next one, planned while it shows; after a decline the next offer waits until `offer_at`
-- (`ready` holds it meanwhile), so hammering Decline does not spin through the town.
-- `shown`: once its words are on the objective line (after the pink title of a shift's start); `t` runs from then.
-- `held`: the game is paused (pause menu, map): the ring is taken down and the time stands until it runs again;
type Offer = { plan: Plan, t: number, shown: boolean, words: string, held: boolean? }
type Shift = { cab: string, streak: number, next_at: number?, away: number, choosing: Plan?, offer: Offer?,
    alt: Plan?, ready: Plan?, offer_at: number? }
-- The ring's run (time to decline: doing nothing accepts, so it only has to be long enough to read the words and
-- look at the map); answers in an offer's first second do not count (a press meant for the one before); the pause
-- after a decline before the next offer.
local OFFER_SECONDS, DECLINE_PAUSE = 4, 3
-- Back from the pause menu, the ring runs at least this long.
local OFFER_RESUME_MIN = 2
local shift: Shift? = nil

local function plan_cancel(p: Plan?)
    if p ~= nil then
        Pick.cancel(p.pick)
        Pick.cancel(p.dest)
    end
end

-- A planned ride's pickup, destination and ride length, or nil while planning or when it found none.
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

-- The closest person on foot to a point (the player left out), or nil.
local function closest_ped(at: Point, radius: number): string?
    return Peds.closest(at.x, at.y, at.z, radius)
end

-- The car the player drives (any road vehicle serves as the cab), or nil and why not.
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
    return veh, nil
end

-- At the wheel of any vehicle (the app works only there).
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

-- What ending now says, with or without a fare: one game line.
local function offline_text(): string
    return Text.get(Text.TRIP_CANCELED)
end

-- Who or what killed the fare (a passer-by shot one in the cab at the destination, 12-15).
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

-- Ends the current ride; in a shift the next fare follows. `failed` breaks the run of rides; `fled`: the fare runs from
-- danger (no goodbye, no walk to a door).
local function end_job(text: string?, failed: boolean?, fled: boolean?)
    local j = job
    if j == nil then
        return
    end
    Marks.clear_all()
    Pick.cancel(j.choice)
    Pay.cancel()
    Nav.drop(j.spot_ask)
    Nav.drop(j.door_ask)
    Spot.release()
    if failed and not fled and j.fare ~= nil then
        Voice.say(j.fare, Voice.FARE_CANCELLED)
        Voice.say(H.player_ped(), Voice.DRIVER_CANCELLED, 1.5)
    end
    if j.fare ~= nil then
        Board.forget(j.fare :: string)
        Walk.forget(j.fare :: string)
        if fled then
            Fare.flee(j.fare :: string)
        else
            Fare.release(j.fare :: string, j.cab, j.door_after, j.yard_after)
        end
    end
    if exists(j.cab) then
        cab_light(j.cab, true)
    end
    job = nil
    if text ~= nil then
        say(text)
    end
    local sh = shift
    if sh ~= nil then
        if failed then
            sh.streak = 0
            -- planned from a destination the cab never reached
            plan_cancel(sh.choosing)
            sh.choosing = nil
        end
        sh.next_at = U.clock + (if failed then NEXT_DELAY else NEXT_AFTER_DROP)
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
        if sh.offer ~= nil then
            Prompt.clear()
            Marks.clear_all()
            sh.offer = nil
        end
    end
    end_job(nil, failed)
    Donor.release()
    shift = nil
    U.pending_text = nil
    if text ~= nil then
        say(text)
    else
        call("UILOG::_CLEAR_CACHED_OBJECTIVE", "->")
    end
end

-- A spawned ped comes without clothes and stays invisible: copy the outfit of a ped of the same model.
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

-- A fare joins the player's relationship group (current and default): fares let go otherwise attack.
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
    log(string.format("fare relationship group %08X -> %08X (the player's)", if okf then was :: number else 0,
        group :: number))
end

local function take_fare(j: Job, ped: string, how: string)
    j.fare = ped
    call("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", ped, true, true)
    call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, true)
    -- a passenger that panics leaves the moving car (a fare jumped out twice on the way, calm and unhurt)
    call("PED::SET_PED_CONFIG_FLAG", "h,i32,b->", ped, PCF_DISABLE_PANIC_IN_VEHICLE, true)
    call("PED::SET_PED_CONFIG_FLAG", "h,i32,b->", ped, PCF_DONT_CLOSE_VEHICLE_DOOR, false)
    befriend(ped)
    -- a spawned ped without a task hangs where it was made, a little above the ground, until it gets one
    call("ENTITY::PLACE_ENTITY_ON_GROUND_PROPERLY", "h,b->b", ped, false)
    local how_wait: string
    local spot = j.spot
    local born = position(ped)
    local up = if born ~= nil and spot ~= nil then born.z - (spot :: Point).z else 0
    if how == "spawned" and j.porch then
        how_wait = "at the door until the cab stops, " .. Fare.wait(ped)
    elseif how == "spawned" and (j.spawn_at ~= nil or up > UPPER_FLOOR) and spot ~= nil
        and Walk.start(ped, spot :: Point, 0.5, false, if up > UPPER_FLOOR then 1.0 else nil) then
        j.walking = true
        j.from_door = j.variant == "door"
        how_wait = if j.from_door then "comes out of the door"
            elseif j.spawn_at ~= nil then "walks to the spot"
            else string.format("walks down from %.1f m above the spot", up)
    else
        j.porch = false
        how_wait = Fare.wait(ped)
    end
    j.phase = "wait"
    j.timer = 0
    local model = model_of(ped)
    local fp = position(ped)
    if fp ~= nil then
        Marks.target(Marks.STYLE_FARE, fp, ped, Marks.NAME_FARE)
    end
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

-- The next ride, planned whole: a pickup around `from`, then its destination from the pickup, so the offer can name
-- where the ride goes and how long it is. Far from the player the road nodes may not be loaded: one start at the
-- pickup itself then.
local function plan_ride(from: Point): Plan
    math.randomseed(math.floor(U.clock * 1000 + from.x * 7 + from.y * 13) + Pick.session * 7919)
    local band, wish = draw_wish()
    -- a pickup at a house needs someone to copy an outfit from: without a donor held, only places with people
    return { pick = Pick.pickup_choice(from, Donor.get() ~= nil), dest = nil, wide = false, wish = wish,
        lo = band.lo, hi = band.hi, done = false }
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
        p.done = true
        return
    end
    local d = p.dest
    if d == nil then
        local q = pickup :: Place
        local c = Pick.destination_choice({ x = q.x, y = q.y, z = q.z }, p.wish, q,
            if p.wide then p.wish * 0.8 else p.lo, if p.wide then p.wish * 1.2 else p.hi, p.wide)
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
        away = 0,
        tries = 0,
        told = false,
        waiting_said = false,
        unseated = 0,
        closest = math.huge,
        stuck = 0,
        nobody_said = false,
        walking = false,
    }
    cab_light(cab, true)
    log(string.format("ride at %.1f %.1f, pickup %s at %.1f %.1f %.1f", here.x, here.y, pickup.name, pickup.x,
        pickup.y, pickup.z))
    Marks.target(Marks.STYLE_PLACE, pickup, nil, Marks.NAME_PICKUP)
    say(Text.go_to(pickup, here))
end

local function begin_pickup(sh: Shift, from: Point)
    sh.choosing = plan_ride(from)
end

-- A ride offered: the pickup with its route from the cab and the destination with the ride's route on the objective
-- line (for as long as the offer runs); the destination's mark on the map (no route: it would run from the cab, not
-- the pickup) and Accept / Decline at the bottom right as soon as the words show; the pickup's mark and route once
-- accepted. The next ride is planned meanwhile.
local function offer(sh: Shift, p: Plan)
    local here = position(sh.cab)
    local pickup, dest, length = planned(p)
    local q, d = pickup :: Place, dest :: Place
    local words = Text.offer(q, p.pick.length, d, length :: number)
    sh.offer = { plan = p, t = 0, shown = false, words = words }
    Pick.mark(q)
    Pick.mark(d)
    say(words, OFFER_SECONDS)
    log(string.format("offer: ride %.1f km to %s at %.1f %.1f, pickup %s at %.1f %.1f (%s from the cab)",
        (length :: number) / 1000, d.name, d.x, d.y, q.name, q.x, q.y,
        if p.pick.length ~= nil then string.format("%.1f km", (p.pick.length :: number) / 1000) else "?"))
    if sh.alt == nil and here ~= nil then
        sh.alt = plan_ride(here :: Point)
    end
end

local function offer_tick(sh: Shift, dt: number)
    local o = sh.offer :: Offer
    local alt = sh.alt
    if alt ~= nil then
        plan_tick(alt, dt)
    end
    if not o.shown then
        -- the words wait for the pink title of a shift's start; the buttons and the ring with them
        if U.pending_text == nil then
            o.shown = true
            local pickup, dest = planned(o.plan)
            Marks.spot(Marks.STYLE_PLACE, pickup :: Place, Marks.NAME_PICKUP)
            Marks.second(dest, Marks.NAME_DEST)
            Prompt.offer(OFFER_SECONDS)
        end
        return
    end
    if U.paused() then
        if not o.held then
            o.held = true
            Prompt.clear()
            log(string.format("offer held: game paused %.1f s into it", o.t))
        end
        return
    end
    if o.held then
        o.held = false
        local left = math.max(OFFER_SECONDS - o.t, OFFER_RESUME_MIN)
        o.t = OFFER_SECONDS - left
        Prompt.offer(left)
        say(o.words, left)
        log(string.format("offer goes on: %.1f s left", left))
        return
    end
    o.t += dt
    local answer = Prompt.answer()
    -- the ring reports its own end; this is the safety net
    if answer == nil and o.t >= OFFER_SECONDS + 1 then
        answer = "timer"
    end
    if answer == nil then
        return
    end
    Prompt.clear()
    sh.offer = nil
    if answer ~= "decline" then
        log(if answer == "timer" then "offer accepted (no word from the ring)"
            else string.format("offer accepted after %.1f s", o.t))
        plan_cancel(alt)
        sh.alt = nil
        start_ride(sh.cab, o.plan)
        return
    end
    -- a run of rides in a row takes every offer (user 12-15)
    if sh.streak > 0 then
        log(string.format("offer declined: the run of %d rides in a row ends", sh.streak))
        sh.streak = 0
    else
        log("offer declined")
    end
    Marks.clear()
    Marks.second(nil)
    U.clear_objective()
    sh.offer_at = U.clock + DECLINE_PAUSE
    sh.alt = nil
    if alt ~= nil and planned(alt) ~= nil then
        sh.ready = alt
        return
    end
    -- the next one is still being planned (or found none): it goes on as the shift's own choice
    sh.choosing = if alt ~= nil and not alt.done then alt else nil
    sh.next_at = U.clock
end

local function choose_pickup(sh: Shift, dt: number)
    local p = sh.choosing
    if p == nil then
        local here = position(sh.cab)
        if here ~= nil then
            begin_pickup(sh, here)
        end
        return
    end
    plan_tick(p, dt)
    if not p.done then
        return
    end
    sh.choosing = nil
    if planned(p) == nil then
        -- no drop point within 5 km, no start around the cab plans a route, or no destination from the pickup:
        -- again from wherever the cab is next
        sh.next_at = U.clock + NEXT_DELAY
        return
    end
    if U.clock < (sh.offer_at or 0) then
        sh.ready = p
        return
    end
    offer(sh, p)
end

local function start_shift()
    local cab, why = current_cab()
    if cab == nil then
        log("no shift: " .. tostring(why))
        return
    end
    shift = { cab = cab, streak = 0, next_at = U.clock + FIRST_FARE_DELAY, away = 0 }
    hud(6, Text.TITLE, 6)
    U.title_until = U.clock + 6.5
    log("shift started")
end

-- Between rides: the next fare once the player sits in the cab (a wanted level does not matter: the fare knows
-- nothing of it).
local function shift_tick(dt: number)
    local sh = shift
    if sh == nil or job ~= nil then
        return
    end
    if not exists(sh.cab) then
        log("cab gone from the world: shift ends")
        stop_shift(offline_text())
        return
    end
    local ped = H.player_ped()
    local in_cab = ped ~= nil and H.current_vehicle(ped) == sh.cab
    sh.away = if in_cab then 0 else sh.away + dt
    if sh.away > AWAY_LIMIT then
        log(string.format("out of the cab for %d s: shift ends", AWAY_LIMIT))
        stop_shift(offline_text())
        return
    end
    if sh.offer ~= nil then
        offer_tick(sh, dt)
        return
    end
    if sh.ready ~= nil then
        if U.clock >= (sh.offer_at or 0) then
            local r = sh.ready :: Plan
            sh.ready = nil
            offer(sh, r)
        end
        return
    end
    if sh.next_at == nil or U.clock < (sh.next_at :: number) or not in_cab then
        return
    end
    choose_pickup(sh, dt)
    if job ~= nil or sh.offer ~= nil then
        sh.next_at = nil
    end
end

-- A spawned fare faces the street: from where they appear (or from the door, when that is the kerb stop itself)
-- toward the kerb stop. A heading of 0 (north) left many facing a house wall or the door.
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

-- Near the pickup: spawn a fare at the spot with the model of a walker nearby (whose outfit it then copies), or
-- take a walker standing close to the spot. True when a spawn was queued or a fare taken.
local function make_fare(j: Job): boolean
    local spot = j.spot :: Point
    local source = closest_ped(spot, SOURCE_RANGE)
    if source == nil then
        local ped = H.player_ped()
        local here = if ped ~= nil then position(ped) else nil
        if here ~= nil then
            source = closest_ped(here, SOURCE_RANGE)
        end
    end
    if source == nil then
        source = Donor.get()
        if source ~= nil then
            log("outfit from the donor held on the way")
        end
    end
    local model = if source ~= nil then model_of(source) else nil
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
        for _, p in Peds.of_model(born.x, born.y, born.z, 8, model) do
            before[p] = true
        end
        j.before = before
        local okc, queued = call("VISE::_CREATE_PED", "u64,v3,f32->i32", model, born.x, born.y, born.z,
            street_heading(j, born))
        if okc and queued == 1 then
            j.model = model
            j.phase = "find"
            j.timer = 0
            j.tries += 1
            log(string.format("fare asked for at %.1f %.1f %.1f, model %s (try %d)", born.x, born.y, born.z, model,
                j.tries))
            if j.tries == 1 then
                survey_doors("pickup", j.pickup)
            end
            return true
        end
        log("spawn refused, model " .. model)
    end
    local street = closest_ped(spot, STREET_RANGE)
    if street ~= nil then
        take_fare(j, street, "taken from the street")
        return true
    end
    if not j.nobody_said then
        j.nobody_said = true
        log(string.format("no fare yet: nobody within %d m of the spot or the player", SOURCE_RANGE))
    end
    return false
end

local REBOARD_RANGE = 60

-- The free seats on the fare's side of the cab first (right of the forward vector: seat 2), and that side.
local function rear_seats(cab: string, fare: string): ({ number }, string)
    local order, side = SEAT_RIGHT, "right"
    local okf, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", cab)
    local cp, fp = position(cab), position(fare)
    if okf and type(fx) == "number" and type(fy) == "number" and cp ~= nil and fp ~= nil then
        if (fp.x - cp.x) * fy - (fp.y - cp.y) * fx < 0 then
            order, side = SEAT_LEFT, "left"
        end
    else
        side = "unknown side"
    end
    return Cabs.free_seats(cab, order), side
end

-- A fare who stops short of the car cannot reach that seat (the car may lack it): the next one after this long.
local STUCK_SECONDS, STUCK_RANGE = 4, 2.5
-- At the car this long and still not sitting: that seat has no way in from there (a van's rear bench).
local BESIDE_SECONDS = 5
-- In the vehicle and holding a seat this long without the game ever calling it sitting (seen on a bike): seated.
local ON_SEAT_SECONDS = 2
-- A seat across the cab from the fare: they walk around the front first.
local SEAT_SIDE = { [0] = "right", [1] = "left", [2] = "right" }

-- A point beside the cab on the side of `seat` (else `side`), where the fare gets in; nil when unknown.
local function beside(cab: string, seat: number?, side: string?): Point?
    local c = position(cab)
    local okf, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", cab)
    if c == nil or not okf or type(fx) ~= "number" or type(fy) ~= "number" then
        return nil
    end
    local s = (if seat ~= nil then SEAT_SIDE[seat :: number] else nil) or side
    if s ~= "right" and s ~= "left" then
        return nil
    end
    local k = if s == "right" then 1.8 else -1.8
    return { x = c.x + fy * k, y = c.y - fx * k, z = c.z }
end
local function enter(j: Job, fare: string, cab: string, seat: number?)
    local seats = j.seats :: { number }
    seat = seat or if #seats > 0 then table.remove(seats, 1) else -2
    local s = seat :: number
    -- a bike has no doors: the fare mounts from their own side
    if j.around == nil and j.side ~= nil and SEAT_SIDE[s] ~= nil and SEAT_SIDE[s] ~= j.side
        and not Cabs.is_bike(cab) and Board.around(fare, cab, j.side :: string) then
        j.around = s
        j.side = SEAT_SIDE[s]
        log(string.format("fare walks around the cab to seat %d", s))
        return
    end
    j.around = nil
    j.seat = seat
    Fare.unwait(fare)
    call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", fare, cab, 30000, seat, 1.0, 0)
    Cabs.entering(cab, seat)
    j.closest = math.huge
    j.stuck = 0
    j.beside = 0
    j.on_seat = 0
    j.timer = 0
    log(string.format("enter task, seat %d (%d more to try)", seat, #seats))
end

-- Why a fare is not in their seat (for the log).
local function fare_state(fare: string, cab: string): string
    local function b(name: string, sig: string, ...: any): string
        local ok, v = call(name, sig, ...)
        return if ok then tostring(v) else "?"
    end
    local seats, doors = {}, {}
    for s = 0, 3 do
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
    return string.format("ragdoll=%s jumping_out=%s fleeing=%s in_car=%s in_any=%s seat=%s doors=%s water=%s "
        .. "cab_speed=%.1f cab=%.1f,%.1f,%.1f heading=%.2f fare=%.1f,%.1f,%.1f",
        b("PED::IS_PED_RAGDOLL", "h->b", fare), b("PED::IS_PED_JUMPING_OUT_OF_VEHICLE", "h->b", fare),
        b("PED::IS_PED_FLEEING", "h->b", fare), b("PED::IS_PED_IN_VEHICLE", "h,h,b->b", fare, cab, false),
        b("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", fare, false, false, false),
        if #seats > 0 then table.concat(seats, ",") else "none", table.concat(doors, "/"),
        b("ENTITY::IS_ENTITY_IN_WATER", "h->b", cab), speed(cab), if at then at.x else 0, if at then at.y else 0,
        if at then at.z else 0, if okh and type(heading) == "number" then heading else -1, if fp then fp.x else 0,
        if fp then fp.y else 0, if fp then fp.z else 0)
end

-- Some places (the garage door at MOSES) give every passenger of the player's car TASK_LEAVE_ANY_VEHICLE (script task
-- 53) as the door opens; a fare on a ride cancels it at once and stays seated.
local TASK_LEAVE_ANY_VEHICLE = 53
local function keep_seated(fare: string)
    local ok, st = call("TASK::GET_SCRIPT_TASK_STATUS", "h,i32->i32", fare, TASK_LEAVE_ANY_VEHICLE)
    if ok and (st == 0 or st == 1) then
        call("TASK::CLEAR_PED_TASKS", "h,b->", fare, false)
        log(string.format("fare told to leave the cab by the game (task status %d): cancelled", st))
    end
end

local function step(j: Job, dt: number)
    j.timer += dt
    local cab = j.cab
    if not exists(cab) then
        log("cab gone from the world: shift ends")
        stop_shift(offline_text())
        return
    end
    local okd, dead = call("ENTITY::IS_ENTITY_DEAD", "h->b", cab)
    if okd and dead then
        log("cab destroyed: shift ends")
        stop_shift(offline_text())
        return
    end
    local ped = H.player_ped()
    local in_cab = ped ~= nil and H.current_vehicle(ped) == cab
    if in_cab then
        j.away = 0
    else
        j.away += dt
        if j.away > AWAY_LIMIT then
            log(string.format("out of the cab for %d s: shift ends", AWAY_LIMIT))
            stop_shift(offline_text(), true)
            return
        end
    end
    Marks.away(if in_cab then nil else cab)
    Marks.tick(dt)
    if j.fare ~= nil then
        local fare = j.fare :: string
        local okf, gone = call("PED::IS_PED_DEAD_OR_DYING", "h,b->b", fare, true)
        if not exists(fare) or (okf and gone) then
            log(if exists(fare) then "fare dead (" .. death_of(fare) .. ")" else "fare gone from the world")
            j.fare = nil
            end_job(Text.get(Text.TRIP_CANCELED), true)
            return
        end
        -- danger near a fare waiting or walking to the cab (user 12-15): they flee as the people around do, the ride
        -- is off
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
                say(Text.go_to(j.pickup, position(cab)))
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
            local street = closest_ped(spot, STREET_RANGE)
            if street ~= nil then
                take_fare(j, street, "taken from the street (could not dress the spawn)")
                return
            end
            j.phase = "pickup"
            j.timer = -RETRY_EVERY
            return
        end
        if j.timer > FIND_LIMIT then
            log("spawned fare not found near the spot")
            if j.tries < SPAWN_TRIES then
                j.phase = "pickup"
                j.timer = 0
            else
                local street = closest_ped(spot, STREET_RANGE)
                if street ~= nil then
                    take_fare(j, street, "taken from the street (spawn not found)")
                else
                    j.phase = "pickup"
                    j.tries = 0
                    j.timer = -RETRY_EVERY
                end
            end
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
                    distance(fp, j.spot :: Point), fp.z - (j.spot :: Point).z, Fare.wait(fare)))
            end
        end
        local d = distance(at, fp)
        local v = speed(cab)
        if j.porch and not j.walking and in_cab and distance(at, j.spot :: Point) < PORCH_START
            and Fare.unwait(fare) then
            j.porch = false
            local up = fp.z - (j.spot :: Point).z
            if Walk.start(fare, j.spot :: Point, 0.5, false, if up > UPPER_FLOOR then 1.0 else nil) then
                j.walking = true
                j.from_door = true
                log(string.format("the cab is near: the fare walks out from the door, %.0f m", distance(fp, j.spot :: Point)))
            end
        end
        -- after a crash the cab rolls on without its driver: the fare waits until the player is back in
        if j.meeting ~= nil then
            if not in_cab or v > MEET_GIVE_UP or d > BOARD_RANGE * 1.5 then
                j.meeting = nil
                j.told = false
                Walk.forget(fare)
                call("TASK::CLEAR_PED_TASKS", "h,b->", fare, false)
                log(string.format("%s (%.1f m/s, %.0f m): fare waits again: %s",
                    if in_cab then "cab went on" else "driver off the cab", v, d, Fare.wait(fare)))
            else
                Walk.tick(fare, dt)
                j.meet_aim = (j.meet_aim or 0) + dt
                if (j.meet_aim :: number) > 2 and distance(j.meeting :: Point, at) > 6 then
                    j.meet_aim = 0
                    j.meeting = at
                    Walk.start(fare, at, 3)
                end
            end
        elseif in_cab and not j.walking and d < MEET_RANGE and v >= STOPPED and v < MEET_SPEED
            and Fare.unwait(fare) then
            -- the cab slows down beside them: they walk toward it while it rolls to a stop
            if Walk.start(fare, at, 3) then
                j.porch = false
                j.meeting = at
                j.meet_aim = 0
                log(string.format("fare walks toward the rolling cab (%.1f m/s, %.0f m)", v, d))
            end
        end
        if in_cab and (j.meeting ~= nil or j.walking) and d < MEET_RANGE and not j.told and v >= STOPPED then
            j.told = true
            say(Text.get(Text.STOP_VEHICLE))
        end
        local far_out = j.walking and (math.abs(fp.z - at.z) > UPPER_FLOOR or (j.from_door and d > DOOR_ENTER))
        if in_cab and d < BOARD_RANGE and v < STOPPED and not j.porch and not far_out and Fare.unwait(fare) then
            local seats, side = rear_seats(cab, fare)
            j.seats = seats
            j.side = side
            log(string.format("fare on the %s, %.0f m away, seats %s", side, d, table.concat(seats, ",")))
            if j.walking or j.meeting ~= nil then
                -- the walk task outlives the enter task: once seated the fare got out again to finish the walk
                j.walking = false
                j.meeting = nil
                Walk.forget(fare)
                call("TASK::CLEAR_PED_TASKS", "h,b->", fare, false)
            end
            enter(j, fare, cab)
            Marks.clear()
            j.phase = "board"
        end
        return
    end

    if j.phase == "board" then
        local fare = j.fare :: string
        local oks, seated = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", fare, cab)
        seated = oks and seated == true
        if not seated then
            local okv, inside = call("PED::IS_PED_IN_VEHICLE", "h,h,b->b", fare, cab, false)
            local holds = false
            for s = 0, 3 do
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
            for s = -1, 3 do
                local okp, who = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", cab, s)
                if okp and who == fare then
                    table.insert(seats, tostring(s))
                end
            end
            log(string.format("fare seated in seat %s after %.1f s", table.concat(seats, ","), j.timer))
            Spot.release()
            if j.dest == nil then
                -- the driver greets first, the fare answers (user 12-15)
                local driver = H.player_ped()
                Voice.say(driver, Voice.DRIVER_GREETS[math.random(1, #Voice.DRIVER_GREETS)], 0, fare)
                Voice.say(fare, Voice.FARE_GREET, 1.5, driver)
            else
                Voice.say(H.player_ped(), Voice.DRIVER_BACK, 0.5)
            end
            Cabs.seated(cab)
            -- No ragdoll while riding: a crash would throw the fare out of the car. On a bike a fall belongs to it.
            if not Cabs.is_bike(cab) then
                call("PED::SET_PED_CAN_RAGDOLL", "h,b->", fare, false)
            end
            j.seated_at = U.clock
            j.doors_at = U.clock + 1.5
            if j.dest ~= nil then
                -- back in after getting out on the way: same destination
                local back = j.dest :: Place
                j.phase = "ride"
                j.timer = 0
                j.unseated = 0
                cab_light(cab, false)
                Marks.target(Marks.STYLE_PLACE, back, nil, Marks.NAME_DEST)
                log("fare back in, on to " .. back.name)
                say(Text.go_to(back, position(cab)))
                return
            end
            local c = j.choice
            if c ~= nil and c.done and c.length == nil then
                -- no checked route from the pickup: once more from where the fare got in
                log("destination planned ahead has no checked route: planned again from here")
                c = nil
                j.dest_marked = false
            elseif c ~= nil and not c.done then
                log("destination planned ahead: still planning")
            end
            if c == nil then
                local band, wish = draw_wish()
                log(string.format("ride wish %.1f km", wish / 1000))
                c = Pick.destination_choice(at, wish, j.pickup, band.lo, band.hi)
                j.wish, j.band_lo, j.band_hi = wish, band.lo, band.hi
            end
            j.choice = c
            j.phase = "choose_dest"
            j.timer = 0
            return
        end
        local fp = position(fare)
        if fp ~= nil and distance(at, fp) > BOARD_RANGE * 2 then
            j.phase = "wait"
            j.told = false
            j.around = nil
            Board.forget(fare)
            Marks.target(Marks.STYLE_FARE, fp, fare, Marks.NAME_FARE)
            log("cab drove off while the fare was getting in")
            return
        end
        if j.around ~= nil then
            if Board.tick(fare, dt) then
                enter(j, fare, cab, j.around)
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
            enter(j, fare, cab, j.seat)
            return
        end
        local okj, jacking = call("PED::IS_PED_JACKING", "h->b", fare)
        local okc, fighting = call("PED::IS_PED_IN_COMBAT", "h,h->b", fare, H.player_ped() or fare)
        local cp = position(cab)
        local d = if fp ~= nil and cp ~= nil then distance(cp, fp) else 0
        if (okj and jacking) or (okc and fighting) or (j.closest < 10 and d > 20) then
            local held = {}
            for s = -1, 3 do
                local okp, who = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", cab, s)
                if okp and who ~= nil and who ~= 0 and who ~= "" then
                    table.insert(held, string.format("%d:%s", s, if who == H.player_ped() then "player"
                        elseif who == fare then "fare" else "other"))
                end
            end
            log(string.format("fare gave up boarding: jacking %s, combat %s, %.0f m away, seat %s, seats held %s; %s",
                tostring(jacking), tostring(fighting), d, tostring(j.seat), table.concat(held, ","), fare_state(fare, cab)))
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
                -- the enter task found no way from there: a walk to the seat's side of the cab first, the same seat
                -- after it (switching seats sent the fare to the other side and back)
                j.approached = true
                local side = beside(cab, if Cabs.is_bike(cab) then nil else j.seat, j.side)
                if side ~= nil and Walk.start(fare, side :: Point, 1.0) then
                    j.approach = true
                    j.stuck = 0
                    j.closest = math.huge
                    log(string.format("fare stuck %.1f m from the cab: walks to its side first", d))
                    return
                end
            end
            if j.stuck > STUCK_SECONDS and d < 15 and #(j.seats :: { number }) > 0 then
                log(string.format("fare stuck %.1f m from the cab", d))
                Cabs.stuck(cab)
                enter(j, fare, cab)
                return
            end
            -- getting in (door open, climbing in) is not standing beside the cab
            local oke, entering = call("PED::IS_PED_IN_VEHICLE", "h,h,b->b", fare, cab, true)
            local door_open = false
            for _, door in PASSENGER_DOORS do
                local okr, r = call("VEHICLE::GET_VEHICLE_DOOR_ANGLE_RATIO", "h,i32->f32", cab, door)
                door_open = door_open or (okr and type(r) == "number" and r > 0.05)
            end
            local idle = d <= STUCK_RANGE and not (oke and entering) and not door_open
            j.beside = if idle then (j.beside or 0) + dt else 0
            if (j.beside :: number) > BESIDE_SECONDS and #(j.seats :: { number }) > 0 then
                log(string.format("fare beside the cab for %.0f s, not seated: next seat", j.beside :: number))
                Cabs.stuck(cab, 2)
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
            j.choice = Pick.destination_choice(at, wish, j.pickup, j.band_lo or wish * 0.8, j.band_hi or wish * 1.2,
                true)
        end
        local c = j.choice :: Pick.Choice
        Pick.choose_tick(c, dt)
        if not c.done then
            return
        end
        j.choice = nil
        if c.result == nil then
            -- the fare stays: searched again, wider, from where the cab is then (another start, other candidates)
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
        say(Text.go_to(dest, at))
        local sh = shift
        if sh ~= nil and sh.choosing == nil then
            begin_pickup(sh, { x = dest.x, y = dest.y, z = dest.z, gate = dest.gate } :: any)
            log("next ride planned ahead from the destination")
        end
        return
    end

    if j.phase == "ride" then
        local fare = j.fare :: string
        local dest = j.dest :: Place
        keep_seated(fare)
        Pay.tick(dt)
        local sh = shift
        if sh ~= nil and sh.choosing ~= nil then
            plan_tick(sh.choosing :: Plan, dt)
        end
        if j.doors_at ~= nil and U.clock >= (j.doors_at :: number) then
            j.doors_at = nil
            Fare.shut_doors(cab)
        end
        -- The check reads false for single frames during a ride (a bump), so only a lasting "not seated" counts.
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
                if fleeing or fighting or fp == nil or distance(at, fp) > REBOARD_RANGE then
                    log(string.format("no boarding again: fleeing %s, fighting %s, %s m away", tostring(fleeing),
                        tostring(fighting), if fp ~= nil then string.format("%.0f", distance(at, fp)) else "?"))
                    end_job(Text.get(Text.TRIP_CANCELED), true)
                    return
                end
                -- Calm and near: wait for the cab to stop beside them, then they get in again.
                j.phase = "wait"
                j.told = false
                j.unseated = 0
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
                Fare.plan_ahead(fare, dest, nil, dest.yard)
            else
                Fare.plan_ahead(fare, dest, dest.front, nil)
            end
        end
        if distance(at, dest) < ARRIVE_RANGE and speed(cab) < STOPPED then
            local route_m = j.route_m or distance(j.pickup, dest)
            local fare_price, tip = Pay.finish(cab, route_m)
            local driver = H.player_ped()
            Voice.say(fare, if tip > 0 then Voice.FARE_THANKS else Voice.FARE_THANKS_MEH, 0, driver)
            Voice.say(driver, if tip <= 0 then Voice.DRIVER_THANKS_MEH
                elseif tip >= fare_price * BIG_TIP then Voice.DRIVER_THANKS_BIG else Voice.DRIVER_THANKS, 1.5, fare)
            Voice.say(fare, Voice.FARE_BYE, 3.5, driver)
            Stats.add(route_m, fare_price + tip, Text.area_label(dest))
            local _, in_cash = Pay.credit(fare_price + tip)
            call("TASK::TASK_LEAVE_VEHICLE", "h,h,i32,u64,u64,u64,i32->", fare, cab, 0, 0, 0, 0, 0)
            say(Text.get(Text.TRIP_COMPLETE))
            survey_doors("drop-off", dest)
            -- a house without a door: its fare goes to a spot on the lot or behind the house
            if dest.home and dest.door == nil then
                j.yard_after = dest.yard
                log(if dest.yard ~= nil then string.format("no door at this house: %d spots on the lot, back %.1f %.1f",
                    #(dest.yard :: Pick.Yard).spots, (dest.yard :: Pick.Yard).back.x, (dest.yard :: Pick.Yard).back.y)
                    else "no door at this house")
            else
                j.door_after = dest.front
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
        local oks, seated = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", fare, cab)
        if (oks and not seated) or j.timer > LEAVE_LIMIT then
            local sh = shift
            if sh ~= nil then
                sh.streak += 1
                log("rides in a row: " .. sh.streak)
                Stats.streak(sh.streak)
            end
            end_job(nil)
        end
    end
end

-- The state the app and the ready logic read.
function M.on_shift(): boolean
    return shift ~= nil
end

function M.busy(): boolean
    return shift ~= nil or job ~= nil
end

-- A fare sits in the cab on the way (the driver greets them again after a stop).
function M.fare_aboard(): boolean
    local j = job
    return j ~= nil and j.fare ~= nil and (j.phase == "ride" or j.phase == "choose_dest")
end

-- In the shift's own car, or at the wheel of any car while no shift runs.
function M.in_own_car(): boolean
    local sh = shift
    if sh == nil then
        return at_wheel()
    end
    local ped = H.player_ped()
    return ped ~= nil and H.current_vehicle(ped) == sh.cab
end

function M.can_start(): boolean
    return current_cab() ~= nil
end

M.at_wheel = at_wheel
M.start_shift = start_shift
M.stop_shift = stop_shift
M.offline_text = offline_text

-- Between rides: the next pickup; and the outfit donor held on the way.
function M.shift_tick(dt: number)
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
