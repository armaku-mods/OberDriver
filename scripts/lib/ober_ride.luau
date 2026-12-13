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
local U = require("ober_util")

local call, log, hud, say, handle_buffer = U.call, U.log, U.hud, U.say, U.handle_buffer
local distance, position, speed, exists, model_of = U.distance, U.position, U.speed, U.exists, U.model_of
Pick.init(call, log)

local M = {}

-- Ride length by road: a band drawn by weight, a wish within it, then a place whose route lies in the band (or the
-- one closest to the wish). Mostly short and middle rides, now and then a long one.
type Band = { weight: number, lo: number, hi: number }
local RIDE_BANDS: { Band } = {
    { weight = 0.60, lo = 800, hi = 2000 },
    { weight = 0.30, lo = 2000, hi = 3500 },
    { weight = 0.10, lo = 3500, hi = 5500 },
}
local SPAWN_RANGE = 150
local BOARD_RANGE = 40
local ARRIVE_RANGE = 30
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
local LEAVE_LIMIT = 10
local STREET_RANGE = 60
-- No spot for the fare yet: tried again (every SPOT_RETRY s) while the cab comes closer, the last time this near, so
-- the fare stands there before the cab does.
local SPOT_LAST, SPOT_RETRY = 100, 1
-- A fare from a house comes out of its door when the door lies this far from the spot.
local DOOR_WALK_MIN, DOOR_WALK_MAX = 4, 45
-- A fare walking out from a door gets in once this close to the stopped cab (the enter task alone over a long
-- walk ran out of time or into a railing).
local DOOR_ENTER = 12
-- A spawn this far above the spot stands on an upper floor (a motel walkway): it walks down by the nav mesh first;
-- the enter task alone ran into the railing.
local UPPER_FLOOR = 2.0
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
    door_at: Point?,
    variant: string?,
    spawn_decided: boolean?,
    porch: boolean?,
    from_door: boolean?,
    walking: boolean,
    meeting: Point?,
    meet_aim: number?,
    door_after: Point?,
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
    dest_retry_at: number?,
    doors_at: number?,
    seated_at: number?,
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
-- `choosing`: the next pickup, planned from the destination while a ride runs, or from the cab between rides.
type Shift = { cab: string, streak: number, next_at: number?, away: number, choosing: Pick.Choice? }
local shift: Shift? = nil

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

-- What ending now says, with or without a fare: one game line.
local function offline_text(): string
    return Text.get(Text.TRIP_CANCELED)
end

-- Ends the current ride; in a shift the next fare follows. `failed` breaks the run of rides.
local function end_job(text: string?, failed: boolean?)
    local j = job
    if j == nil then
        return
    end
    Marks.clear_all()
    Pick.cancel(j.choice)
    Pay.cancel()
    Nav.drop(j.spot_ask)
    Nav.drop(j.door_ask)
    if failed and j.fare ~= nil then
        Voice.say(j.fare, Voice.FARE_CANCELLED)
        Voice.say(H.player_ped(), Voice.DRIVER_CANCELLED, 1.5)
    end
    if j.fare ~= nil then
        Board.forget(j.fare :: string)
        Walk.forget(j.fare :: string)
        Fare.release(j.fare :: string, j.cab, j.door_after)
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
            Pick.cancel(sh.choosing)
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
        Pick.cancel((shift :: Shift).choosing)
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
        Marks.target(Marks.STYLE_FARE, fp, ped)
    end
    log(string.format("fare %s (model %s, %s, %.0f m from the spot), waits: %s", how, tostring(model),
        Peds.describe(ped), if fp ~= nil and spot ~= nil then distance(fp, spot) else -1, how_wait))
end

local function draw_wish(): (Band, number)
    local u = math.random()
    local band = RIDE_BANDS[#RIDE_BANDS]
    for _, b in RIDE_BANDS do
        if u < b.weight then
            band = b
            break
        end
        u -= b.weight
    end
    return band, band.lo + math.random() * (band.hi - band.lo)
end

-- The destination is planned from the pickup while the cab drives there, so it stands once the fare sits.
local function plan_destination(j: Job)
    local band, wish = draw_wish()
    local p = j.pickup
    local c = Pick.destination_choice({ x = p.x, y = p.y, z = p.z }, wish, p, band.lo, band.hi)
    j.choice = c
    j.wish, j.band_lo, j.band_hi = wish, band.lo, band.hi
    -- far from the player the road nodes may not be loaded: one start at the pickup itself then
    log(string.format("ride wish %.1f km, destination planned ahead from the pickup (%d starts, first %.0f m off)",
        wish / 1000, #c.starts, distance(c.starts[1], p)))
end

local function start_ride(cab: string, pickup: Place, route_m: number?)
    local here = position(cab)
    if here == nil then
        return
    end
    Pick.remember_pickup(pickup)
    job = {
        phase = "pickup",
        cab = cab,
        pickup = pickup,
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
    Marks.target(Marks.STYLE_PLACE, pickup)
    log(string.format("ride at %.1f %.1f, pickup %s at %.1f %.1f %.1f", here.x, here.y, pickup.name, pickup.x,
        pickup.y, pickup.z))
    say(Text.go_to(pickup, here))
    plan_destination(job :: Job)
end

-- The next pickup: a kerb point of a road around the cab that a route reaches without a long detour.
local function begin_pickup(sh: Shift, from: Point)
    math.randomseed(math.floor(U.clock * 1000 + from.x * 7 + from.y * 13) + Pick.session * 7919)
    -- a pickup at a house needs someone to copy an outfit from: without a donor held, only places with people
    sh.choosing = Pick.pickup_choice(from, Donor.get() ~= nil)
end

local function choose_pickup(sh: Shift, dt: number)
    local c = sh.choosing
    if c == nil then
        local here = position(sh.cab)
        if here ~= nil then
            begin_pickup(sh, here)
        end
        return
    end
    Pick.choose_tick(c, dt)
    if not c.done then
        return
    end
    sh.choosing = nil
    if c.result == nil then
        -- no drop point within 5 km, or no start around the cab plans a route: again from wherever the cab is next
        sh.next_at = U.clock + NEXT_DELAY
        return
    end
    start_ride(sh.cab, c.result :: Place, c.length)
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
    if sh.next_at == nil or U.clock < (sh.next_at :: number) or not in_cab then
        return
    end
    choose_pickup(sh, dt)
    if job ~= nil then
        sh.next_at = nil
    end
end

-- Where a fare from a house could come from: outside its door (the map data's door, not a yard guess); nil for
-- places, mailbox houses or no door spot. Its walk to the spot is checked next.
local function door_candidate(p: Place, spot: Point): Point?
    local door = p.door
    if not p.home or door == nil then
        return nil
    end
    local q, missed = Walk.door_spot(door :: Point, spot)
    local d = if q ~= nil then distance(q, spot) else -1
    if q == nil or d < DOOR_WALK_MIN or d > DOOR_WALK_MAX then
        log(string.format("fare waits at the spot (door spot %s, %.0f m from it)",
            if q ~= nil then "found" else "none: " .. missed, d))
        return nil
    end
    return q
end

-- A spawn closer to the cab than this would appear in front of it (a retry after a spawn that never showed): the
-- fare comes from a pavement point about SPAWN_AWAY metres beyond the spot instead and walks to it; failing that,
-- from a house's door when it has a walk to the spot and is not in view.
local SPAWN_GAP, SPAWN_AWAY, YARD_GAP = 35, 30, 12
local function away_spawn(spot: Point, cab_at: Point, door_at: Point?): Point?
    local dx, dy = spot.x - cab_at.x, spot.y - cab_at.y
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 1 then
        dx, dy, len = 1, 0, 1
    end
    local aim = { x = spot.x + dx / len * SPAWN_AWAY, y = spot.y + dy / len * SPAWN_AWAY, z = spot.z }
    local q = Pick.pavement(aim)
    if q ~= nil and distance(q, cab_at) >= SPAWN_GAP and math.abs(q.z - spot.z) <= UPPER_FLOOR then
        log(string.format("cab %.0f m from the spot: the fare comes from %.0f m beyond it", distance(cab_at, spot),
            distance(q, spot)))
        return q
    end
    if door_at ~= nil and distance(door_at :: Point, cab_at) >= YARD_GAP and not Nav.visible(door_at :: Point, 1.5) then
        log(string.format("cab %.0f m from the spot: the fare comes from the door, %.0f m off", distance(cab_at, spot),
            distance(door_at :: Point, spot)))
        return door_at
    end
    log("no spawn point away from the cab: the fare comes at the spot")
    return nil
end

-- The fare spot, settled by the game's walks: a candidate at the street (on the last try with none, the kerb point
-- itself), then the walk from the kerb to it; the spot is the walk's last point, on the ground (never on a fence or
-- beside a mailbox on top of something). For a house with a door, then the walk from its door to the spot, and how
-- this fare comes. "busy" while the game answers (one request a second), "done", or "failed" (no walk even at the
-- kerb). Asked within SPAWN_RANGE only: far off the nav mesh is not loaded and every walk reads "none".
local function settle_spot(j: Job, d: number): string
    local p = j.pickup
    local kerb: Point = { x = p.x, y = p.y, z = p.z }
    if j.spot == nil then
        if j.spot_ask == nil then
            if j.spot_cand == nil then
                local last = d <= SPOT_LAST
                local cand = Pick.fare_spot(p, last)
                if cand == nil then
                    if not last then
                        -- the pavement round the pickup may not be loaded yet: again closer
                        if not j.spot_said then
                            j.spot_said = true
                            log(string.format("no spot for the fare yet, %.0f m away: again closer", d))
                        end
                        j.timer = -SPOT_RETRY
                        return "busy"
                    end
                    log("no spot at the street: the fare waits at the kerb")
                    cand = kerb
                end
                j.spot_cand = cand
            end
            j.spot_ask = Nav.ask(kerb, j.spot_cand :: Point)
            return "busy"
        end
        local state, walk = Nav.read(j.spot_ask :: number)
        if state == "pending" then
            return "busy"
        end
        j.spot_ask = nil
        local cand = j.spot_cand :: Point
        if state ~= "found" or walk == nil then
            if distance(cand, kerb) > 0.5 then
                log(string.format("no walk from the kerb to %.1f %.1f %.1f: the fare waits at the kerb", cand.x, cand.y,
                    cand.z))
                j.spot_cand = kerb
                return "busy"
            end
            log("no walk at the kerb either")
            return "failed"
        end
        local w = walk :: Nav.Walk
        local spot = w.points[#w.points]
        j.spot = spot
        log(string.format("fare spot %.1f %.1f %.1f, walk from the kerb %.1f m (%d points)", spot.x, spot.y, spot.z,
            w.length, #w.points))
        j.door_cand = door_candidate(p, spot)
        if j.door_cand == nil then
            j.door_done = true
            j.variant = "street"
            return "done"
        end
    end
    if j.door_ask == nil then
        j.door_ask = Nav.ask(j.door_cand :: Point, j.spot :: Point)
        return "busy"
    end
    local state, walk = Nav.read(j.door_ask :: number)
    if state == "pending" then
        return "busy"
    end
    j.door_ask = nil
    j.door_done = true
    if state ~= "found" or walk == nil then
        log("no walk from the door to the spot: the fare waits at the street")
        j.variant = "street"
        return "done"
    end
    local w = walk :: Nav.Walk
    j.door_at = w.points[1]
    local u = math.random()
    j.variant = if u < 1 / 3 then "street" elseif u < 2 / 3 then "door" else "porch"
    log(string.format("house with a door: walk to the spot %.1f m (%d points), the fare %s", w.length, #w.points,
        if j.variant == "street" then "waits at the street"
            elseif j.variant == "door" then "comes out of the door"
            else "waits at the door"))
    return "done"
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
        if j.spawn_at == nil and cab_at ~= nil and distance(cab_at, spot) < SPAWN_GAP then
            j.spawn_at = away_spawn(spot, cab_at, j.door_at)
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
            log(if exists(fare) then "fare dead (a crash)" else "fare gone from the world")
            j.fare = nil
            end_job(Text.get(Text.TRIP_CANCELED), true)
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
            local state = settle_spot(j, distance(at, j.pickup))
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
            if not (j.before :: { [string]: boolean })[p] then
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
        if j.porch and not j.walking and v < STOPPED and distance(at, j.spot :: Point) < BOARD_RANGE then
            j.porch = false
            local up = fp.z - (j.spot :: Point).z
            if Walk.start(fare, j.spot :: Point, 0.5, false, if up > UPPER_FLOOR then 1.0 else nil) then
                j.walking = true
                j.from_door = true
                log(string.format("the cab stopped: the fare walks out from the door, %.0f m", distance(fp, j.spot :: Point)))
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
        elseif in_cab and not j.walking and d < MEET_RANGE and v >= STOPPED and v < MEET_SPEED then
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
        if in_cab and d < BOARD_RANGE and v < STOPPED and not j.porch and not far_out then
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
            if j.dest == nil then
                Voice.say(fare, Voice.FARE_GREET)
                Voice.say(H.player_ped(), Voice.DRIVER_GREET, 1.5)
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
                Marks.target(Marks.STYLE_PLACE, back)
                log("fare back in, on to " .. back.name)
                say(Text.go_to(back, position(cab)))
                return
            end
            local c = j.choice
            if c ~= nil and c.done and c.length == nil then
                -- no checked route from the pickup: once more from where the fare got in
                log("destination planned ahead has no checked route: planned again from here")
                c = nil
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
            Marks.target(Marks.STYLE_FARE, fp, fare)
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
            log(string.format("fare gave up boarding: jacking %s, combat %s, %.0f m away", tostring(jacking),
                tostring(fighting), d))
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
        Pick.remember_dest(dest)
        j.phase = "ride"
        j.timer = 0
        cab_light(cab, false)
        Marks.target(Marks.STYLE_PLACE, dest)
        log(string.format("destination %s at %.1f %.1f, %.1f km straight, route %s", dest.name, dest.x, dest.y,
            distance(at, dest) / 1000, if c.length then string.format("%.1f km", (c.length :: number) / 1000) else "?"))
        say(Text.go_to(dest, at))
        local sh = shift
        if sh ~= nil and sh.choosing == nil then
            begin_pickup(sh, { x = dest.x, y = dest.y, z = dest.z })
            log("next pickup planned ahead from the destination")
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
            Pick.choose_tick(sh.choosing :: Pick.Choice, dt)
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
                Marks.target(Marks.STYLE_FARE, fp :: Point, fare)
                return
            end
        elseif j.unseated > 0 then
            log(string.format("fare seated again after %.2f s", j.unseated))
            j.unseated = 0
        end
        if distance(at, dest) < ARRIVE_RANGE and speed(cab) < STOPPED then
            local route_m = j.route_m or distance(j.pickup, dest)
            local fare_price, tip = Pay.finish(cab, route_m)
            Voice.say(fare, if tip > 0 then Voice.FARE_THANKS else Voice.FARE_THANKS_MEH)
            Voice.say(H.player_ped(), if tip <= 0 then Voice.DRIVER_THANKS_MEH
                elseif tip >= fare_price * BIG_TIP then Voice.DRIVER_THANKS_BIG else Voice.DRIVER_THANKS, 1.5)
            Stats.add(route_m, fare_price + tip)
            local _, in_cash = Pay.credit(fare_price + tip)
            call("TASK::TASK_LEAVE_VEHICLE", "h,h,i32,u64,u64,u64,i32->", fare, cab, 0, 0, 0, 0, 0)
            say(Text.get(Text.TRIP_COMPLETE))
            -- a house with only a mailbox has no door to go in by: the fare walks off like any pedestrian
            if dest.home and dest.door == nil then
                log("no door at this house: the fare walks off")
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
