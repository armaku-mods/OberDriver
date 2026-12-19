--!strict
-- Ober's screen inside the phone: a display surface of ours put on the phone in the hand, drawn every frame with
-- sprites of our own pictures (as VICEHUSTLING's TRAP app does). Needs VISE ticking every game frame (0.6.0,
-- game_tick = frame): a frame without the sprites shows the surface empty.
-- 1.0.2.1: _ALLOCATE_RENDER_TARGET i32,i32,i32,b->i32 (690 x 1206 as the phone's), _UPDATE_RENDER_TARGET_ON_ENTITY
-- h,i32,i32 (entity, 0, surface), HUD::_GET_ENTITY_RENDER_TARGET_ID h,i32->i32 (the phone's own, given back),
-- HUD::SET_TEXT_RENDER_ID i32 (0: the screen), _DRAW_SCRIPT_SPRITE_WITH_UV (picture's store key, its name hash, middle
-- x, y, w, h in parts of the surface, turn, r, g, b, a 0..255, u1, v1, u2, v2).

local U = require("ober_util")
local Glyphs = require("ober_glyphs")
local Cjk = require("ober_cjk")

local call, log = U.call, U.log

local M = {}

M.W, M.H = 690, 1206
-- Frames drawn into the surface before it goes on the phone (an empty one showed the phone's lock screen).
local WARM = 3

export type Colour = { number }
type Pic = { key: string, hash: number, w: number, h: number }
local pics: { [string]: Pic } = {}
type Face = { px: number, ascent: number, descent: number, glyphs: { [number]: { number } }, kern: { [number]: number } }
local FACES = (Glyphs.faces :: any) :: { [string]: Face }
local loaded = false

local rt, rt_was, phone: string?, linked, drawn = -1, -1, nil, false, 0

local function load(path: string, name: string, w: number, h: number)
    local g = (vise :: any).gameui
    if g == nil or g.picture_load == nil then
        return
    end
    local ok, key, err = pcall(g.picture_load, path, name)
    if ok and key then
        pics[name] = { key = tostring(key), hash = vise.joaat(name), w = w, h = h }
    else
        log(string.format("phone screen: picture %s not loaded: %s", name, tostring(if ok then err else key)))
    end
end

-- Once, on the game's script thread.
function M.load()
    if loaded then
        return
    end
    loaded = true
    load("media/ober_px.png", "ober_px", 8, 8)
    load("media/ober_round.png", "ober_round", 256, 256)
    load("media/ober_glyphs.png", "ober_glyphs", Glyphs.width, Glyphs.height)
    load("media/ober_masks.png", "ober_masks", 512, 256)
    load("media/ober_ui.png", "ober_ui", 1024, 1024)
end

function M.ready(): boolean
    return pics.ober_px ~= nil and pics.ober_glyphs ~= nil
end

local function find_phone(me: string): string?
    local okm, model = call("MOBILE::_GET_MOBILE_PHONE_MODEL_FOR_PED", "h->u32", me)
    if not okm then
        return nil
    end
    local hands = { "ENTITY::_GET_ENTITY_ATTACHED_TO_PED_RIGHT_HAND", "ENTITY::_GET_ENTITY_ATTACHED_TO_PED_LEFT_HAND" }
    for _, name in hands do
        local ok, e = call(name, "h->h", me)
        if ok and e ~= nil and vise.native.handle_valid(e) then
            local ok2, m = call("ENTITY::GET_ENTITY_MODEL", "h->u32", e)
            if ok2 and m == model then
                return e
            end
        end
    end
    return nil
end

-- The phone's display back to the game, our surface released.
function M.detach()
    if rt >= 0 then
        if linked and phone ~= nil and vise.native.handle_valid(phone :: string) and rt_was >= 0 then
            call("GRAPHICS::_UPDATE_RENDER_TARGET_ON_ENTITY", "h,i32,i32->i32", -- vise-validate: ignore
                phone, 0, rt_was)
        end
        call("GRAPHICS::_DEALLOCATE_RENDER_TARGET", "i32->", rt)
    end
    rt, rt_was, phone, linked, drawn = -1, -1, nil, false, 0
end

-- A surface ready to draw into for the phone in the hand; false when there is no phone in a hand.
local function attach(me: string): boolean
    local p = find_phone(me)
    if p == nil then
        return false
    end
    if phone ~= nil and p ~= phone then
        M.detach()
    end
    if rt < 0 then
        local ok, id = call("GRAPHICS::_ALLOCATE_RENDER_TARGET", "i32,i32,i32,b->i32", M.W, M.H, 28, false)
        if not ok or type(id) ~= "number" or id < 0 then
            return false
        end
        rt, phone, linked, drawn = id, p, false, 0
        local okw, was = call("HUD::_GET_ENTITY_RENDER_TARGET_ID", "h,i32->i32", p, 0)
        rt_was = if okw and type(was) == "number" then was else -1
    end
    return true
end

-- Draws a frame with `paint` into the phone's display; false when there is none to draw into.
function M.frame(me: string, paint: () -> ()): boolean
    if not M.ready() or not attach(me) then
        return false
    end
    call("HUD::SET_TEXT_RENDER_ID", "i32->", rt)
    local ok, err = pcall(paint)
    call("HUD::SET_TEXT_RENDER_ID", "i32->", 0)
    if not ok then
        log("phone screen: " .. tostring(err))
        return false
    end
    drawn += 1
    if not linked and drawn >= WARM then
        call("GRAPHICS::_UPDATE_RENDER_TARGET_ON_ENTITY", "h,i32,i32->i32", phone, 0, rt) -- vise-validate: ignore
        linked = true
    end
    return true
end

-- ---- drawing, in surface pixels (690 x 1206, y down) ----

local N = vise.native.call
local SPRITE = "GRAPHICS::_DRAW_SCRIPT_SPRITE_WITH_UV"
local SIG = "u64,u32,f32,f32,f32,f32,f32,i32,i32,i32,i32,f32,f32,f32,f32->"

local function sprite(p: Pic, x: number, y: number, w: number, h: number, c: Colour, a: number, u1: number,
    v1: number, u2: number, v2: number)
    N(SPRITE, SIG, p.key, p.hash, (x + w / 2) / M.W, (y + h / 2) / M.H, w / M.W, h / M.H, 0, c[1], c[2], c[3],
        math.floor(a * 255 + 0.5), u1, v1, u2, v2)
end

function M.rect(x: number, y: number, w: number, h: number, c: Colour, a: number?)
    sprite(pics.ober_px, x, y, w, h, c, a or 1, 0.25, 0.25, 0.75, 0.75)
end

function M.circle(cx: number, cy: number, r: number, c: Colour, a: number?)
    sprite(pics.ober_round, cx - r, cy - r, 2 * r, 2 * r, c, a or 1, 0, 0, 1, 1)
end

-- A box with round corners of radius r: the middle as three boxes, the corners as quarters of the disc.
function M.round_rect(x: number, y: number, w: number, h: number, r: number, c: Colour, a: number?)
    local al = a or 1
    r = math.min(r, w / 2, h / 2)
    if r < 1 then
        M.rect(x, y, w, h, c, al)
        return
    end
    M.rect(x + r, y, w - 2 * r, h, c, al)
    M.rect(x, y + r, r, h - 2 * r, c, al)
    M.rect(x + w - r, y + r, r, h - 2 * r, c, al)
    local d = pics.ober_round
    sprite(d, x, y, r, r, c, al, 0, 0, 0.5, 0.5)
    sprite(d, x + w - r, y, r, r, c, al, 0.5, 0, 1, 0.5)
    sprite(d, x, y + h - r, r, r, c, al, 0, 0.5, 0.5, 1)
    sprite(d, x + w - r, y + h - r, r, r, c, al, 0.5, 0.5, 1, 1)
end

-- Our own drawings (ui_build.py): x, y, width and height in the picture.
local UI = {
    streets = { 0, 0, 690, 450 }, route = { 0, 450, 690, 450 }, mark = { 700, 4, 96, 96 }, car = { 804, 4, 96, 96 },
    play = { 908, 4, 96, 96 }, stop = { 700, 108, 96, 96 }, case = { 804, 108, 96, 96 }, coins = { 908, 108, 96, 96 },
    cup = { 700, 212, 96, 96 }, pin = { 804, 212, 96, 96 }, halo = { 908, 212, 96, 96 },
    word = { 700, 330, 320, 130 },
} :: { [string]: { number } }

function M.drawing(name: string, x: number, y: number, w: number, h: number, c: Colour, a: number?)
    local p, b = pics.ober_ui, UI[name]
    if p ~= nil then
        sprite(p, x, y, w, h, c, a or 1, b[1] / p.w, b[2] / p.h, (b[1] + b[3]) / p.w, (b[2] + b[4]) / p.h)
    end
end

-- Parts of the mask picture (make_masks.py), half a pixel in: the ramp runs from clear to solid.
local MASKS = {
    ramp = { 0.5 / 512, 0.5 / 256, 255.5 / 512, 255.5 / 256 },
    corner = { 320.5 / 512, 0.5 / 256, 447.5 / 512, 127.5 / 256 },
}

-- A fade into `c`, solid at its left side.
function M.fade_left(x: number, y: number, w: number, h: number, c: Colour, a: number?)
    local p = pics.ober_masks
    if p ~= nil then
        local m = MASKS.ramp
        sprite(p, x, y, w, h, c, a or 1, m[3], m[2], m[1], m[4])
    end
end

-- Round corners for a picture's right side: what lies outside them painted over with `c`, the colour behind.
function M.round_right(x: number, y: number, w: number, h: number, r: number, c: Colour, a: number?)
    local p = pics.ober_masks
    if p == nil then
        return
    end
    local m = MASKS.corner
    sprite(p, x + w - r, y, r, r, c, a or 1, m[3], m[2], m[1], m[4])
    sprite(p, x + w - r, y + h - r, r, r, c, a or 1, m[3], m[4], m[1], m[2])
end

-- ---- the game's own UI pictures, by key (needs a VISE whose texture_set takes single pictures) ----

local KEEP = 2.0 -- seconds a picture is held after it was last drawn
local held: { [string]: number } = {}

-- Asks for a picture of the game; true once it can be drawn.
function M.game_ready(key: string): boolean
    local g = (vise :: any).gameui
    if g == nil or g.texture_set == nil then
        return false
    end
    local ok, there = pcall(g.texture_set, key)
    if ok and there ~= nil then
        held[key] = U.clock
    end
    return ok and there == true
end

-- The part u1, v1 to u2, v2 of a picture of the game (0 to 1; all of it when left out); false while there is none.
function M.game_image(key: string, x: number, y: number, w: number, h: number, c: Colour, a: number?, u1: number?,
    v1: number?, u2: number?, v2: number?): boolean
    if not M.game_ready(key) then
        return false
    end
    -- a picture's key is its group's handle too (a group of one)
    N("GRAPHICS::_DRAW_SPRITE_WITH_UV", "u64,u64,f32,f32,f32,f32,f32,i32,i32,i32,i32,f32,f32,f32,f32->", key, key,
        (x + w / 2) / M.W, (y + h / 2) / M.H, w / M.W, h / M.H, 0, c[1], c[2], c[3],
        math.floor((a or 1) * 255 + 0.5), u1 or 0, v1 or 0, u2 or 1, v2 or 1)
    return true
end

-- Pictures not drawn for a while go back to the game; all of them when `all`.
function M.game_release(all: boolean?)
    for key, at in held do
        if all or U.clock - at > KEEP then
            held[key] = nil
            pcall((vise :: any).gameui.texture_set_release, key)
        end
    end
end

-- The character codes of a UTF-8 text (forms of one to three bytes; others are left out). VISE's Luau has no utf8.
local function codes(s: string): { number }
    local out = {}
    local i, n = 1, #s
    while i <= n do
        local b = string.byte(s, i)
        if b < 0x80 then
            table.insert(out, b)
            i += 1
        elseif b >= 0xC2 and b <= 0xDF and i < n then
            table.insert(out, (b - 0xC0) * 64 + (string.byte(s, i + 1) - 0x80))
            i += 2
        elseif b >= 0xE0 and b <= 0xEF and i + 1 < n then
            table.insert(out, (b - 0xE0) * 4096 + (string.byte(s, i + 1) - 0x80) * 64 + (string.byte(s, i + 2) - 0x80))
            i += 3
        else
            i += if b >= 0xF0 then 4 else 1
        end
    end
    return out
end

-- Chinese, Japanese and Korean characters (Noto Sans), only the ones the screen's words hold in that language: the
-- language's faces, nil for the languages Inter covers.
local cjk: any = nil
function M.language(lang: string?)
    cjk = if lang ~= nil then (Cjk.languages :: any)[lang] else nil
    if cjk ~= nil and pics.ober_cjk == nil then
        load("media/ober_cjk.png", "ober_cjk", Cjk.width, Cjk.height)
        if pics.ober_cjk == nil then
            cjk = nil
        end
    end
end

local HEAVY = { semibold = true, bold = true } :: { [string]: boolean }
local function cjk_glyph(face: string, code: number): { number }?
    if cjk == nil then
        return nil
    end
    return (if HEAVY[face] then cjk.bold else cjk.regular)[code]
end

-- The width of a text in a face ("regular", "medium", "semibold", "bold"; "huge" has figures only) at `size` pixels.
function M.width(s: string, face: string, size: number): number
    local f = FACES[face]
    local w, last = 0, 0
    for _, code in codes(s) do
        local g = f.glyphs[code]
        if g ~= nil then
            w += g[7] + (f.kern[last * 65536 + code] or 0)
            last = code
        else
            local other = cjk_glyph(face, code)
            if other ~= nil then
                w += other[7] * f.px / Cjk.px
                last = 0
            end
        end
    end
    return w * size / f.px
end

-- Text with its top-left at x, y (`align` "right" or "center": x is that edge or the middle); its width.
function M.text(x: number, y: number, s: string, face: string, size: number, c: Colour, a: number?,
    align: string?): number
    local f = FACES[face]
    local p = pics.ober_glyphs
    local scale = size / f.px
    local w = M.width(s, face, size)
    local pen = if align == "right" then x - w elseif align == "center" then x - w / 2 else x
    local aw, ah = Glyphs.width, Glyphs.height
    local last = 0
    for _, code in codes(s) do
        local g = f.glyphs[code]
        if g ~= nil then
            pen += (f.kern[last * 65536 + code] or 0) * scale
            last = code
            if g[3] > 0 then
                sprite(p, pen + g[5] * scale, y + g[6] * scale, g[3] * scale, g[4] * scale, c, a or 1, g[1] / aw,
                    g[2] / ah, (g[1] + g[3]) / aw, (g[2] + g[4]) / ah)
            end
            pen += g[7] * scale
        else
            local other = cjk_glyph(face, code)
            if other ~= nil then
                -- its offsets count from the base line
                local k = size / Cjk.px
                sprite(pics.ober_cjk, pen + other[5] * k, y + f.ascent * scale + other[6] * k, other[3] * k, other[4] * k, c,
                    a or 1, other[1] / Cjk.width, other[2] / Cjk.height, (other[1] + other[3]) / Cjk.width,
                    (other[2] + other[4]) / Cjk.height)
                pen += other[7] * k
                last = 0
            end
        end
    end
    return w
end

local CAP = 0.727 -- the height of Inter's capitals, in parts of the size

-- Text whose capitals have their middle at `cy`.
function M.line(x: number, cy: number, s: string, face: string, size: number, c: Colour, a: number?,
    align: string?): number
    local f = FACES[face]
    return M.text(x, cy + size * CAP / 2 - f.ascent * size / f.px, s, face, size, c, a, align)
end

-- The size, `size` at most, at which a text is no wider than `room`.
function M.fit(s: string, face: string, size: number, room: number): number
    local w = M.width(s, face, size)
    return if w > room then size * room / w else size
end

return M
