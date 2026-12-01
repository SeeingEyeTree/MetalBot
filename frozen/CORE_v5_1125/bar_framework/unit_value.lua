-- bar_framework/unit_value.lua  (user 2026-11-23)
-- What a unit is worth in metal-equivalent, counting its metal, its energy AND its build power, from what it takes to make one per second.
--
-- The user's model: to make 1 Pounder (220 m, 2600 E, 3100 build time) per second you need 220 / 2.37 = 93 T1 mexes, 2600 / 25 = 104 winds and
-- 3100 / 200 = 15.5 nanos.  That is the whole cost.  But the mexes, winds and nanos cost metal, energy and build time too, so their prices are
-- solved together: with p = (p_mex, p_wind, p_nano) the price of one of each, a unit's price is
--     value(u) = (m_u / MEX_RATE) p_mex + (e_u / WIND_RATE) p_wind + (bt_u / NANO_BP) p_nano
-- and applied to the three themselves it must give their own prices back up to one factor:  A p = LAMBDA p  (A = the mex / wind / nano counts
-- each of them needs), so p is A's leading eigenvector (power iteration below).  LAMBDA (~75 s) is the eco's own replacement time: a mex + wind +
-- nano base in that mix rebuilds itself in LAMBDA seconds at best (it doubles in ~LAMBDA x ln 2 = 52 s at 100% use).
-- The prices per unit of resource follow: metal 1 (the scale), ENERGY_PER_METAL ~13.6 energy, BT_PER_METAL ~20.7 build time.  Values:
--     Grunt 163, Thug 326, Pounder 560, spy bot 1389, mex 177, wind 137, nano 721, moho 1915, fusion 8061      (old metal + E/70: 55 / 156 / 257 / 279)
-- Assumptions: Full Metal Plate's T1 mex (2.37 m/s) and a 25 e/s wind (map-dependent), T1 base only (at T2 a moho / fusion base makes energy
-- cheaper: ~21 E per metal by build time alone); a converter (70 E -> 1 m) caps energy's price from below, and 13.6 is above it.
-- First version (same day): metal + energy / 11.8 by build time only (M.Cost11).
--
-- Used for: spy_bomb / kidnap decisions and the death ledger's [DTH] values.  The rest of the framework's decisions still use metal + energy / 70
-- (thresholds tuned on it; switching them changes every bot's behaviour).
--
--   local UV = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/unit_value.lua")
--   UV.Value(defID or unitDef)          -> metal-equivalent (metal + energy / ENERGY_PER_METAL + buildTime / BT_PER_METAL)
--   UV.Capacity(defID or unitDef)       -> mexes, winds, nanos to make one per second (the user's counts)
--   UV.Cost(defID) = UV.Value(defID)    (alias)
local M = {}

M.MEX_RATE  = 2.37      -- m/s of a T1 mex (Full Metal Plate, knowledge/economy_numbers.md)
M.WIND_RATE = 25        -- e/s of a wind
M.NANO_BP   = 200       -- build power of a nano turret
M.BASE = { mex = "cormex", wind = "corwin", nano = "cornanotc" }
local FALLBACK = { mex = { 50, 500, 1870 }, wind = { 43, 175, 1680 }, nano = { 230, 3200, 5300 } }   -- metal, energy, build time (BAR 2026-09)

local function Def(def)
    if type(def) == "table" then return def end
    return def and UnitDefs and UnitDefs[def]
end
local function MEB(d) return d.metalCost or 0, d.energyCost or 0, d.buildTime or 0 end

-- solve the prices once (A p = LAMBDA p, power iteration)
local function Solve()
    local base = {}
    for k, name in pairs(M.BASE) do
        local d = UnitDefNames and UnitDefNames[name]
        if d then base[k] = { MEB(d) } else base[k] = FALLBACK[k] end
    end
    local order = { "mex", "wind", "nano" }
    local A = {}
    for i, k in ipairs(order) do
        local b = base[k]
        A[i] = { b[1] / M.MEX_RATE, b[2] / M.WIND_RATE, b[3] / M.NANO_BP }
    end
    local p, lam = { 1, 1, 1 }, 1
    for _ = 1, 200 do
        local q = {}
        for i = 1, 3 do q[i] = A[i][1] * p[1] + A[i][2] * p[2] + A[i][3] * p[3] end
        lam = q[1] / p[1]
        for i = 1, 3 do p[i] = q[i] / q[1] end
    end
    M.LAMBDA = lam
    -- price per unit of resource, scaled so metal = 1
    local pm, pe, pb = p[1] / M.MEX_RATE, p[2] / M.WIND_RATE, p[3] / M.NANO_BP
    M.ENERGY_PER_METAL = pm / pe
    M.BT_PER_METAL = pm / pb
end
Solve()

local cache = {}
function M.Value(def)
    if def == nil then return 0 end
    if type(def) ~= "table" and cache[def] then return cache[def] end
    local d = Def(def)
    if not d then return 0 end
    local m, e, bt = MEB(d)
    local v = m + e / M.ENERGY_PER_METAL + bt / M.BT_PER_METAL
    if type(def) ~= "table" then cache[def] = v end
    return v
end
M.Cost = M.Value

function M.Capacity(def)
    local d = Def(def)
    if not d then return 0, 0, 0 end
    local m, e, bt = MEB(d)
    return m / M.MEX_RATE, e / M.WIND_RATE, bt / M.NANO_BP
end

-- the first version: metal + energy / 11.8 (build time only: 0.0149 e/s vs 0.00126 m/s per point of build time)
function M.Cost11(def)
    local d = Def(def)
    if not d then return 0 end
    return (d.metalCost or 0) + (d.energyCost or 0) / (0.014880952381 / 0.00126063829787)
end

return M
