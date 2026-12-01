-- bar_framework/combat_strength.lua -- combat strength from unit stats (hp, dps by target domain, range, speed, projectile speed, aoe),
-- with coefficients fitted to engine fights in the combat arena (combat_arena.py -> combat_fit.py -> combat_strength_coef.lua).
-- Report only for now (2026-11-20): the bot's decisions still use metal value; death_ledger and the stats tracker log these next to it.
--
--   local CS = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/combat_strength.lua")
--   CS.Stats(defID)              -> { name, cost, hp, speed, air, static, range, range_g, range_a, dps_g, dps_a, para, aoe, vel, wtype, radius }
--   CS.Index(defID, "ground"|"air") -> strength per metal vs the reference enemy, 1.0 = the median armed mobile unit of the arena pool
--   CS.Worth(defID)              -> cost x max(ground, air index): a metal-like number (a median unit is worth its cost)
--   CS.WorthVs(defID, dom)       -> cost x that domain's index
--   CS.Army(list[, counts])      -> comp for Predict: list = { defID, ... }, counts = { [defID] = n } (either may be nil)
--   CS.Predict(compA, compB, level) -> y, sa, sb: y > 0 = A wins and keeps about y of its value (y < 0: B keeps -y); sa, sb = strengths
--                                    (Lanchester square law over effective dps and hp, with the range / closing term; level 1 = plain
--                                    FIGHT, 2 = kiting micro)
-- The formulas are combat_fit.py's (pair_d, side_vs, strengths, outcome); keep the two in step.
local M = {}

local K
do
    local ok, c = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/combat_strength_coef.lua")
    K = (ok and type(c) == "table") and c or {
        T_CAP = 30, NORM = 1, k_hit = 0, k_aoe = 0, k_para = 0, k_range1 = 0, k_range2 = 0, c_close1 = 1, c_close2 = 1, p = 2,
        REF_GROUND = { air = false, speed = 50, radius = 20, range = 400 }, REF_AIR = { air = true, speed = 200, radius = 20, range = 400 },
    }
end
M.K = K

local max, min, sqrt = math.max, math.min, math.sqrt
local VTOL_ARMOR = Game and Game.armorTypes and (Game.armorTypes.vtol or Game.armorTypes.VTOL)
local cache = {}

function M.Stats(defID)
    local s = cache[defID]
    if s ~= nil then return s or nil end
    local d = defID and UnitDefs[defID]
    if not d then cache[defID] = false; return nil end
    s = { name = d.name, cost = (d.metalCost or 0) + (d.energyCost or 0) / 70, hp = d.health or 0, speed = d.speed or 0,
          air = d.canFly and true or false, static = not (d.canMove and (d.speed or 0) > 0), radius = d.radius or 10,
          range = 0, range_g = 0, range_a = 0, dps_g = 0, dps_a = 0, para = 0, aoe = 0, vel = 0, wtype = "" }
    local best = 0
    for _, w in ipairs(d.weapons or {}) do
        local wd = w.weaponDef and WeaponDefs and WeaponDefs[w.weaponDef]
        if wd then
            local only = w.onlyTargets or {}
            local hitsAir, hitsGnd
            if only.vtol then hitsAir = true else
                hitsAir = not (only.surface or only.notair)
                hitsGnd = wd.canAttackGround ~= false
            end
            if wd.type == "AircraftBomb" or wd.type == "TorpedoLauncher" then hitsAir = false end
            local dm = wd.damages or {}
            local dg = dm.default or dm[0] or 0
            local da = (VTOL_ARMOR and dm[VTOL_ARMOR]) or dg
            local shots = (wd.salvoSize or 1) * (wd.projectiles or 1) / max(0.1, wd.reload or 1)
            local r = wd.range or 0
            if wd.paralyzer then s.para = s.para + dg * shots
            else
                if hitsGnd then s.dps_g = s.dps_g + dg * shots; s.range_g = max(s.range_g, r) end
                if hitsAir then s.dps_a = s.dps_a + da * shots; s.range_a = max(s.range_a, r) end
            end
            s.range = max(s.range, r)
            if dg * shots > best then
                best = dg * shots
                s.aoe, s.vel, s.wtype = wd.damageAreaOfEffect or 0, wd.projectilespeed or 0, wd.type or ""
            end
        end
    end
    cache[defID] = s
    return s
end

-- effective dps of one u against one e (combat_fit.pair_d); returns dps, the weapon range used
local function PairD(u, e)
    local air = e.air
    local base = (air and u.dps_a or u.dps_g) + K.k_para * (u.para or 0)
    if base <= 0 then return 0, 0 end
    local rng = (air and u.range_a or u.range_g)
    if not rng or rng == 0 then rng = u.range or 0 end
    local vel = (u.vel or 0) * 30
    local tof = 0
    if vel > 1 and u.wtype ~= "BeamLaser" and u.wtype ~= "LightningCannon" then tof = rng / vel end
    local disp = (e.speed or 0) * tof
    local size = (e.radius or 10) + (u.aoe or 0) / 2 + 8
    local hit = 1 / (1 + K.k_hit * disp / size)
    local aoe = 1 + K.k_aoe * min(1, (u.aoe or 0) / (4 * max(4, e.radius or 10)))
    return base * hit * aoe, rng
end
M.PairD = PairD

local function RefOf(dom) return dom == "air" and K.REF_AIR or K.REF_GROUND end

function M.Index(defID, dom)
    local s = M.Stats(defID)
    if not s or s.cost <= 0 then return 0 end
    local d = PairD(s, RefOf(dom))
    return sqrt(max(0, d * s.hp)) / max(1, s.cost) / (K.NORM or 1)
end

function M.WorthVs(defID, dom)
    local s = M.Stats(defID)
    return s and s.cost * M.Index(defID, dom) or 0
end

function M.Worth(defID)
    local s = M.Stats(defID)
    if not s then return 0 end
    return s.cost * max(M.Index(defID, "ground"), M.Index(defID, "air"))
end

-- CS.Army({ defID, defID, ... })  or  CS.Army(nil, { [defID] = count })
function M.Army(list, counts)
    counts = counts or {}
    if list then
        local c = {}
        for k, v in pairs(counts) do c[k] = v end
        for _, def in ipairs(list) do c[def] = (c[def] or 0) + 1 end
        counts = c
    end
    local comp = {}
    for def, n in pairs(counts) do
        local s = M.Stats(def)
        if s and n > 0 then comp[#comp + 1] = { s, n } end
    end
    return comp
end

local function SideVs(X, Y)
    local hpY = 0
    for _, p in ipairs(Y) do hpY = hpY + p[1].hp * p[2] end
    if hpY <= 0 then hpY = 1 end
    local dps, rw, hp, sp = 0, 0, 0, 0
    for _, pu in ipairs(X) do
        local u, nu = pu[1], pu[2]
        for _, pe in ipairs(Y) do
            local w = pe[1].hp * pe[2] / hpY
            local d, r = PairD(u, pe[1])
            dps, rw = dps + nu * w * d, rw + nu * w * d * r
        end
        hp = hp + u.hp * nu
        sp = sp + u.hp * nu * (u.static and 0 or (u.speed or 0))
    end
    return dps, hp, (dps > 0 and rw / dps or 0), sp / (hp > 0 and hp or 1)
end

function M.Strengths(A, B, level)
    local da, ha, ra, va = SideVs(A, B)
    local db, hb, rb, vb = SideVs(B, A)
    local kr = (level == 2) and K.k_range2 or K.k_range1
    local cc = (level == 2) and K.c_close2 or K.c_close1
    if ra > rb and da > 0 then
        local close = vb + cc * va
        local t = (close <= 1) and K.T_CAP or min(K.T_CAP, (ra - rb) / close)
        hb = max(hb * 0.02, hb - kr * da * t)
    elseif rb > ra and db > 0 then
        local close = va + cc * vb
        local t = (close <= 1) and K.T_CAP or min(K.T_CAP, (rb - ra) / close)
        ha = max(ha * 0.02, ha - kr * db * t)
    end
    return sqrt(max(0, da * ha)), sqrt(max(0, db * hb))
end

function M.Predict(A, B, level)
    local sa, sb = M.Strengths(A, B, level or 1)
    if sa <= 0 and sb <= 0 then return 0, sa, sb end
    local hi, lo = max(sa, sb), min(sa, sb)
    local r = lo / hi
    local s = (r < 1) and (1 - r ^ K.p) ^ (1 / K.p) or 0
    return (sa >= sb) and s or -s, sa, sb
end

return M
