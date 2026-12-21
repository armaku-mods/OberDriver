--!strict
-- Ober Driver: drive fares in any road vehicle; the phone app signs the driver in and out.

local H = require("vise_helpers")
local GameUI = require("game_ui")
local U = require("ober_util")
local Text = require("ober_text")
local Cabs = require("ober_cabs")
local Pick = require("ober_pick")
local Ride = require("ober_ride")
local App = require("ober_app")
local Stats = require("ober_stats")
local Marks = require("ober_marks")
local Fare = require("ober_fare")
local Voice = require("ober_voice")
local Donor = require("ober_donor")
local Doors = require("ober_doors")
local Prompt = require("ober_prompt")
local Line = require("ober_line")
local Seat = require("ober_seat")

local call, log = U.call, U.log

local BACK_SECONDS, BACK_SHARE = 20, 0.7

local ready = false
local start_at: number? = nil
local had_shift = false
local was_out = false
local marks_ready = false
local logged_vehicle: string? = nil

local function on_mission(): boolean
    local gameui = (vise :: any).gameui
    if gameui == nil or gameui.mission_flag == nil then
        return false
    end
    local ok, on = pcall(gameui.mission_flag)
    return ok and on == true
end

local function refusal(): string?
    local ped = H.player_ped()
    local veh = if ped ~= nil then H.current_vehicle(ped) else nil
    if veh == nil or not Ride.at_wheel() then
        return Text.get(Text.DRIVER_SEAT)
    end
    if on_mission() then
        return Text.get(Text.UNAVAILABLE_NOW)
    end
    local why = Cabs.refused(veh)
    if veh ~= logged_vehicle then
        logged_vehicle = veh
        local car, seats = Cabs.describe(veh)
        log("vehicle: " .. car)
        log("seats: " .. seats)
    end
    if why == nil then
        return nil
    end
    -- no seat a fare can take: said in the game's own words
    return Text.get(if why == "seat" then Text.NO_SEATS else Text.UNAVAILABLE_NOW)
end

local SAID_MS = 4000
local said: number? = nil
local said_until = 0

-- The app's screen shows the new status; only a start that cannot be gets its reason.
local function toggle_ready()
    if not ready then
        local why = refusal()
        if why ~= nil then
            -- A subtitle: on the objective line these words bring up the minimap and make the player's vehicles blink.
            local words = if why == Text.get(Text.UNAVAILABLE_NOW) then why
                else string.format("%s: %s", Text.get(Text.UNAVAILABLE), why)
            -- One at a time: repeated presses stack them.
            if said ~= nil and U.clock < said_until then
                pcall((vise :: any).subtitle.clear, said)
            end
            local ok, shown, err = pcall((vise :: any).subtitle.show, words, SAID_MS)
            said, said_until = if ok and type(shown) == "number" then shown else nil, U.clock + SAID_MS / 1000
            if said == nil then
                log("subtitle not shown: " .. tostring(if ok then err else shown))
            end
            return
        end
    end
    ready = not ready
    start_at = nil
    log(if ready then "ready" else "signed out")
    if not ready and Ride.busy() then
        Ride.stop_shift(nil)
    end
end

local function phone_closed()
    if ready and not Ride.on_shift() and start_at == nil then
        start_at = U.clock
        log("phone closed, shift starts")
    end
end

local function go_offline(why: string, text: string?, failed: boolean?)
    if not (ready or Ride.busy()) then
        return
    end
    ready = false
    start_at = nil
    log("signed out: " .. why)
    if Ride.busy() then
        Ride.stop_shift(text, failed)
    elseif text ~= nil then
        Line.note(text)
    end
end

local function seat_tick(dt: number)
    local cab = Ride.cab()
    local before = Seat.out
    Seat.tick(cab, dt)
    if not ready then
        was_out = false
        Line.off("seat")
        return
    end
    if Seat.inside then
        if was_out then
            was_out = false
            log(string.format("back in the car after %.1f s", before))
            Line.off("seat")
            Ride.back()
        end
        return
    end
    if not was_out then
        was_out = true
        Line.off("leg")
        log("out of the car")
    end
    local seconds, metres = Ride.patience()
    local ped = H.player_ped()
    -- a cab that is no more has no place to be far from (its handle reads as the map's origin): `Ride` ends that shift
    local at, car = if ped ~= nil then U.position(ped) else nil, if cab ~= nil and U.exists(cab) then U.position(cab) else nil
    local far = if at ~= nil and car ~= nil then U.distance(at, car) else 0
    if Seat.out > seconds or far > metres then
        local why = string.format("%.0f s out of the car, %.0f m from it", Seat.out, far)
        if Ride.on_ride() and far <= Ride.WAITS_METRES then
            log("ride lost: " .. why)
            Seat.out = 0
            Ride.lose_ride()
        else
            go_offline(why, Text.get(Text.SIGNED_OUT), true)
        end
        return
    end
    if Seat.out < BACK_SECONDS or Seat.out > seconds - BACK_SECONDS or far > metres * BACK_SHARE then
        Line.set("seat", Text.get(if cab ~= nil then Text.GET_BACK_IN else Text.DRIVER_SEAT))
    else
        Line.off("seat")
    end
end

-- A save load moves the player a tick before the game ends its scripts and is reported only after:
-- a player suddenly elsewhere is waited on.
local JUMP_ANY, JUMP_CAB, JUMP_WAIT = 200, 20, 5
type Place = { x: number, y: number, z: number }
local last_at: Place? = nil
local last_cab: string? = nil
local last_car: Place? = nil
local sat = false
local jump_until: number? = nil

-- A load can take the cab first and leave the driver where they stand: the place of a cab that is no more reads as
-- the map's origin.
local function jumped(): string?
    local ped = H.player_ped()
    local at = if ped ~= nil then U.position(ped) else nil
    local before = last_at
    last_at = at
    local cab = Ride.cab()
    local car = if cab ~= nil then U.position(cab) else nil
    local car_before = if cab == last_cab then last_car else nil
    last_cab, last_car = cab, car
    if cab ~= nil and car_before ~= nil then
        if car == nil then
            if not U.exists(cab) then
                return "the cab is gone"
            end
        elseif U.distance(car, car_before) > JUMP_ANY then
            return string.format("the cab is %.0f m from where it stood", U.distance(car, car_before))
        end
    end
    if at == nil or before == nil then
        return nil
    end
    local moved = U.distance(at, before)
    if moved > JUMP_ANY then
        return string.format("the player is %.0f m away", moved)
    end
    local far = if sat and car ~= nil then U.distance(at, car) else 0
    return if far > JUMP_CAB then string.format("the player is %.0f m from the cab", far) else nil
end

local function ready_tick()
    local on_shift = Ride.on_shift()
    if had_shift and not on_shift and ready then
        start_at = U.clock
    end
    had_shift = on_shift
    if not ready or on_shift or start_at == nil or U.clock < (start_at :: number) then
        return
    end
    if not Ride.can_start() then
        return
    end
    start_at = nil
    Ride.start_shift()
end

local player_model: string? = nil
local mission_was = false
local function guard_tick()
    local mission = on_mission()
    if mission ~= mission_was then
        mission_was = mission
        log("mission flag " .. (if mission then "on" else "off"))
        if mission then
            Marks.mission_started()
        else
            Marks.mission_over()
        end
    end
    if mission then
        go_offline("a mission started", Ride.offline_text())
    end
    local ped = H.player_ped()
    local model = if ped ~= nil then U.model_of(ped) else nil
    if model ~= nil then
        if player_model ~= nil and model ~= player_model then
            log(string.format("player model %s -> %s", tostring(player_model), tostring(model)))
            -- no line at a switch of protagonist
            go_offline("the protagonist changed", nil)
        end
        player_model = model
    end
end

App.init({
    ready = function(): boolean
        return ready
    end,
    refusal = refusal,
    toggle = toggle_ready,
    closed = phone_closed,
})

local CLOCK_EVERY = 120
local clock_log_at = 0
local function clock_tick()
    if U.clock < clock_log_at then
        return
    end
    clock_log_at = U.clock + CLOCK_EVERY
    local okd, day = call("CLOCK::GET_CLOCK_DAY_OF_MONTH", "->i32")
    local okh, h = call("CLOCK::GET_CLOCK_HOURS", "->i32")
    local okm, m = call("CLOCK::GET_CLOCK_MINUTES", "->i32")
    local okp, ms = call("CLOCK::GET_MILLISECONDS_PER_GAME_MINUTE", "->i32")
    log(string.format("game clock: day %s %s:%s, %s ms per game minute", if okd then tostring(day) else "?",
        if okh then string.format("%02d", h) else "?", if okm then string.format("%02d", m) else "?",
        if okp then tostring(ms) else "?"))
end

local SLOW_MS, SLOW_EVERY, MEAN_EVERY = 4, 10, 60
local slow_at, slow_n, slow_worst = 0, 0, 0
local mean_at, mean_sum, mean_n, mean_worst = MEAN_EVERY, 0, 0, 0
local function slow_tick(began: number)
    local ms = (vise.time.clock() - began) * 1000
    mean_sum += ms
    mean_n += 1
    mean_worst = math.max(mean_worst, ms)
    if U.clock >= mean_at then
        mean_at = U.clock + MEAN_EVERY
        log(string.format("ticks: %.2f ms each on average, the longest %.1f, over %d (%s, %s on foot)", mean_sum / mean_n, mean_worst,
            mean_n, Ride.doing(), tostring(Fare.on_foot())))
        mean_sum, mean_n, mean_worst = 0, 0, 0
    end
    if ms < SLOW_MS then
        return
    end
    slow_n += 1
    slow_worst = math.max(slow_worst, ms)
    if U.clock >= slow_at then
        slow_at = U.clock + SLOW_EVERY
        log(string.format("slow tick: %.1f ms (%d over %d ms since the last line, the worst %.1f; %s, %s on foot)", ms, slow_n,
            SLOW_MS, slow_worst, Ride.doing(), tostring(Fare.on_foot())))
        slow_n, slow_worst = 0, 0
    end
end

vise.on_tick(function(dt)
    if not vise.native.available() then
        return
    end
    local began = vise.time.clock()
    -- Paused: the world stands, so does our logic (a seat check would read "not sitting"); an offer holds itself.
    local held = U.paused()
    if not held then
        U.clock += dt
    end
    if not marks_ready then
        marks_ready = true
        Marks.reset(on_mission())
    end
    GameUI.update()
    clock_tick()
    U.game_clock_tick()
    if Stats.tick() then
        -- The old world's blips and prompts went with the load; no waiting line is said into the new one. The load
        -- can show in the very tick the player is moved: that move is the load's, nothing waits on it.
        jump_until = nil
        last_at, last_cab, last_car = nil, nil, nil
        Marks.forget()
        Prompt.forget()
        Voice.clear()
        go_offline("a save was loaded", nil)
        Pick.forget_marks()
    end
    local jump = jumped()
    -- signed out, a fare of the last ride may still be on foot and a door of theirs still unlocked
    local ours = ready or Ride.busy() or Fare.on_foot() > 0 or Doors.watching()
    if jump ~= nil and jump_until == nil and ours then
        jump_until = U.clock + JUMP_WAIT
        log(string.format("%s all at once: waiting up to %d s for a save load", jump, JUMP_WAIT))
    end
    if jump_until ~= nil then
        if U.clock < jump_until and ours then
            App.tick()
            return
        end
        jump_until = nil
        log("no save was loaded: on as usual")
    end
    guard_tick()
    App.tick()
    seat_tick(if held then 0 else dt)
    sat = Seat.inside and Ride.cab() ~= nil
    ready_tick()
    Ride.shift_tick(if held then 0 else dt)
    if held then
        return
    end
    Fare.tick(dt)
    Voice.tick()
    Ride.ride_tick(dt)
    local dismissed, words = Ride.dismissal()
    if dismissed ~= nil then
        go_offline(dismissed, words or Text.get(Text.SIGNED_OUT), true)
    end
    Doors.tick(dt)
    Line.tick(dt)
    slow_tick(began)
end)

vise.on_unload(function(_reason)
    pcall(Ride.stop_shift, nil)
    pcall(Pick.release_routes)
    pcall(Marks.clear_all)
    pcall(Voice.clear)
    pcall(Fare.let_all_go)
    pcall(Doors.release)
    pcall(Prompt.clear)
    pcall(Donor.release)
    pcall(Line.unload)
    App.unload()
end)

Pick.load_saved()
vise.log(string.format("ober: loaded, session %d", Pick.session))
