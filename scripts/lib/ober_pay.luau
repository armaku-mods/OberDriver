--!strict
-- What a ride pays: a base fare and a price per km of the planned route (a detour pays nothing), and a tip for a
-- fast ride that the cab's damage on the way cuts down (fast alone would be too cheap).

local U = require("ober_util")
local call, log = U.call, U.log

local M = {}

local BASE, PER_KM = 12, 15
-- The ride's target time: the route at this speed plus some seconds to pull away (rides of 1.8-3.6 km took
-- 93-127 s, 19-28 m/s).
local REF_SPEED, PULL_AWAY = 20, 15
local TIP_MAX = 0.5
-- Body + engine health lost that takes the whole tip. Both read 0..1 (1 whole).
local DAMAGE_ALL = 0.3

type Ride = { route_m: number, t: number, body: number, engine: number }
local ride: Ride? = nil

local function health(cab: string): (number, number)
    local okb, body = call("VEHICLE::GET_VEHICLE_BODY_HEALTH", "h->f32", cab)
    local oke, engine = call("VEHICLE::GET_VEHICLE_ENGINE_HEALTH", "h->f32", cab)
    return if okb and type(body) == "number" then body else -1, if oke and type(engine) == "number" then engine else -1
end

-- The fare named the destination: the clock runs from here.
function M.start(cab: string, route_m: number)
    local body, engine = health(cab)
    ride = { route_m = route_m, t = 0, body = body, engine = engine }
    log(string.format("ride clock: %.1f km, target %.0f s, body %.3f, engine %.3f", route_m / 1000,
        route_m / REF_SPEED + PULL_AWAY, body, engine))
end

function M.tick(dt: number)
    local r = ride
    if r ~= nil then
        r.t += dt
    end
end

function M.cancel()
    ride = nil
end

-- At the destination: the fare and the tip in whole dollars.
function M.finish(cab: string, route_m: number): (number, number)
    local fare = math.floor(BASE + route_m / 1000 * PER_KM + 0.5)
    local r = ride
    ride = nil
    if r == nil or r.t <= 0 then
        return fare, 0
    end
    local target = r.route_m / REF_SPEED + PULL_AWAY
    local share = math.clamp(target / r.t - 1, 0, TIP_MAX)
    local body, engine = health(cab)
    local damage = 0
    if r.body >= 0 and body >= 0 then
        damage += math.max(0, r.body - body)
    end
    if r.engine >= 0 and engine >= 0 then
        damage += math.max(0, r.engine - engine)
    end
    local kept = math.clamp(1 - damage / DAMAGE_ALL, 0, 1)
    local tip = math.floor(fare * share * kept + 0.5)
    log(string.format("pay: %d $ + tip %d $ (%.0f s for a target of %.0f s, speed share %.2f; body %.3f, engine %.3f, "
        .. "damage %.3f, kept %.2f)", fare, tip, r.t, target, share, body, engine, damage, kept))
    return fare, tip
end

-- The pay goes to the bank account (the shared account the pay app's income notice stands for).
local BANK, WALLET = 0x545AA73A, 0x96F2DE61

-- Books `amount` to the player's BuckMe account; before the story opens it (no account item: -1) as cash in hand.
-- False when VISE lacks VISE::_ADD_CASH or neither is found; second, whether it went to the cash in hand.
function M.credit(amount: number): (boolean, boolean)
    local n = math.floor(amount + 0.5)
    local ok, balance = call("VISE::_ADD_CASH", "u32,i64->i64", BANK, n)
    if not ok then
        log("pay not booked: no VISE::_ADD_CASH")
        return false, false
    end
    if type(balance) == "number" and balance >= 0 then
        log(string.format("pay booked: %d, bank %d", n, balance))
        return true, false
    end
    local okw, cash = call("VISE::_ADD_CASH", "u32,i64->i64", WALLET, n)
    if okw and type(cash) == "number" and cash >= 0 then
        log(string.format("pay booked: %d, paid in cash (no BuckMe account), cash %d", n, cash))
        return true, true
    end
    log(string.format("pay not booked: bank %s, cash %s", tostring(balance), tostring(if okw then cash else "?")))
    return false, false
end

return M
