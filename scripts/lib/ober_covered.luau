--!strict
-- People in everyday clothes with nothing but a cover before the face. Nobody has to be near: model, outfit and cover
-- are asked for by number (ober_looks).

local U = require("ober_util")
local Looks = require("ober_looks")
local call, yes, log, exists = U.call, U.yes, U.log, U.exists

local M = {}

export type Clothes = { model: string, outfit: number, kind: string, cover: string, cover_model: string, cover_outfit: number, under: { number },
    phase: string, t: number, all: number, req: string?, cover_req: string?, coll: number?, look: string?, ped: string?, want: { string }, pieces: number,
    forced: boolean, checked: number?, model_held: boolean }

local SKI_MASKS = 0.2
local LOAD_LIMIT, WEARS_LIMIT, LOOK_LIMIT, CHECK_AFTER = 8, 2, 5, 0.5
local WORN_FOR = 1.0
local LEAST = 8
local LATER, OFF_AFTER = 30, 1
local KIND: { [string]: string } = { b = "bandana", g = "gaiter" }
local EMPTY = string.rep("\0", 16)
local END = "0x0000000000000000"

local decks: { [string]: { string } } = {}
local held: { Clothes } = {}
local next_at = 0

local function shuffled(out: { string }): { string }
    for i = #out, 2, -1 do
        local j = math.random(i)
        out[i], out[j] = out[j], out[i]
    end
    return out
end

local function rows(out: { string }, text: string, before: string)
    for line in string.gmatch(text, "[^\n]+") do
        table.insert(out, before .. line)
    end
end

local function next_of(sex: string, kind: string): { string }
    local key = sex .. kind
    local deck = decks[key]
    if deck == nil or #deck == 0 then
        deck = {}
        if kind == "looks" then
            rows(deck, Looks.man.looks, "man ")
            rows(deck, Looks.woman.looks, "woman ")
        else
            rows(deck, (Looks :: any)[sex][kind], "")
        end
        decks[key] = shuffled(deck)
    end
    return string.split(table.remove(deck) :: string, " ")
end

local function request(model: string, outfit: number): string?
    local ok, req = call("VISE::_REQUEST_MODEL_OUTFIT", "u64,u32->h", model, outfit)
    return if ok and type(req) == "string" and req ~= EMPTY then req else nil
end

local function to(c: Clothes, phase: string)
    c.phase, c.t = phase, 0
end

local function drop_model(c: Clothes)
    if c.model_held then
        c.model_held = false
        call("STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "u64->", c.model)
    end
end

function M.release(c: Clothes)
    drop_model(c)
    if c.coll ~= nil then
        call("MISC::_RELEASE_OUTFIT_COLLECTION", "u32->", c.coll)
    end
    for _, req in { c.req or EMPTY, c.cover_req or EMPTY } do
        if req ~= EMPTY then
            call("MISC::_RELEASE_OUTFIT_REQUEST", "h->", req)
        end
    end
    c.coll, c.req, c.cover_req, c.look = nil, nil, nil, nil
    local i = table.find(held, c)
    if i ~= nil then
        table.remove(held, i)
    end
end

local function fails(c: Clothes, why: string)
    log(string.format("covered clothes: %s (model %s, outfit %08X, %s %s)", why, c.model, c.outfit, c.kind, c.cover))
    M.release(c)
    to(c, "failed")
end

function M.ask(but: { [string]: boolean }): Clothes
    local w = next_of("", "looks")
    for _ = 1, 20 do
        if not but["0x" .. w[2]] then
            break
        end
        table.insert(decks.looks, 1, table.concat(w, " "))
        w = next_of("", "looks")
    end
    local at = math.random(#w[4])
    local kind = if math.random() < SKI_MASKS then "ski_mask" else KIND[string.sub(w[4], at, at)]
    local cover = next_of(w[1], kind)
    local under: { number } = {}
    for i = 5, #w do
        local beard = string.sub(w[i], 1, 1) == "-"
        if beard or kind == "ski_mask" then
            table.insert(under, tonumber(if beard then string.sub(w[i], 2) else w[i], 16) :: number)
        end
    end
    local c: Clothes = { model = "0x" .. w[2], outfit = tonumber(w[3], 16) :: number, kind = kind, cover = "0x" .. cover[1], cover_model = "0x" .. cover[2],
        cover_outfit = tonumber(cover[3], 16) :: number, under = under, phase = "load", t = 0, all = 0, want = {}, pieces = -1, forced = false,
        model_held = true }
    table.insert(held, c)
    call("STREAMING::REQUEST_MODEL", "u64->", c.model)
    c.req, c.cover_req = request(c.model, c.outfit), request(c.cover_model, c.cover_outfit)
    if c.req == nil or c.cover_req == nil then
        fails(c, "refused")
    end
    return c
end

local function collection(): number?
    local ok, coll = call("MISC::_REQUEST_OUTFIT_COLLECTION", "->u32")
    return if ok and type(coll) == "number" and bit32.band(coll, 0xFFFF) ~= 0xFFFF then coll else nil
end

local function worn_by(ped: string): ({ [string]: boolean }, number)
    local out: { [string]: boolean }, count = {}, 0
    local coll = collection()
    if coll ~= nil then
        if yes("MISC::_COPY_PED_OUTFIT_TO_COLLECTION", "h,u32->b", ped, coll) then
            for i = 0, 127 do
                local ok, item = call("VISE::_GET_OUTFIT_COLLECTION_ITEM", "i32,i32->u64", coll, i)
                if not ok or type(item) ~= "string" or item == END then
                    break
                end
                out[string.upper(string.sub(item, 3))] = true
                count += 1
            end
        end
        call("MISC::_RELEASE_OUTFIT_COLLECTION", "u32->", coll)
    end
    return out, count
end

local function wears(c: Clothes): (boolean, string)
    local worn, count = worn_by(c.ped :: string)
    local missing: { string } = {}
    for _, item in c.want do
        if not worn[item] then
            table.insert(missing, item)
        end
    end
    return #c.want > 0 and #missing == 0, string.format("%d pieces, %d of %d missing%s", count, #missing, #c.want,
        if #missing > 0 then ": " .. table.concat(missing, " ", 1, math.min(#missing, 6)) else "")
end

local function cover_up(c: Clothes): boolean
    local own = worn_by(c.ped :: string)
    local coll = collection()
    c.coll = coll
    if coll == nil or not yes("MISC::_COPY_PED_OUTFIT_TO_COLLECTION", "h,u32->b", c.ped, coll) then
        return false
    end
    c.want = { string.sub(c.cover, 3) }
    for item in own do
        if table.find(c.under, tonumber(string.sub(item, 9), 16) :: number) == nil then
            table.insert(c.want, item)
        end
    end
    for _, item in c.under do
        call("MISC::_REMOVE_OUTFIT_COLLECTION_ITEM", "u32,u32->b", coll, item)
    end
    return yes("MISC::_INSERT_OUTFIT_COLLECTION_ITEM", "u32,u64->b", coll, c.cover) and yes("VISE::_LOAD_OUTFIT_COLLECTION", "i32->b", coll)
end

local function own_look(c: Clothes)
    call("PED::_SET_PRESET_OUTFIT_FOR_PED", "h,u32->b", c.ped, 0)
    to(c, "check")
end

local function force(c: Clothes)
    c.forced = true
    if not yes("MISC::_FORCE_APPLY_OUTFIT_AND_OVERRIDES_FROM_COLLECTION_TO_PED", "u32,u64,h,u64,u64,u32->b", c.coll, 0, c.ped, 0, 0, 0) then
        call("MISC::_FORCE_APPLY_OUTFIT_FROM_COLLECTION_TO_PED", "u32,u64,h,u32->b", c.coll, 0, c.ped, 0)
    end
    own_look(c)
end

function M.put_on(c: Clothes, ped: string)
    c.ped = ped
    drop_model(c)
    if not yes("INVENTORY::_APPLY_INVENTORY_ITEM_TO_PED", "h,h,b->b", ped, c.req, false) then
        fails(c, "their own clothes are not taken")
        return
    end
    to(c, "own")
end

function M.step(c: Clothes, dt: number)
    if c.phase == "done" or c.phase == "failed" then
        return
    end
    c.t += dt
    if c.phase == "load" then
        local there = yes("MISC::_HAS_OUTFIT_REQUEST_LOADED", "h->b", c.req) and yes("MISC::_HAS_OUTFIT_REQUEST_LOADED", "h->b", c.cover_req)
        if there and (c.t > LOAD_LIMIT or yes("STREAMING::HAS_MODEL_LOADED", "u64->b", c.model)) then
            to(c, "loaded")
        elseif c.t > LOAD_LIMIT then
            fails(c, "not loaded")
        end
        return
    elseif c.phase == "loaded" then
        return
    end
    c.all += dt
    if c.phase == "own" and c.t > 0.1 then
        local _, count = worn_by(c.ped :: string)
        if count >= LEAST and count == c.pieces then
            call("ENTITY::RESET_ENTITY_ALPHA", "h->", c.ped)
            call("ENTITY::SET_ENTITY_VISIBLE", "h,b->", c.ped, true)
            to(c, "wait")
        elseif c.all > WEARS_LIMIT then
            fails(c, string.format("their own clothes are not on, %d pieces", count))
        else
            c.pieces, c.t = count, 0
        end
    elseif c.phase == "wait" and c.t > WORN_FOR then
        if cover_up(c) then
            to(c, "look")
        elseif c.coll ~= nil then
            force(c)
        else
            fails(c, "no collection")
        end
    elseif c.phase == "look" then
        if c.look == nil then
            local ok, look = call("MISC::_GET_APPEARANCE_OF_OUTFIT_COLLECTION", "i32->h", c.coll)
            c.look = if ok and type(look) == "string" and look ~= EMPTY then look else nil
        end
        if c.look ~= nil and yes("MISC::_HAS_OUTFIT_REQUEST_LOADED", "h->b", c.look) then
            call("INVENTORY::_APPLY_INVENTORY_ITEM_TO_PED", "h,h,b->b", c.ped, c.look, false)
            own_look(c)
        elseif c.t > LOOK_LIMIT then
            force(c)
        end
    elseif c.phase == "check" and c.t > CHECK_AFTER then
        local good, what = wears(c)
        if good then
            log(string.format("covered clothes on after %.1f s%s: %s %s, %s, model %s, outfit %08X", c.all, if c.forced then ", forced" else "", c.kind,
                c.cover, what, c.model, c.outfit))
            c.checked = U.clock + LATER
            to(c, "done")
        elseif c.forced then
            fails(c, "not on, " .. what)
        else
            force(c)
        end
    end
end

function M.uncover(ped: string)
    for _, c in held do
        if c.ped == ped and c.phase == "done" then
            c.phase, c.checked = "bare", U.clock + OFF_AFTER
            call("INVENTORY::_APPLY_INVENTORY_ITEM_TO_PED", "h,h,b->b", ped, c.req, false)
            call("PED::_SET_PRESET_OUTFIT_FOR_PED", "h,u32->b", ped, 0)
        end
    end
end

function M.tick()
    if U.clock < next_at then
        return
    end
    next_at = U.clock + 1
    for _, c in table.clone(held) do
        if c.ped == nil then
            continue
        elseif not exists(c.ped :: string) then
            M.release(c)
        elseif c.checked ~= nil and U.clock > c.checked :: number then
            c.checked = nil
            if c.phase == "bare" then
                local worn, count = worn_by(c.ped :: string)
                log(string.format("%s: %s %s, %d pieces", if worn[string.sub(c.cover, 3)] then "the cover is STILL on" else "the face is bare again", c.kind, c.cover, count))
            else
                local _, what = wears(c)
                log(string.format("covered clothes after %d s: %s", LATER, what))
            end
        end
    end
end

function M.forget()
    for _, c in held do
        c.coll, c.req, c.cover_req, c.look, c.model_held = nil, nil, nil, nil, false
    end
    held = {}
end

function M.let_all_go()
    for _, c in table.clone(held) do
        M.release(c)
    end
end

return M
