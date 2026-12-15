--!strict
-- Ober Driver: drive fares in any road vehicle. The Ober phone app sets the driver ready or signed out. Ready: once
-- the phone closes, at the wheel of a car, the shift starts (the title at once, the first fare a few seconds later)
-- and goes on fare after fare until the driver signs out, leaves the car too long, a mission starts, the other
-- protagonist takes over or a save is loaded.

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

local call, log, say = U.call, U.log, U.say

-- Ready and out of the car this long (a petrol stop fits): signed out, the shift ends. During a shift only its own
-- car counts, the one the fare sits in.
local OUT_OF_CAR_LIMIT = 20

local ready = false
-- nil while ready waits for the phone to close
local start_at: number? = nil
local had_shift = false
local out_of_car = 0
local labels_ready = false
local logged_vehicle: string? = nil

local function on_mission(): boolean
    local gameui = (vise :: any).gameui
    if gameui == nil or gameui.mission_flag == nil then
        return false
    end
    local ok, on = pcall(gameui.mission_flag)
    return ok and on == true
end

-- Why no shift can start here (words for the player), or nil. A running shift is not asked again.
local function refusal(): string?
    local ped = H.player_ped()
    local veh = if ped ~= nil then H.current_vehicle(ped) else nil
    if veh == nil or not Ride.at_wheel() then
        return Text.get(Text.DRIVER_SEAT)
    end
    if on_mission() then
        return Text.get(Text.UNAVAILABLE_NOW)
    end
    local why, info = Cabs.refused(veh)
    if veh ~= logged_vehicle then
        logged_vehicle = veh
        log("vehicle: " .. info)
    end
    if why == nil then
        return nil
    end
    return Text.get(Text.UNAVAILABLE_NOW)
end

-- The app is locked at the wheel too unless a shift could start; while ready it only needs the wheel (to stop).
local function app_locked(): boolean
    if ready or Ride.busy() then
        return not Ride.at_wheel()
    end
    return refusal() ~= nil
end

-- The app's screen shows the new status, so nothing is said here.
local function toggle_ready()
    if not ready then
        local why = refusal()
        if why ~= nil then
            say(why)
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

-- Signed out: shift, fare and ready state; `text` is said only when something was running.
local function go_offline(why: string, text: string?)
    if not (ready or Ride.busy()) then
        return
    end
    ready = false
    start_at = nil
    out_of_car = 0
    log("signed out: " .. why)
    if Ride.busy() then
        Ride.stop_shift(text)
    elseif text ~= nil then
        say(text)
    end
end

local function ready_tick(dt: number)
    if ready then
        if Ride.in_own_car() then
            if out_of_car > 0 then
                log(string.format("back in the car after %.1f s", out_of_car))
                if Ride.fare_aboard() then
                    Voice.say(H.player_ped(), Voice.DRIVER_BACK, 0.5)
                end
            end
            out_of_car = 0
        else
            if out_of_car == 0 then
                log("out of the car")
                say(Text.get(Text.GET_BACK_IN))
            end
            out_of_car += dt
        end
        if out_of_car > OUT_OF_CAR_LIMIT then
            out_of_car = 0
            local was_busy = Ride.busy()
            ready = false
            start_at = nil
            log("signed out: out of the car too long")
            if was_busy then
                Ride.stop_shift(Ride.offline_text(), true)
            else
                say(Ride.offline_text())
            end
            return
        end
    end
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

-- A mission taking over or a switch to the other protagonist ends the shift at once.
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
            go_offline("the protagonist changed", Ride.offline_text())
        end
        player_model = model
    end
end

App.init({
    ready = function(): boolean
        return ready
    end,
    locked = app_locked,
    refusal = refusal,
    toggle = toggle_ready,
    closed = phone_closed,
})

-- How long a game day lasts in real time (for keeping places fresh by game hours): the game's clock in the log.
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

vise.on_tick(function(dt)
    if not vise.native.available() then
        return
    end
    -- Paused (pause menu, map): the world stands, so do our clock and the ride's, fare's and doors' logic (in the map
    -- a seat check read "not sitting" every 2 s and sent the seated fare round to another seat, session 53); an
    -- offer holds itself.
    local held = U.paused()
    if not held then
        U.clock += dt
    end
    if not labels_ready then
        -- a reload may leave our last line standing
        labels_ready = true
        call("UILOG::_CLEAR_CACHED_OBJECTIVE", "->")
        U.clear_labels()
        Marks.reset(on_mission())
    end
    GameUI.update()
    clock_tick()
    U.game_clock_tick()
    if Stats.tick() then
        -- after a save load the shift is always off
        go_offline("a save was loaded", nil)
        Pick.forget_marks()
    end
    guard_tick()
    U.objective_tick()
    App.tick()
    ready_tick(dt)
    Ride.shift_tick(if held then 0 else dt)
    if held then
        return
    end
    Fare.tick(dt)
    Voice.tick()
    Ride.ride_tick(dt)
    Doors.tick(dt)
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
    pcall(U.clear_labels)
    App.unload()
end)

Pick.load_saved()
vise.log(string.format("ober: loaded, session %d", Pick.session))
