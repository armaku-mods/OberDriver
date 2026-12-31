--!strict
-- What a ride pays: a base fare and a price per km of the planned route (a detour pays nothing), and a tip for a
-- fast ride that the cab's damage on the way cuts down (fast alone would be too cheap). A rush ride has a limit that
-- runs from its accepted offer: in time its tip grows with the share of the limit left, whatever the cab looks like;
-- too late it pays the fare alone. The fare is higher in a car that is worth much more, the player's own or a stolen one.

local U = require("ober_util")
local Prices = require("ober_prices")
local call, log = U.call, U.log

local M = {}

local BASE, PER_KM = 12, 15
local NEXT_BASE = 20
-- The ride's target time: the route at this speed (m/s) plus some seconds to pull away.
local REF_SPEED, PULL_AWAY = 20, 15
local TIP_MAX = 0.5
M.TIP_MAX = TIP_MAX
-- Body + engine health lost that takes the whole tip; both read 0..1.
local DAMAGE_ALL = 0.3
-- A rush ride's limit: seconds to pull away, seconds for the fare to get in, and seconds a km of the way to the fare
-- and of the ride. The clock runs from the accepted offer.
local RUSH_BASE, RUSH_BOARD, RUSH_PER_KM = 15, 15, 38
-- Its tip as a share of the fare: this much for being just in time (above TIP_MAX: always worth more than any other
-- ride's), RUSH_TIP_GAIN more for the whole limit left, never over RUSH_TIP_MAX (reached with 25 % left).
local RUSH_TIP_MIN, RUSH_TIP_GAIN, RUSH_TIP_MAX = 0.7, 2, 1.2

-- The fare in a car the game itself sells for this much or more.
local BANDS = { { price = 300000, times = 2 }, { price = 120000, times = 1.5 }, { price = 60000, times = 1.25 } }

-- More target time on the way from one stop of a ride with several to the next: such a way is short and slow, and the
-- getting out runs on its clock.
local STOP_TIME = 10

type Ride = { route_m: number, t: number, body: number, engine: number, more: number? }
local ride: Ride? = nil
-- What the stops of a ride with several brought so far.
type Sum = { fares: number, tips: number, t: number }
local sum: Sum? = nil
-- A rush ride's clock, from its accepted offer.
type Rush = { limit: number, t: number }
local rush: Rush? = nil

local function health(cab: string): (number, number)
    if not U.exists(cab) then
        return -1, -1
    end
    local okb, body = call("VEHICLE::GET_VEHICLE_BODY_HEALTH", "h->f32", cab)
    local oke, engine = call("VEHICLE::GET_VEHICLE_ENGINE_HEALTH", "h->f32", cab)
    return if okb and type(body) == "number" then body else -1, if oke and type(engine) == "number" then engine else -1
end

-- What the fare is multiplied by in this car, and the car's price; 1 and nil for one the game has no price for.
local function worth(cab: string): (number, number?)
    if not U.exists(cab) then
        return 1, nil
    end
    local price = Prices[string.upper(string.sub(tostring(U.model_of(cab)), 3))]
    if price ~= nil then
        for _, band in BANDS do
            if price >= band.price then
                return band.times, price
            end
        end
    end
    return 1, price
end

-- The seconds a rush ride may take from its accepted offer: over this route, after `way_m` to the fare.
function M.limit(route_m: number, way_m: number?): number
    return RUSH_BASE + RUSH_BOARD + (route_m + (way_m or 0)) / 1000 * RUSH_PER_KM
end

function M.rush(limit: number)
    rush = { limit = limit, t = 0 }
    log(string.format("rush ride: the clock runs, %.0f s to the stop", limit))
end

function M.rush_tick(dt: number)
    local h = rush
    if h ~= nil then
        h.t += dt
    end
end

function M.rush_off()
    rush = nil
end

-- Below 0: over the limit; nil on any other ride.
function M.left(): number?
    local h = rush
    return if h ~= nil then h.limit - h.t else nil
end

function M.start(cab: string, route_m: number)
    local body, engine = health(cab)
    ride = { route_m = route_m, t = 0, body = body, engine = engine }
    local left = M.left()
    log(string.format("ride clock: %.1f km, target %.0f s%s, body %.3f, engine %.3f", route_m / 1000,
        route_m / REF_SPEED + PULL_AWAY, if left ~= nil then string.format(", a rush ride with %.0f s left", left) else "",
        body, engine))
    local times, price = worth(cab)
    log(string.format("the car: %s, the fare x%.2f", if price ~= nil then price .. " $" else "no price", times))
end

function M.tick(dt: number)
    local r = ride
    if r ~= nil then
        r.t += dt
    end
end

function M.cancel()
    ride, rush, sum = nil, nil, nil
end

local function price(route_m: number, times: number, base: number?): number
    return math.floor(((base or BASE) + route_m / 1000 * PER_KM) * times + 0.5)
end

-- The share of the fare a ride's time is worth as a tip, and its target.
local function for_speed(r: Ride): (number, number)
    local target = r.route_m / REF_SPEED + PULL_AWAY + (r.more or 0)
    return math.clamp(target / r.t - 1, 0, TIP_MAX), target
end

-- The health lost since the ride's start, and the cab's now.
local function damage_since(r: Ride, cab: string): (number, number, number)
    local body, engine = health(cab)
    local damage = 0
    if r.body >= 0 and body >= 0 then
        damage += math.max(0, r.body - body)
    end
    if r.engine >= 0 and engine >= 0 then
        damage += math.max(0, r.engine - engine)
    end
    return damage, body, engine
end

local function kept_of(damage: number): number
    return math.clamp(1 - damage / DAMAGE_ALL, 0, 1)
end

function M.finish(cab: string, route_m: number): (number, number)
    local fare = price(route_m, (worth(cab)))
    local r, h = ride, rush
    ride, rush = nil, nil
    if r == nil or r.t <= 0 then
        return fare, 0
    end
    local share, target = for_speed(r)
    if h ~= nil then
        local left = (h.limit - h.t) / h.limit
        share = if left >= 0 then math.min(RUSH_TIP_MIN + RUSH_TIP_GAIN * left, RUSH_TIP_MAX) else 0
    end
    local damage, body, engine = damage_since(r, cab)
    -- On a rush ride the cab's state does not count: the fare wants to be there in time.
    local kept = if h ~= nil then 1 else kept_of(damage)
    local tip = math.floor(fare * share * kept + 0.5)
    log(string.format("pay: %d $ + tip %d $ (%.0f s for a target of %.0f s, speed share %.2f; body %.3f, engine %.3f, "
        .. "damage %.3f, kept %.2f)", fare, tip, r.t, target, share, body, engine, damage, kept))
    if h ~= nil then
        log(string.format("rush ride: %.0f s of a limit of %.0f s from the accepted offer, %s", h.t, h.limit,
            if h.t <= h.limit then string.format("%.0f %% of it left", (h.limit - h.t) / h.limit * 100) else "too late: no tip"))
    end
    return fare, tip
end

-- At stop `k` of `n`: paid as a ride of its own over the `route_m` since the stop before, each of the `out` who get out
-- there tips by its time and the damage on it. `gone`: the routes to stops that fell away before it: their price comes
-- here, no tip on it, and they are in the time. The clock of the next stop (`next_m` away) runs from here, the getting
-- out in it. Answers the price, the tip of each, and the price without what fell away.
function M.stop(cab: string, route_m: number, gone: { number }, out: number, k: number, n: number, next_m: number?): (number, number, number)
    local times = worth(cab)
    local own = price(route_m, times, if k == 1 and #gone == 0 then BASE else NEXT_BASE)
    local fare = own
    for i, m in gone do
        fare += price(m, times, if k == 1 and i == 1 then BASE else NEXT_BASE)
    end
    local r = ride or { route_m = route_m, t = 0, body = -1, engine = -1 }
    local share, target = 0, 0
    if r.t > 0 then
        share, target = for_speed(r)
    end
    local damage, body, engine = damage_since(r, cab)
    local kept = kept_of(damage)
    local each = math.floor(own * share * kept + 0.5)
    log(string.format("pay: stop %d of %d, %d out: %d $%s + %s (%.0f s for a target of %.0f s, speed share %.2f; body %.3f, engine %.3f, "
        .. "damage %.3f, kept %.2f)", k, n, out, fare, if fare ~= own then string.format(" (%d $ of it for %d that fell away)", fare - own, #gone) else "",
        if out > 1 then string.format("%d tips of %d $", out, each) else string.format("tip %d $", each), r.t, target, share, body, engine,
        damage, kept))
    local s = sum or { fares = 0, tips = 0, t = 0 }
    s.fares, s.tips, s.t = s.fares + fare, s.tips + each * out, s.t + r.t
    if next_m ~= nil then
        sum = s
        ride = { route_m = next_m :: number, t = 0, body = body, engine = engine, more = STOP_TIME }
    else
        log(string.format("pay: %d stops: %d $ + tips %d $ = %d $, %.0f s from the first start", n, s.fares, s.tips, s.fares + s.tips, s.t))
        sum, ride = nil, nil
    end
    return fare, each, own
end

-- The pay goes to the bank account (the shared account the pay app's income notice stands for).
local BANK, WALLET = 0x545AA73A, 0x96F2DE61
local HAND = 20000

local SHOWN = " (the wallet was empty: the game shows it)"

local function into_wallet(n: number): (boolean, any, boolean, boolean)
    local okb, before = call("VISE::_ADD_CASH", "u32,i64->i64", WALLET, 0)
    if okb and type(before) == "number" and before + n > HAND then
        return false, before, false, true
    end
    local ok, cash = call("VISE::_ADD_CASH", "u32,i64->i64", WALLET, n)
    local booked = ok and type(cash) == "number" and cash >= 0
    return booked, if ok then cash else "?", booked and okb and before == 0, false
end

function M.cash(amount: number): (boolean, boolean)
    local booked, cash, shown, full = into_wallet(math.floor(amount + 0.5))
    log(string.format("cash in hand: %d, %s%s", amount, if booked then "now " .. tostring(cash) elseif full then string.format("not booked: the hand is full (cash %d)", cash)
        else "not booked", if shown then SHOWN else ""))
    return booked, shown
end

-- Before the story opens the account (-1) it goes to the cash in hand.
function M.credit(amount: number): (boolean, boolean, boolean)
    local n = math.floor(amount + 0.5)
    local okr, room = call("VISE::_BANK_ROOM", "->i64")
    local bank_full, balance: any = okr and type(room) == "number" and room >= 0 and n > room, "?"
    if not bank_full then
        local ok
        ok, balance = call("VISE::_ADD_CASH", "u32,i64->i64", BANK, n)
        if not ok then
            log("pay not booked: no VISE::_ADD_CASH")
            return false, false, false
        end
        if type(balance) == "number" and balance >= 0 then
            log(string.format("pay booked: %d, bank %d", n, balance))
            return true, false, false
        end
    end
    local booked, cash, shown, full = into_wallet(n)
    if booked then
        log(string.format("pay booked: %d, paid in cash (%s), cash %d%s", n, if bank_full then string.format("the bank is full: room %d", room) else "no BuckMe account", cash,
            if shown then SHOWN else ""))
        return true, true, shown
    end
    log("pay not booked: " .. (if bank_full then string.format("the bank is full (room %d), %s (cash %s)", room, if full then "the hand too" else "nor in cash", tostring(cash))
        elseif full then string.format("no BuckMe account, the hand is full (cash %d)", cash)
        else string.format("bank %s, cash %s", tostring(balance), tostring(cash))))
    return false, false, false
end

return M
