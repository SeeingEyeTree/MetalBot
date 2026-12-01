-- bar_framework/line_transition/nano_cols/fronts.lua
-- The nano-column block (user 2026-10-30; LT.CFG.NANO_COLS): replaces the mex grids.  Geometry: nano_cols/layout.lua.
-- Part of line_transition (bar_framework/line_transition.lua installs it).  The functions take the transition's state table T;
-- what other modules need is exported on X (the shared internals table).
--
-- When the T1 air lab stands (where the first grid used to open) the block is laid out beyond the line's away edge: NC_NANO_COLS nano
-- columns with a building column on each side (B N B N B N B).  It is built by FRONTS that grow from the origin row up (+a) and down (-a):
--   nano front   (one per nano column and direction, a T1 air con)  the next nano row (3 nanos) by NC_NANO_PATTERN ("1010": every other row
--                in T1); at most NC_NANO_AHEAD block rows ahead of the building fronts beside it; in T2 it goes back and fills the rows it skipped
--   build front  (one per building column and direction, a T1 air con)  the next block: a mex block (5x3) or a wind block (6x4) by the
--                energy projection (NC_E_RATIO_T1); once T2 has started never wind -- an "energy gap" (left empty for fusions) where the T2
--                projection wants energy (NC_E_RATIO); a T2 air lab block when one is wanted (NC_T2_LAB_INCOME / _STEP / _MAX); at most
--                NC_BUILD_LEAD block rows ahead of the nano fronts beside it
--   retro front  (one per building column and direction, a T2 con)  T1 blocks behind the build front: mex -> 15 mohos; wind / gap -> an energy
--                block (NC_ENERGY_UNIT fusion 4x2 or afus 3x2) when energy is short, else 15 mohos; wind blocks first near the unit budget
-- Each block / nano row is one blueprint_placer session on the con (hand-off to nanos at NC_HANDOFF, winds reclaimed under a retrofit).
-- A front with no work frees its con; the broker gives it to the next front that has work (fronts are staffed inner columns first).
-- The fronts stop at the map edge and while the eco units (every unit but the army) are over NC_UNIT_FRAC of the unit cap.
-- Nanos (focus, parking to the army share, reclaim behind finished retrofits): nano_cols/nanos.lua.
-- Log rows "[NC] ...".  Options read (LT.CFG): NANO_COLS NC_* (see LT.CFG).

local LOG_NC = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/log.lua").On("NC")   -- [NC] rows are debug, off by default (2026-11-25; bar_framework/log.lua: METALBOT_LOG=NC / bot_testing --log NC turns them on)
local function LogNC(s) if LOG_NC then Spring.Echo(s) end end
local M = {}

function M.Install(X)
    local CB, Clock = X.CB, X.Clock
    local ROLES = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/roles.lua")
    local UQ = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/unit_query.lua")
    local LAYOUT = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/line_transition/nano_cols/layout.lua")
    local LU = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/lab_util.lua")
    local LINE_BOX = X.LINE_BOX
    local OrderT2Spread, T2Shortfall, FreeT2, ConHold, LiftAirConCap = X.OrderT2Spread, X.T2Shortfall, X.FreeT2, X.ConHold, X.LiftAirConCap
    local NcNanos, NcNanoFinished, NcNanoDestroyed = X.NcNanos, X.NcNanoFinished, X.NcNanoDestroyed     -- nano_cols/nanos

    local KIND_RANK = { nano = 1, build = 2, retro = 3 }
    local RedoReady                     -- (defined with Startable)
    local LaterPick                     -- (NC_PLAN: defined with StartBuild)
    -- projections only (Full Metal Plate: every extractor sits on 4 squares of 592.5 metal; knowledge/economy_numbers.md)
    local M_MEX, M_MOHO = 15 * 2.37, 15 * 9.48

    local function Def(role) return UnitDefNames[ROLES.Get(role)] end
    local function WindE()
        local ud = Def("wind")
        local cap = ud and ud.windGenerator or 25
        local lo, hi = (Game and Game.windMin) or 0, (Game and Game.windMax) or cap
        return math.min(cap, (lo + hi) / 2)
    end
    local function EnergyBlockE(T)
        local unit = T.CFG.NC_ENERGY_UNIT
        local ud = Def(unit)
        return (ud and ud.energyMake or 0) * (LAYOUT.UNITS[unit] or 0)
    end

    local function BlockKey(j, r) return j .. ":" .. r end
    local function Block(nc, j, r) return nc.blocks[BlockKey(j, r)] end
    local function RowOfStep(f) return f.dir > 0 and f.step or -(f.step + 1) end   -- block row (build / retro) or nano row (nano)

    -- ── projections ────────────────────────────────────────────────────────────────────────────────────

    local function Income(res) return res.metalIncomeS or res.metalIncome or 0, res.energyIncomeS or res.energyIncome or 0 end
    local function EBank(res) return (res.energyStorage or 0) > 0 and res.energy / res.energyStorage or 0.5 end

    -- T1: is energy the resource to add next?  (income + the blocks being built) against NC_E_RATIO_T1 x metal
    local function NeedEnergyT1(T, nc, res)
        local mi, ei = Income(res)
        local b = EBank(res)
        if b < 0.10 then return true elseif b > 0.90 then return false end
        return ei + nc.run.wind * (nc.L.windN or 24) * WindE() < T.CFG.NC_E_RATIO_T1 * (mi + nc.run.mex * M_MEX)
    end

    -- T2, a new block: leave an energy gap?  The FUTURE income counts every T1 mex block as mohos, every wind block and gap as an energy block.
    local function NeedEnergyFuture(T, nc, res)
        local mi, ei = Income(res)
        local eb = EnergyBlockE(T)
        local c = nc.count
        local mfut = mi + c.mexT1 * (M_MOHO - M_MEX) + nc.run.mex * M_MOHO + M_MOHO
        local efut = ei + (c.gap + c.windT1) * eb - c.windT1 * 24 * WindE() + nc.run.energy * eb
        return efut < T.CFG.NC_E_RATIO * mfut
    end

    -- T2, a retrofit: is energy short now (income + retrofits running against NC_E_RATIO x metal)?
    local function NeedEnergyNow(T, nc, res)
        local mi, ei = Income(res)
        local b = EBank(res)
        if b < 0.10 then return true elseif b > 0.90 then return false end
        local eb = EnergyBlockE(T)
        return ei + nc.run.energy * eb - nc.run.windOut * (nc.L.windN or 24) * WindE() < T.CFG.NC_E_RATIO * (mi + nc.run.moho * (M_MOHO - M_MEX))
    end

    local function Budget(T)
        local cap = (Spring.GetTeamMaxUnits and Spring.GetTeamMaxUnits(T.teamID)) or (Game and Game.maxUnits) or 3000
        return T.CFG.NC_UNIT_FRAC * cap
    end

    -- T2 air lab blocks wanted: the first at NC_T2_LAB_INCOME metal income or once the eco units fill NC_T2_LAB_CAP_FRAC of the unit budget
    -- (T1 mexes pay back in ~20 s, a moho in ~90 s: T1 first while there is room), then one more per NC_T2_LAB_STEP of income
    -- The count is in LABS (a lab block holds 2, layout SPEC.lab; user 2026-10-31).  NC_T2_LAB_AIR_EXTRA: while WG.MetalBot.raidAir.active (enemy
    -- air-to-ground units near a raid group, click_army AirPressure) that many more, and the first from NC_T2_LAB_AIR_INCOME_FRAC of the income;
    -- NC_T2_LAB_FLOAT_S: one more while the metal bank holds more than that many seconds of income (a planned lab is never taken back).
    -- NC_T2_LAB_NEED (2026-11-22, KPF 27; user: "it should be based on utilization ... remove the max"): the first T2 air lab at NC_T2_LAB_INCOME
    -- (or the unit budget filled to NC_T2_LAB_CAP_FRAC), then one more only when EVERY finished block lab runs at >= NC_T2_LAB_UTIL of its
    -- possible output (bar_framework/lab_util.lua: lab + assisting BP vs the unit's build time / 2.5 s, averaged over ~60 s, each lab sampled
    -- for at least NC_T2_LAB_UTIL_AGE_S).  A lab rolls out one unit at a time, so a second lab adds output only once the first is busy and fed;
    -- more air need means more fighters out of the labs we have, not more labs.  One lab at a time (a planned lab must stand first); no cap.
    -- (Game 2026-11-22 under the old rule: 459 of enemy air turned on +2 labs and 3 went up at 9:00-10:30 on ~600 m/s; each made a few units.)
    local function LabsWantedBase(T, nc, res)
        local K = T.CFG
        local mi = Income(res)
        if K.NC_T2_LAB_NEED then
            local byCap = nc.ecoUnits >= (K.NC_T2_LAB_CAP_FRAC or 2) * Budget(T)
            if nc.labsPlanned == 0 then return (mi >= K.NC_T2_LAB_INCOME or byCap) and 1 or 0 end
            if (nc.labsDone or 0) < nc.labsPlanned then return nc.labsPlanned end        -- the last planned lab is not up yet
            local frame, n = T.frame or 0, 0
            for id in pairs(nc.labIDs or {}) do
                -- the lab held for T2 cons (NC_CON_LAB) does not count: it makes cons, not fighters (air_demand stress 2026-11-22: the block's only
                -- lab was the con lab, made no fighter for 6 min under forced air demand, and its low use kept the gate shut)
                if Spring.GetUnitDefID(id) and not (nc.conLabHeld and id == nc.conLab) then
                    n = n + 1
                    local u = nc.lu and nc.lu.Util(id)
                    if not u or nc.lu.Age(id, frame) < (K.NC_T2_LAB_UTIL_AGE_S or 60) * 30 or u < (K.NC_T2_LAB_UTIL or 0.5) then
                        return nc.labsPlanned
                    end
                end
            end
            if n == 0 then
                -- no lab free for fighters: one more only while the labs are short of fighters (lab_rules publishes mb.fighters)
                local fw = T.WG and T.WG.MetalBot and T.WG.MetalBot.fighters
                if fw and frame - (fw.frame or -1e9) <= 300 and (fw.have or 0) < (fw.want or 0) then return nc.labsPlanned + 1 end
                return nc.labsPlanned
            end
            return nc.labsPlanned + 1
        end
        local ra = T.WG and T.WG.MetalBot and T.WG.MetalBot.raidAir
        local air = (K.NC_T2_LAB_AIR_EXTRA or 0) > 0 and ra ~= nil and ra.active == true
        local first = K.NC_T2_LAB_INCOME * (air and (K.NC_T2_LAB_AIR_INCOME_FRAC or 1) or 1)
        local byCap = nc.ecoUnits >= (K.NC_T2_LAB_CAP_FRAC or 2) * Budget(T)
        if mi < first and not byCap then return 0 end
        local n = 1 + math.floor(math.max(0, mi - first) / K.NC_T2_LAB_STEP)
        if air then n = n + K.NC_T2_LAB_AIR_EXTRA end
        if (K.NC_T2_LAB_FLOAT_S or 0) > 0 and (res.metal or 0) > K.NC_T2_LAB_FLOAT_S * math.max(1, mi) then n = n + 1 end
        return math.min(K.NC_T2_LABS_MAX, n)
    end
    -- NC_AIR_PREP (2026-11-26, CORE_T1G_AIR): while the stance prepares an air all-in, at least the labs the target air build power needs
    -- (X.NcAirPrepState), PARALLEL more than have finished at a time, at most MAX_LABS
    local function LabsWanted(T, nc, res)
        local n = LabsWantedBase(T, nc, res)
        local AP = T.CFG.NC_AIR_PREP
        if AP and X.NcAirPrep(T) then
            local st = X.NcAirPrepState(T, nc, res)
            -- the labs standing + one per LAB_BP the air build power is short of its target (eco_sim 2026-11-26: a block lab gets ~1-1.5k BP
            -- with its fed nanos, not the 4.4k first assumed), PARALLEL at a time
            local short = math.max(0, st.target - st.bp)
            local want = math.min(AP.MAX_LABS or 12, st.labs + math.ceil(short / math.max(1, AP.LAB_BP or 1500)))
            want = math.min(want, (nc.labsDone or 0) + (AP.PARALLEL or 2))
            if want > n then n = want end
        end
        return n
    end
    local function BudgetOK(T, nc, n) return nc.ecoUnits + nc.added + n <= Budget(T) end

    -- ── gates ──────────────────────────────────────────────────────────────────────────────────────────

    local function FrontAt(nc, kind, col, dir) return nc.fk[kind .. ":" .. col .. ":" .. dir] end

    -- block rows the nano fronts beside building column j have reached (the furthest of them; math.huge when one is finished)
    local function NanoReach(nc, j, dir)
        local best
        for _, i in ipairs({ j - 1, j }) do
            local f = FrontAt(nc, "nano", i, dir)
            if f then
                local v = f.done and math.huge or math.floor(f.step / 4)
                best = math.max(best or v, v)
            end
        end
        return best or math.huge
    end

    -- blocks started by the build fronts beside nano column i
    local function BuildReach(nc, i, dir)
        local best
        for _, j in ipairs({ i, i + 1 }) do
            local f = FrontAt(nc, "build", j, dir)
            if f then
                local v = f.done and math.huge or f.step
                best = math.max(best or v, v)
            end
        end
        return best or math.huge
    end

    -- ── what a front can do next ───────────────────────────────────────────────────────────────────────

    local function PatternOn(T, q)
        local p = T.CFG.NC_NANO_PATTERN or "1"
        local k = (q % #p) + 1
        return p:sub(k, k) ~= "0"
    end

    -- a nano front's next forward row (skipping the pattern's empty rows, which are remembered for the T2 fill); nil = none now
    local function NanoForward(T, nc, f)
        local K = T.CFG
        for _ = 1, 8 do
            if f.done then return nil end
            local q = RowOfStep(f)
            if not nc.L.RowOK(nc.L.RowOfNano(q)) then
                f.done = true
                LogNC(string.format("[NC] %s nano front %d%s reached the map edge (%d rows)", Clock(T.frame), f.col, f.dir > 0 and "+" or "-", f.step))
                return nil
            end
            local ahead = K.NC_NANO_AHEAD
            if ahead and math.floor(f.step / 4) > BuildReach(nc, f.col, f.dir) + ahead then return nil end
            local ferried = nc.ferryRows[f.col .. ":" .. q]       -- a ferried line nano stands there (nano_cols/ferry.lua frees the row later)
                            or (nc.radarRows and nc.radarRows[f.col .. ":" .. q])     -- NC_RADAR: the block's radar stands in this row (kept for good)
            if PatternOn(T, q) and not ferried then return q end
            if not ferried then f.skipped[#f.skipped + 1] = q end
            f.step = f.step + 1
        end
        return nil
    end

    local function NanoFill(T, nc, f)
        -- T2 fill; or, while the metal sink is short of nanos to fly (nc.nurseryRowsWant, sink_lift.lua SINK_NURSERY = "rows"), already in T1
        if not (T.CFG.NC_FILL and (nc.t2 or (nc.nurseryRowsWant or 0) > 0)) then return nil end
        return f.skipped[1]
    end

    -- NC_CHAIN (2026-11-29, package B; user: "chain nanos -- new nanos in reach of existing ones"): may nano row q of front f start now?  Yes when
    -- a standing nano reaches one of its spots (it helps from the first second: nanos.lua ChainHelp), or the block has no nano at all (the
    -- first row starts somewhere), or the front has waited MAX_WAIT_S.  Cached per front and second.
    local function ChainOK(T, nc, f, q)
        local CH = T.CFG.NC_CHAIN
        if not CH or CH.WAIT == false then return true end
        local frame = T.frame or 0
        local key = q .. ":" .. math.floor(frame / 30)
        if f.chainKey == key then return f.chainOK end
        local ok = false
        local standing = nc.nanoN > 0 or (nc.leap and nc.leap.pool and next(nc.leap.pool) ~= nil)
        if not standing then ok = true
        else
            for _, it in ipairs(nc.L.NanoItems(f.col, q)) do
                if #X.NcStripNanos(T, nc, it.x, it.z) > 0 then ok = true; break end
            end
        end
        if ok then f.chainWait = nil
        else
            f.chainWait = f.chainWait or frame
            if frame - f.chainWait >= (CH.MAX_WAIT_S or 90) * 30 then
                ok = true
                LogNC(string.format("[NC] %s chain: nano %d%s row %d waited %ds with no nano in reach -- built alone", Clock(frame), f.col, f.dir > 0 and "+" or "-", q, math.floor((frame - f.chainWait) / 30)))
                f.chainWait = nil
            end
        end
        f.chainKey, f.chainOK = key, ok
        return ok
    end

    -- the order of a session's items.  NC_CHAIN: nearest a standing nano first (the first frame is in reach of help, each finished nano then
    -- reaches the next).  NC_GROUND, a ground con: the STEP-BACK order (user 2026-11-29, his images): the con stands inside the column at the
    -- front's open end and builds every item in reach except what is behind it (toward the open end), then steps one row back -- the items deepest
    -- in the block (furthest from the open end, f.dir) first, so nothing it builds stands between it and the way out.
    -- (more standing nanos in reach first -- the help it gets -- then the nearest)
    local function NanoHelpKey(T, nc, x, z)
        local best, n = nil, 0
        for _, nid in ipairs(X.NcStripNanos(T, nc, x, z)) do
            local nx, _, nz = Spring.GetUnitPosition(nid)
            if nx then n = n + 1; local d = (nx - x) ^ 2 + (nz - z) ^ 2; if not best or d < best then best = d end end
        end
        return -n * 1e8 + (best or 9e7)
    end
    -- NC_CHAIN.PARK_GATE: no new nano row (forward or fill) while more than this share of the block's nanos is parked -- parked nanos are build
    -- power the army share does not let work, so one more is metal that solves nothing (user 2026-11-27).  Chained nanos finish in ~8 s, not
    -- ~30-95: without the gate the block finished twice the nanos and the army's spend at 8-10 min fell 204 -> 112 m/s (eco_sim b4_10).
    function X.NcParkGate(T, nc)
        local CH = T.CFG.NC_CHAIN
        if not (CH and CH.PARK_GATE) or nc.nanoN < (CH.PARK_GATE_MIN or 6) then return false end
        local res = T.lastRes
        if res then                      -- (metal floats: the build power is short after all -- the gate is open)
            local inc = math.max(1, res.metalIncomeS or res.metalIncome or 1)
            if (res.metal or 0) > (CH.FLOAT_S or T.CFG.NC_PARK_FLOAT_S or 20) * inc then return false end
        end
        local parked = 0
        for _ in pairs(nc.parked) do parked = parked + 1 end
        return parked > CH.PARK_GATE * nc.nanoN
    end
    local function OrderItems(T, nc, f, items, ground, chain)
        if not (ground or chain) or #items < 2 then return items end
        local keyed = {}
        for k, it in ipairs(items) do
            keyed[k] = { it = it, k = k, depth = ground and (f.dir * it.a) or 0, d = chain and NanoHelpKey(T, nc, it.x, it.z) or 0 }
        end
        table.sort(keyed, function(a, b)
            if a.depth ~= b.depth then return a.depth < b.depth end
            if a.d ~= b.d then return a.d < b.d end
            return a.k < b.k
        end)
        local out = {}
        for k, e in ipairs(keyed) do out[k] = e.it end
        return out
    end

    local function BuildForward(T, nc, f)
        if f.done then return nil end
        local r = RowOfStep(f)
        if not nc.L.RowOK(r) then
            f.done = true
            LogNC(string.format("[NC] %s build front %d%s reached the map edge (%d blocks)", Clock(T.frame), f.col, f.dir > 0 and "+" or "-", f.step))
            return nil
        end
        local reach = X.NcLeapReach and X.NcLeapReach(T, nc, f)            -- NC_LEAP (nano_cols/crews.lua): the front's crew paces it
        if reach == nil then reach = NanoReach(nc, f.col, f.dir) end
        if f.step > reach + T.CFG.NC_BUILD_LEAD then return nil end
        return r
    end

    -- retrofit candidates of a retro front: T1 blocks on its column and side
    local function RetroCandidates(nc, f)
        local out = {}
        for _, b in pairs(nc.blocks) do
            if b.j == f.col and b.state == "t1done" and b.kind ~= "lab" and b.kind ~= "airlab" and b.kind ~= "nursery" and b.kind ~= "estor" and ((f.dir > 0) == (b.r >= 0)) then out[#out + 1] = b end
        end
        return out
    end

    -- a recovered block waits for nanos in reach of it (the T1 air lab block and a first-time redo do not)
    RedoReady = function(T, nc, b)
        if not b.recovered or b.kind == "mex" then return true end      -- a mex (50 metal, ~20 s payback) is rebuilt at once: after a wipe metal is what is short
        local cx, cz = nc.L.BlockCenter(b.j, b.r)
        return #(T.BP.NanosInRange(cx, cz) or {}) >= (T.CFG.NC_RECOVER_NANOS or 0)
    end

    -- does the front have work for one more con now?
    local function Startable(T, nc, f)
        local cap = (f.kind == "retro" and T.CFG.NC_RETRO_CONS_PER_FRONT or T.CFG.NC_CONS_PER_FRONT)
        if f.kind ~= "retro" and #f.redo > 0 then cap = math.max(cap, T.CFG.NC_REDO_CONS_PER_FRONT or 0) end   -- rebuilding after losses: more cons
        local crews = X.NcLeapCrews and X.NcLeapCrews(nc)                -- NC_LEAP: no nano rows, one con a front, crews pace the fronts
        if crews and f.kind == "nano" then return false end
        if crews and f.kind == "build" then
            local v = X.NcLeapStartable(T, nc, f)
            if v ~= nil then return v end
        end
        if f.active >= cap then return false end
        if f.kind == "nano" then
            if #f.redo > 0 then return true end
            if not BudgetOK(T, nc, 3) then return false end
            if X.NcParkGate(T, nc) then return false end
            local q = NanoForward(T, nc, f)
            if q ~= nil and ChainOK(T, nc, f, q) then return true end
            return NanoFill(T, nc, f) ~= nil
        elseif f.kind == "build" then
            if #f.redo > 0 and RedoReady(T, nc, f.redo[1]) then return true end
            if f.later and #f.later > 0 and LaterPick(T, nc, f, nc.plan) then return true end
            -- NC_BUILD_EARLY_MAX: while the block has few nanos only this many block sessions run at once, so the nano fronts keep most cons
            local early = T.CFG.NC_BUILD_AFTER_NANOS and nc.nanoN < (T.CFG.NC_BUILD_EARLY_NANOS or 12) and not crews
            if early then
                local act = 0
                for _, g in ipairs(nc.fronts) do if g.kind == "build" then act = act + g.active end end
                if act >= (T.CFG.NC_BUILD_EARLY_MAX or 3) then return false end
            end
            if not BudgetOK(T, nc, 24) then return false end
            return BuildForward(T, nc, f) ~= nil
        else
            if not nc.t2 then return false end
            if T.CFG.NC_RETRO_NANOS and nc.nanoN < T.CFG.NC_RETRO_NANOS and X.NcPendingRows(nc) > 0 then return true end
            return #RetroCandidates(nc, f) > 0
        end
    end

    local function Want(T, kind)
        local nc = T.nc
        if not nc or nc.off then return 0 end
        local n = 0
        for _, f in ipairs(nc.fronts) do
            if f.kind == kind and Startable(T, nc, f) then n = n + 1 end
        end
        return n
    end

    -- ── sessions ───────────────────────────────────────────────────────────────────────────────────────

    local function NewSession(T, conID, items, ax, az, clearWinds)
        local layout = {}
        for _, it in ipairs(items) do
            layout[#layout + 1] = { n = ROLES.Get(it.role), x = it.x - ax, z = it.z - az, f = 0 }
        end
        local st = T.BP.New({ layout = layout }, conID, ax, az, 0, {})
        for _, it in ipairs(st.queue) do
            it.strictFrame = true                                        -- items 48 apart: a neighbour's frame must not pass for ours
            -- already standing (a block recovered by nano_cols/recovery.lua rebuilds only its holes)
            for _, uid in ipairs(Spring.GetUnitsInCylinder(it.wx, it.wz, 12) or {}) do
                if Spring.GetUnitDefID(uid) == it.defID and not Spring.GetUnitIsBeingBuilt(uid) then
                    it.built, it.status, it.frameID = true, "built", uid
                    break
                end
            end
        end
        st.handoffProgress = T.CFG.NC_HANDOFF
        st.interruptMinNanos = 0
        -- the hand-off needs a few standing nanos on the state; ours stand in the nano columns, outside the placer's own +-240 box
        st.nanoUnitIDs = T.BP.NanosInRange(ax, az) or {}
        if clearWinds then
            st.clearBlockers = true
            st.clearOnlyDefIDs = {}
            for _, role in ipairs({ "wind", "mex" }) do
                local ud = Def(role)
                if ud then st.clearOnlyDefIDs[ud.id] = true end
            end
        end
        return st
    end

    local function Echo(T, fmt, ...) LogNC(string.format("[NC] %s " .. fmt, Clock(T.frame), ...)) end
    local function FrontName(f) return string.format("%s %d%s", f.kind, f.col, f.dir > 0 and "+" or "-") end

    -- NC_LAB_FEED (2026-11-22, KPF 27; user: "Instead of adding labs when more air is needed add nanos around the lab ... increase the fill in the
    -- N cols around the air lab blocks"): the block labs that are building something.  util = lab_util's 60 s average (nil before a sample).
    -- Only while more fighters are really wanted: the labs are short of fighters (mb.fighters, lab_rules) AND enemy air is known (intel.airValue,
    -- or enemy air near a raid group).  eco_sim 2026-11-22, 4 seeds: feeding all the time cost ~10% income at 16-20 min (20:00 4564 vs 5238 off).
    -- NC_AIR_PREP (2026-11-26, CORE_T1G_AIR, user: "use the nano cols to build air labs for more bp and scale energy"): active while the current
    -- stance's plan has air_prep (the machine's prep / air nodes are game-state edges, not times).  While it is on, the block wants the T2 air
    -- labs the target air build power needs (LabsWanted), feeds them (NcAirDemand true: NC_LAB_FEED fills and never parks their nanos), and
    -- the energy target is at least E_RATIO (plan.lua).  X.NcAirPrepState publishes WG.MetalBot.airPrep for the machine's signals.
    --   NC_AIR_PREP = { SPEND_FRAC = 0.7, LAB_BP = 1500, E_RATIO = 40, MAX_LABS = 12, PARALLEL = 2, UNITS = { name = share }, E_PER_M = 13.6, BT_PER_M = 20.7 }
    function X.NcAirPrep(T)
        local ST = T.WG and T.WG.Strategy
        local cur = ST and ST.current
        return (cur and cur.plan and cur.plan.air_prep) and true or false
    end
    local compCache
    local function AirComp(AP)
        if compCache then return compCache end
        local eM, btM = AP.E_PER_M or 13.6, AP.BT_PER_M or 20.7
        local meq, bt, e = 0, 0, 0
        for name, share in pairs(AP.UNITS or {}) do
            local ud = UnitDefNames and UnitDefNames[name]
            if ud and (ud.buildTime or 0) > 0 then
                -- per unit of build time: share of the comp's build time goes to this unit (shares are of spend; close enough for a gate)
                local m, en, b = ud.metalCost or 0, ud.energyCost or 0, ud.buildTime
                meq, bt, e = meq + share * (m + en / eM + b / btM), bt + share * b, e + share * en
            end
        end
        compCache = { meqPerBT = bt > 0 and meq / bt or 0.1, ePerBT = bt > 0 and e / bt or 0.5, eM = eM }
        return compCache
    end
    function X.NcAirPrepState(T, nc, res)
        local AP = T.CFG.NC_AIR_PREP
        local frame = T.frame or 0
        if nc.airPrepState and frame - nc.airPrepState.frame < 30 then return nc.airPrepState end
        local comp = AirComp(AP)
        local mi = Income(res)
        local ei = res.energyIncomeS or res.energyIncome or 0
        local incMeq = mi + ei / comp.eM
        -- the build power that can make T2 air: every finished lab of ours that can build a comp unit (the block's and the spine's T2 air
        -- plants) + the static builders (nanos) within R of one, each once.  Engine-side queries only: GetTeamUnitsByDefs, GetUnitsInCylinder.
        if not comp.labDefs then
            comp.labDefs, comp.unitIDs = {}, {}
            for name in pairs(AP.UNITS or {}) do local ud = UnitDefNames and UnitDefNames[name]; if ud then comp.unitIDs[ud.id] = true end end
            for id, d in pairs(UnitDefs) do
                if d.isFactory then
                    for _, o in ipairs(d.buildOptions or {}) do if comp.unitIDs[o] then comp.labDefs[#comp.labDefs + 1] = id; break end end
                end
            end
        end
        local bp, labs = 0, 0
        local R = (T.CFG.NC_LAB_FEED and T.CFG.NC_LAB_FEED.R) or 400
        local used = {}
        for _, id in ipairs(Spring.GetTeamUnitsByDefs(T.teamID, comp.labDefs) or {}) do
            local d = Spring.GetUnitDefID(id)
            local _, _, _, _, bprog = Spring.GetUnitHealth(id)
            local x, _, z = Spring.GetUnitPosition(id)
            if d and x and (bprog or 1) >= 1 then
                labs = labs + 1
                bp = bp + ((UnitDefs[d] and UnitDefs[d].buildSpeed) or 0)
                for _, nid in ipairs(Spring.GetUnitsInCylinder(x, z, R, T.teamID) or {}) do
                    if not used[nid] and nid ~= id then
                        local nd = UnitDefs[Spring.GetUnitDefID(nid) or -1]
                        if nd and nd.isBuilder and not nd.isFactory and (nd.speed or 0) == 0 and (nd.buildSpeed or 0) > 0 then
                            local _, _, _, _, np = Spring.GetUnitHealth(nid)
                            if (np or 1) >= 1 then used[nid] = true; bp = bp + nd.buildSpeed end
                        end
                    end
                end
            end
        end
        local target = (AP.SPEND_FRAC or 0.7) * incMeq / math.max(1e-6, comp.meqPerBT)
        local st = { frame = frame, bp = bp, labs = labs, target = target, incMeq = incMeq,
                     spend_frac = incMeq > 0 and bp * comp.meqPerBT / incMeq or 0,
                     e_cover = bp > 0 and ei / (bp * comp.ePerBT) or 0 }
        nc.airPrepState = st
        local mb = T.WG and T.WG.MetalBot
        if mb then mb.airPrep = st end
        return st
    end
    function X.NcAirDemand(T)
        if T.CFG.NC_AIR_PREP and X.NcAirPrep(T) then return true end    -- NC_AIR_PREP: the air labs are fed while the all-in is prepared
        local mb = T.WG and T.WG.MetalBot
        if not mb then return false end
        local fw = mb.fighters
        local short = fw ~= nil and (fw.have or 0) < (fw.want or 0)
        local air = ((mb.intel and mb.intel.airValue) or 0) > 0 or (mb.raidAir ~= nil and mb.raidAir.active == true)
        return short and air
    end
    function X.NcBusyLabs(T, nc)
        local out = {}
        if not X.NcAirDemand(T) then return out end
        for id, lab in pairs(nc.labIDs or {}) do
            if Spring.GetUnitDefID(id) and Spring.GetUnitIsBuilding(id) then
                out[#out + 1] = { id = id, x = lab.x, z = lab.z, util = nc.lu and nc.lu.Util(id) }
            end
        end
        return out
    end
    -- a skipped (pattern "0") row of this nano front within R of a busy block lab that is under UTIL: filled first, also in T1
    local function LabFill(T, nc, f)
        local LF = T.CFG.NC_LAB_FEED
        if not LF or #f.skipped == 0 or not X.NcAirDemand(T) then return nil end
        local labs = X.NcBusyLabs(T, nc)
        -- lab blocks planned or being built count as unfed labs too: the nanos stand when the lab is finished (game 2026-11-22: the fill
        -- waited for a busy lab and started 1.5 min after it was working, fed 0.08-0.16)
        for _, b in pairs(nc.blocks) do
            if b.kind == "lab" and b.state ~= "final" then
                local x, z = nc.L.World(nc.L.RowA(b.r), nc.L.BC0(b.j) + LAYOUT.BW / 2)
                local standing = false
                for _, lab in pairs(nc.labIDs or {}) do if (lab.x - x) ^ 2 + (lab.z - z) ^ 2 < 300 ^ 2 then standing = true; break end end
                if not standing then labs[#labs + 1] = { x = x, z = z, util = 0 } end
            end
        end
        if #labs == 0 then return nil end
        local R2 = (LF.R or 400) ^ 2
        for k, q in ipairs(f.skipped) do
            local it = nc.L.NanoItems(f.col, q)[2]
            for _, lab in ipairs(labs) do
                if (lab.util or 0) < (LF.UTIL or 0.9) and (it.x - lab.x) ^ 2 + (it.z - lab.z) ^ 2 <= R2 then return q, k end
            end
        end
        return nil
    end

    local function StartNano(T, nc, f, conID)
        local q, fill = table.remove(f.redo, 1), false          -- a row whose builder died first, then the next forward row, then a T2 fill
        if not q and BudgetOK(T, nc, 3) then                   -- NC_LAB_FEED: a skipped row beside a busy, under-fed lab first
            local lq, lk = LabFill(T, nc, f)
            if lq then
                q, fill = lq, true
                table.remove(f.skipped, lk)
                Echo(T, "%s: nano row %d filled to feed a T2 air lab", FrontName(f), q)
            end
        end
        if not q and BudgetOK(T, nc, 3) and not X.NcParkGate(T, nc) then
            q = NanoForward(T, nc, f)
            if q and not ChainOK(T, nc, f, q) then q = nil end          -- NC_CHAIN: no standing nano reaches the row yet (a fill row may go)
            if q then f.step = f.step + 1 end
            if not q then
                q = NanoFill(T, nc, f)
                if q then table.remove(f.skipped, 1); fill = true end
            end
        end
        if not q then return false end
        local items = nc.L.NanoItems(f.col, q)
        local ax, az = items[2].x, items[2].z
        items = OrderItems(T, nc, f, items, false, T.CFG.NC_CHAIN)
        local st = NewSession(T, conID, items, ax, az)
        st.nc = { front = f, kind = "nano", q = q, fill = fill }
        if T.CFG.NC_CHAIN and T.CFG.NC_CHAIN.HANDOFF then st.handoffProgress = T.CFG.NC_CHAIN.HANDOFF end
        X.NcMeasureNanoRow(T, nc, items)
        if LOG_NC then
            local o = {}
            for _, it in ipairs(items) do o[#o + 1] = string.format("(%d,%d):%d", it.x, it.z, #(T.BP.NanosInRange(it.x, it.z) or {})) end
            Echo(T, "%s: con %d builds nano row %d%s: %s", FrontName(f), conID, q, fill and " (fill)" or "", table.concat(o, " "))
        end
        if fill then nc.fillRows = nc.fillRows or {}; nc.fillRows[f.col .. ":" .. q] = true end      -- a fill row: extra density the sink's lift may take
        nc.rows[f.col .. ":" .. q] = "run"
        nc.added = nc.added + 3
        return st
    end

    -- NC_LAB_SPACING: T2 air labs are spread over the block (raid answers come from all of them): none within that many block rows in this or
    -- a neighbouring building column
    local function LabSpaced(T, nc, j, r)
        local sp = T.CFG.NC_LAB_SPACING or 0
        for _, b in pairs(nc.blocks) do
            if b.kind == "lab" and math.abs(b.j - j) <= 1 and math.abs(b.r - r) < sp then return false end
        end
        return true
    end

    -- ── NC_PLAN (nano_cols/plan.lua): the kind of a new block, and skipped blocks that come back ─────────────────────────────────
    local function EnergyKind(T, nc)            -- what an energy block is now: wind blocks in T1 (and while NC_WIND_UNTIL_FUSION holds), else a gap for fusions
        if nc.t2 and not (T.CFG.NC_WIND_UNTIL_FUSION and (nc.count.fusion or 0) + (nc.count.afus or 0) < T.CFG.NC_WIND_UNTIL_FUSION) then return "gap" end
        return "wind"
    end
    local function KindType(kind)
        if kind == "mex" or kind == "moho" then return "metal" end
        if kind == "wind" or kind == "gap" or kind == "fusion" or kind == "afus" then return "energy" end
        return nil
    end
    -- while the plan is severe, redo blocks of the other kind wait on f.later (a raid killed the winds: the mex blocks wait, the winds go first)
    local function SortRedo(T, nc, f, P)
        if not (P and P.severe) then return end
        for k = #f.redo, 1, -1 do
            local b = f.redo[k]
            local t = KindType(b.kind)
            if t and t ~= P.severe then
                table.remove(f.redo, k)
                b.state = "skipped"
                f.later[#f.later + 1] = b
            end
        end
    end
    -- a skipped block that may come back now: its kind is wanted (or nothing of it stands: it is re-planned), or the front has no row ahead
    LaterPick = function(T, nc, f, P)
        if #f.later == 0 then return nil end
        local ahead = BuildForward(T, nc, f) ~= nil
        for k, b in ipairs(f.later) do
            local t = KindType(b.kind)
            if not P or t == P.want or (b.built or 0) == 0 then return k end
            if not ahead and not (P.severe and t ~= P.severe) then return k end     -- no row ahead: back to it, but never the wrong kind while severe
        end
        return nil
    end

    -- NC_LAB_RESERVE (2026-11-26, CORE_T1G_AIR, user: "the nano cols should reserve slots for t2 air labs.  You want every nano to have the ability to be
    -- in range of an air lab so once all the eco is built the bp can be used without needing to move it ... Just reserve the space, don't build the
    -- air labs till they are needed"): block (j, r) of building column j is a lab spot when (r - OFFSET x j) % EVERY == 0 (EVERY 4, OFFSET 2: each
    -- nano column has a spot in one of its two building columns every 2 block rows = 384, inside a nano's reach).  The fronts leave a spot empty
    -- (kind "rsv") and build a T2 air lab block there only when one is wanted; with the option on labs go ONLY in spots.  { EVERY = 4, OFFSET = 2 }
    local function Reserved(T, j, r)
        local R = T.CFG.NC_LAB_RESERVE
        if not R then return false end
        return ((r - (R.OFFSET or 2) * j) % (R.EVERY or 4)) == 0
    end
    local function TakeReserved(T, nc, f, res)
        -- a wanted lab goes into the nearest empty spot of this front's column
        if not T.CFG.NC_LAB_RESERVE or nc.labsPlanned >= LabsWanted(T, nc, res) then return nil end
        local best
        for _, b in pairs(nc.blocks) do
            if b.kind == "rsv" and b.j == f.col and (not best or math.abs(b.r) < math.abs(best.r)) then best = b end
        end
        if not best then return nil end
        best.kind, best.state = "lab", "t1"
        best.one = T.CFG.NC_LAB_ONE_FIRST and (LabsWanted(T, nc, res) - nc.labsPlanned) < 2 or nil
        nc.labsPlanned = nc.labsPlanned + (best.one and 1 or #LAYOUT.SPEC.lab)
        Echo(T, "%s: reserved spot %d becomes a T2 air lab block", FrontName(f), best.r)
        return best
    end

    local function StartBuild(T, nc, f, conID, res)
        local P = X.NcPlan(T, nc, res)
        f.later = f.later or {}
        SortRedo(T, nc, f, P)
        local b = (#f.redo > 0 and RedoReady(T, nc, f.redo[1])) and table.remove(f.redo, 1) or nil
        if not b then b = TakeReserved(T, nc, f, res) end
        if not b then
            local k = LaterPick(T, nc, f, P)
            if k then
                b = table.remove(f.later, k)
                b.recovered = true                   -- (rebuilds only its holes: NewSession marks what stands)
                if (b.built or 0) == 0 and P then
                    -- nothing of it stands: it takes the kind the plan wants now
                    local kind = (P.want == "energy") and EnergyKind(T, nc) or "mex"
                    if kind == "gap" then
                        b.kind, b.state = "gap", "t1done"
                        nc.count.gap = nc.count.gap + 1
                        Echo(T, "%s: skipped block %d becomes an energy gap", FrontName(f), b.r)
                        b = nil
                    else b.kind = kind end
                end
                if b then Echo(T, "%s: back to skipped block %d (%s)", FrontName(f), b.r, b.kind) end
            end
        end
        if not b then
            local r = BuildForward(T, nc, f)
            while r do
                -- the block's kind
                local kind
                local rsv = Reserved(T, f.col, r)
                if T.CFG.NC_LAB_RESERVE and rsv then
                    kind = (nc.labsPlanned < LabsWanted(T, nc, res)) and "lab" or "rsv"     -- NC_LAB_RESERVE: a lab spot
                elseif T.CFG.NC_LAB_RESERVE then
                    kind = nil                                                              -- (labs only in spots: fall through to eco)
                end
                if kind then
                    -- (a lab spot: decided above)
                elseif not T.CFG.NC_LAB_RESERVE and nc.labsPlanned < LabsWanted(T, nc, res) and LabSpaced(T, nc, f.col, r) then kind = "lab"
                elseif (T.CFG.NC_T1_AIR_LAB or 0) > 0 and not nc.t1AirPlanned and Income(res) >= T.CFG.NC_T1_AIR_LAB then
                    kind = "airlab"                                   -- NC_T1_AIR_LAB: one T1 air lab (the lift's transports, more fighters)
                    nc.t1AirPlanned = true
                elseif T.CFG.NC_ESTOR and (nc.estorPlanned or 0) < (T.CFG.NC_ESTOR.N or 1)
                       and (nc.count.mexT1 or 0) + (nc.count.windT1 or 0) >= (T.CFG.NC_ESTOR.AFTER or 6) then
                    kind = "estor"                                    -- NC_ESTOR: one block of energy storages (wiggle room for a wind eco)
                    nc.estorPlanned = (nc.estorPlanned or 0) + 1
                    Echo(T, "%s: block %d holds energy storages (%d of %d)", FrontName(f), r, nc.estorPlanned, T.CFG.NC_ESTOR.N or 1)
                elseif X.NcNurseryWanted(nc) then
                    kind = "nursery"                                  -- the metal sink is short of nanos to fly (nc.nurseryWant, sink_lift.lua)
                elseif P then
                    kind = (P.want == "energy") and EnergyKind(T, nc) or "mex"     -- NC_PLAN: the look-ahead (nano_cols/plan.lua)
                elseif nc.t2 and not (T.CFG.NC_WIND_UNTIL_FUSION and (nc.count.fusion or 0) + (nc.count.afus or 0) < T.CFG.NC_WIND_UNTIL_FUSION) then
                    kind = NeedEnergyFuture(T, nc, res) and "gap" or "mex"
                else kind = NeedEnergyT1(T, nc, res) and "wind" or "mex" end
                b = { j = f.col, r = r, kind = kind, state = "t1" }
                nc.blocks[BlockKey(f.col, r)] = b
                f.step = f.step + 1
                if kind == "lab" then
                    -- NC_LAB_ONE_FIRST (user 2026-11-21: "it should wait to make the second t2 air lab ... you only need one for a bit"): a lab block holds
                    -- one lab unless two are wanted now
                    b.one = T.CFG.NC_LAB_ONE_FIRST and (LabsWanted(T, nc, res) - nc.labsPlanned) < 2 or nil
                    nc.labsPlanned = nc.labsPlanned + (b.one and 1 or #LAYOUT.SPEC.lab)
                end
                if kind == "rsv" then
                    -- NC_LAB_RESERVE: an empty spot kept for a T2 air lab; the front moves on
                    b.state = "reserved"
                    Echo(T, "%s: block %d kept for a T2 air lab", FrontName(f), r)
                    b = nil
                    r = BuildForward(T, nc, f)
                elseif kind ~= "gap" then break
                else
                -- an energy gap: nothing to build now (a T2 con fills it), the front moves on
                b.state = "t1done"
                nc.count.gap = nc.count.gap + 1
                Echo(T, "%s: block %d energy gap (left for %s)", FrontName(f), r, T.CFG.NC_ENERGY_UNIT)
                b = nil
                r = BuildForward(T, nc, f)
                end
            end
            if not b then return false end
        end
        b.state = "t1"
        local items = nc.L.BlockItems((b.kind == "lab" and b.one) and "lab1" or b.kind, b.j, b.r)
        local cx, cz = nc.L.BlockCenter(b.j, b.r)
        if T.CFG.NC_GROUND and not X.NcIsAir(conID) then items = OrderItems(T, nc, f, items, true, false) end
        local st = NewSession(T, conID, items, cx, cz)
        st.nc = { front = f, kind = "build", block = b }
        if b.kind == "mex" or b.kind == "wind" then nc.run[b.kind] = nc.run[b.kind] + 1 end
        nc.added = nc.added + #items
        Echo(T, "%s: con %d builds block %d (%s)", FrontName(f), conID, b.r, b.kind)
        return st
    end

    local function StartRetro(T, nc, f, conID, res)
        local cands = RetroCandidates(nc, f)
        if #cands == 0 then return false end
        local K = T.CFG
        local P = X.NcPlan(T, nc, res)
        local needE
        if P then needE = P.want == "energy" else needE = NeedEnergyNow(T, nc, res) end
        local tight = nc.ecoUnits > K.NC_CAP_WIND_FIRST * Budget(T)
        local function Score(b)
            local s
            if tight and b.kind == "wind" then s = 0
            elseif needE then s = (b.kind == "gap" and 1) or (b.kind == "wind" and 2) or 3
            else s = (b.kind == "mex" and 1) or (b.kind == "wind" and 2) or 3 end
            return s * 1e6 + math.abs(b.r)
        end
        table.sort(cands, function(a, b) return Score(a) < Score(b) end)
        local b = cands[1]
        local target
        if b.rebuildTarget then
            target, b.rebuildTarget = b.rebuildTarget, nil                -- recovered: rebuilt as it was
        elseif b.kind == "mex" then
            -- NC_MEX_TO_ENERGY: energy is short and no wind block or gap is left on this front: the T1 mex block becomes an energy block
            target = (needE and K.NC_MEX_TO_ENERGY) and K.NC_ENERGY_UNIT or "moho"
        else target = needE and K.NC_ENERGY_UNIT or "moho" end
        b.state, b.target = "retro", target
        local items = nc.L.BlockItems(target, b.j, b.r)
        local cx, cz = nc.L.BlockCenter(b.j, b.r)
        local st = NewSession(T, conID, items, cx, cz, true)
        st.nc = { front = f, kind = "retro", block = b, target = target }
        if target == "moho" then nc.run.moho = nc.run.moho + 1 else nc.run.energy = nc.run.energy + 1 end
        if b.kind == "wind" then nc.run.windOut = nc.run.windOut + 1 end
        Echo(T, "%s: T2 con %d retrofits block %d (%s -> %s)%s", FrontName(f), conID, b.r, b.kind, target, tight and " [unit budget tight]" or "")
        return st
    end

    -- a con of the job's tier was handed to us: the first front (in staffing order) with work takes it; the front it worked last first
    -- NC_GROUND: may this con work front f?  A ground con: not on a walled-off front.  An air con before T2: AIR = "none" -> walled-off fronts only;
    -- else (the fallback) any front, walled-off ones first (the broker already gave every free ground con first: job.prefer).
    local function ConFits(T, nc, f, air)
        local G = T.CFG.NC_GROUND
        if not G or f.kind == "retro" then return true end
        if not air then return not f.airOnly end
        if nc.t2 or f.airOnly then return true end
        return G.AIR ~= "none"
    end
    local function Start(T, kind, conID, frame, res)
        local nc = T.nc
        if not nc or nc.off then return false end
        res = res or T.lastRes
        local G = T.CFG.NC_GROUND
        local air = X.NcIsAir(conID)
        local pick
        if G and air and kind ~= "retro" then              -- an air con: a walled-off front first
            for _, f in ipairs(nc.fronts) do
                if f.kind == kind and f.airOnly and Startable(T, nc, f) then pick = f; break end
            end
        end
        if not pick then
            for _, f in ipairs(nc.fronts) do
                if f.kind == kind and f.lastCon == conID and ConFits(T, nc, f, air) and Startable(T, nc, f) then pick = f; break end
            end
        end
        if not pick then
            for _, f in ipairs(nc.fronts) do
                if f.kind == kind and ConFits(T, nc, f, air) and Startable(T, nc, f) then pick = f; break end
            end
        end
        -- NC_RETRO_NANOS: while the block has fewer nanos than this and nano rows wait to be rebuilt, a T2 con rebuilds nanos first
        if kind == "retro" and T.CFG.NC_RETRO_NANOS and nc.nanoN < T.CFG.NC_RETRO_NANOS then
            for _, nf in ipairs(nc.fronts) do
                if nf.kind == "nano" and #nf.redo > 0 then
                    local st = StartNano(T, nc, nf, conID)
                    if st then nf.active = nf.active + 1; return st end
                end
            end
        end
        if not pick then return false end
        local st
        if kind == "nano" then st = StartNano(T, nc, pick, conID)
        elseif kind == "build" then st = (X.NcLeapStartCrew and X.NcLeapStartCrew(T, nc, pick, conID)) or StartBuild(T, nc, pick, conID, res)
        else st = StartRetro(T, nc, pick, conID, res) end
        if not st then return false end
        pick.active = pick.active + 1
        pick.lastCon = conID
        if G and kind ~= "retro" then
            st.ncGround = not air
            local m = X.NcMeasure(nc)
            if air then
                if nc.t2 then m.airT2 = m.airT2 + 1 else m.airT1 = m.airT1 + 1 end
            else
                m.ground = m.ground + 1
                -- a ground con far from its work is flown (the spine's CON_PLAN pattern, slot_spine CPServed)
                local it = st.queue and st.queue[1]
                local x, _, z = Spring.GetUnitPosition(conID)
                local L = T.WG and T.WG.AirLift
                if it and x and L and L.Request and (x - it.wx) ^ 2 + (z - it.wz) ^ 2 > (G.LIFT_R or 1500) ^ 2
                   and not (L.Busy and L.Busy(conID)) and not (L.Waiting and L.Waiting(conID)) then
                    L.Request(conID, it.wx, it.wz, 10, "nc")
                    m.lifts = m.lifts + 1
                    Echo(T, "%s: ground con %d is flown to its work (%d away)", FrontName(pick), conID, math.sqrt((x - it.wx) ^ 2 + (z - it.wz) ^ 2))
                end
            end
        elseif kind ~= "retro" and T.CFG.NC_MEASURE then
            local m = X.NcMeasure(nc)
            if air then
                if nc.t2 then m.airT2 = m.airT2 + 1 else m.airT1 = m.airT1 + 1 end
            else m.ground = m.ground + 1 end
        end
        return st
    end

    local function Complete(st)
        for _, it in ipairs(st.queue) do
            if not it.built and it.act ~= "reclaim" then return false end
        end
        return true
    end

    local function SessionDone(T, st)
        local nc, info = T.nc, st.nc
        if not (nc and info) then return end
        local f = info.front
        f.active = math.max(0, f.active - 1)
        if X.NcLeapSessionDone and X.NcLeapSessionDone(T, nc, st) then return end     -- a crew nano session (nano_cols/crews.lua)
        local ok = Complete(st)
        -- NC_GROUND: FAIL_AIR ground sessions in a row that did not finish -> the front counts as walled off (an air con only from here)
        local G = T.CFG.NC_GROUND
        if G and st.ncGround ~= nil and not st.ncSkip then
            if ok then f.groundFails = 0
            elseif st.ncGround then
                f.groundFails = (f.groundFails or 0) + 1
                if f.groundFails >= (G.FAIL_AIR or 2) and not f.airOnly then
                    f.airOnly = true
                    Echo(T, "%s: %d ground sessions left unfinished -- walled off, air cons only", FrontName(f), f.groundFails)
                end
            end
        end
        if info.kind == "nano" then
            local key = f.col .. ":" .. info.q
            if ok then
                nc.rows[key] = "built"
                nc.nanoRowsBuilt = nc.nanoRowsBuilt + 1
            else
                nc.rows[key] = nil
                f.redo[#f.redo + 1] = info.q
            end
        elseif info.kind == "build" then
            local b = info.block
            if b.kind == "mex" or b.kind == "wind" then nc.run[b.kind] = math.max(0, nc.run[b.kind] - 1) end
            if st.ncSkip and not ok then
                -- skipped (fronts' Skip): what stands stays, the block comes back later (f.later)
                local built = 0
                for _, it in ipairs(st.queue) do if it.built then built = built + 1 end end
                b.state, b.built = "skipped", built
                f.later = f.later or {}
                f.later[#f.later + 1] = b
                return
            end
            if ok and b.recovered then
                b.state, b.recovered = "t1done", nil
                Echo(T, "%s: block %d (%s) rebuilt", FrontName(f), b.r, b.kind)
            elseif ok then
                b.state = "t1done"
                if b.kind == "mex" then
                    nc.count.mexT1 = nc.count.mexT1 + 1
                    T.gridFinished["nc" .. BlockKey(b.j, b.r)] = true        -- SpineMexGridsReady counts these like finished grids
                elseif b.kind == "wind" then
                    nc.count.windT1 = nc.count.windT1 + 1
                end
                Echo(T, "%s: block %d (%s) built", FrontName(f), b.r, b.kind)
            else
                b.state = "redo"
                f.redo[#f.redo + 1] = b
                Echo(T, "%s: block %d (%s) left unfinished -- queued again", FrontName(f), b.r, b.kind)
            end
        else
            local b = info.block
            if info.target == "moho" then nc.run.moho = math.max(0, nc.run.moho - 1) else nc.run.energy = math.max(0, nc.run.energy - 1) end
            if b.kind == "wind" then nc.run.windOut = math.max(0, nc.run.windOut - 1) end
            if ok and b.wasFinal then
                b.state, b.wasFinal = "final", nil
                Echo(T, "%s: block %d rebuilt (%s)", FrontName(f), b.r, info.target)
            elseif ok then
                b.state = "final"
                if b.kind == "mex" then nc.count.mexT1 = math.max(0, nc.count.mexT1 - 1)
                elseif b.kind == "wind" then nc.count.windT1 = math.max(0, nc.count.windT1 - 1)
                elseif b.kind == "gap" then nc.count.gap = math.max(0, nc.count.gap - 1) end
                nc.count[info.target] = (nc.count[info.target] or 0) + 1
                Echo(T, "%s: block %d retrofitted (%s -> %s)", FrontName(f), b.r, b.kind, info.target)
            else
                b.state, b.target = "t1done", nil
            end
        end
    end

    -- ── opening the block ──────────────────────────────────────────────────────────────────────────────

    -- a block row of layout L may be built: inside the map, clear of the line and the spine's cells, not on the enemy's side of the line
    -- NC_KEEP_OFF_SPINE (2026-11-29): a row that passed the fixed tests is also checked against the spine's lattice as it stands NOW
    -- (slot_spine.OnLattice, PAD round its blocks), at most once a second per row -- the cache below kept a "yes" from before the spine's
    -- offshoots came, and the block grew into them
    local function SpinePad(T) local KO = T.CFG.NC_KEEP_OFF_SPINE; return (type(KO) == "table" and KO.PAD) or 200 end
    local function RowOffSpine(T, L, r)
        local SP = T.spineOn and T.spineMod
        if not (SP and SP.OnLattice) then return true end
        local pad = SpinePad(T)
        for j = 0, L.nb - 1 do
            local cx, cz = L.BlockCenter(j, r)
            if SP.OnLattice(cx, cz, pad) then return false end
        end
        return true
    end
    local function MakeRowOK(T, L)
        local cache, live = {}, {}
        local KO = T.CFG.NC_KEEP_OFF_SPINE
        return function(r)
            if KO and cache[r] == true then
                local f = T.frame or 0
                local e = live[r]
                if e and f - e.f < 30 then return e.ok end
                local ok = RowOffSpine(T, L, r)
                live[r] = { f = f, ok = ok }
                return ok
            end
            if cache[r] ~= nil then return cache[r] end
            local ok = L.RowFits(r)
            if ok then
                local a = L.RowA(r)
                local xs, zs = {}, {}
                for _, ac in ipairs({ { a - 96, 0 }, { a + 96, 0 }, { a - 96, L.width }, { a + 96, L.width } }) do
                    local x, z = L.World(ac[1], ac[2])
                    xs[#xs + 1], zs[#zs + 1] = x, z
                end
                local x0, x1, z0, z1 = math.min(unpack(xs)), math.max(unpack(xs)), math.min(unpack(zs)), math.max(unpack(zs))
                local b = T.lineBox
                if b and x0 < b.x1 and b.x0 < x1 and z0 < b.z1 and b.z0 < z1 then ok = false end
                for _, sb in ipairs(T.spineBoxes or {}) do
                    if ok and x0 < sb.x + 240 and sb.x - 240 < x1 and z0 < sb.z + 240 and sb.z - 240 < z1 then ok = false end
                end
                for j = 0, L.nb - 1 do
                    local cx, cz = L.BlockCenter(j, r)
                    if ok and T.OnEnemySide and T.OnEnemySide(T, cx, cz) then ok = false end
                end
            end
            cache[r] = ok
            return ok
        end
    end

    -- rows of room from the origin row each way (contiguous, at most `cap`)
    local function Room(L, cap)
        local up, down = 0, 0
        while up < cap and L.RowOK(up) do up = up + 1 end
        while down < cap and L.RowOK(-down - 1) do down = down + 1 end
        return up, down
    end

    -- Where the block goes (user 2026-10-30: "check the geometry; if it does not fit, move it or make it smaller").  First choice: beyond the
    -- line's away edge (the rows' side), columns along the line.  When fewer than NC_NANO_COLS columns fit there, or there are fewer than
    -- NC_MIN_ROOM block rows of room, both ENDS of the line are tried too, the block turned 90 degrees (columns across the line, growing
    -- toward and away from the enemy until the enemy-side limit).  The most nano columns wins, then the most room (eco_sim close starts:
    -- 1 column on the away side made 3.6k m/s at 20:00 against 9.0k with 3).
    local function Candidates(T)
        local K, LC = T.CFG, T.LC
        local out = (T.awayLane == 3) and 1 or -1
        local zmid = (LINE_BOX.z0 + LINE_BOX.z1) / 2
        local function Snap(x, z) return math.floor(x / 16 + 0.5) * 16, math.floor(z / 16 + 0.5) * 16 end
        local list = {}
        do
            local edge = out > 0 and (LINE_BOX.z1 + K.NC_GAP) or (LINE_BOX.z0 - K.NC_GAP)
            local bx0 = (T.site and T.site.bx) or (LC.X0 + 64 * 8)          -- origin row: level with the air lab along the line
            local ox, oz = Snap(LC.World(T.L, bx0, edge))
            local ux, uz = LC.Rotate(1, 0, T.L.rot)
            local vx, vz = LC.Rotate(0, out, T.L.rot)
            list[#list + 1] = { name = "away", ox = ox, oz = oz, ux = ux, uz = uz, vx = vx, vz = vz }
        end
        for _, e in ipairs({ { "start", LINE_BOX.x0 - K.NC_GAP, -1 }, { "end", LINE_BOX.x1 + K.NC_GAP, 1 } }) do
            local ox, oz = Snap(LC.World(T.L, e[2], zmid))
            local ux, uz = LC.Rotate(0, 1, T.L.rot)
            local vx, vz = LC.Rotate(e[3], 0, T.L.rot)
            list[#list + 1] = { name = e[1], ox = ox, oz = oz, ux = ux, uz = uz, vx = vx, vz = vz }
        end
        return list
    end

    function X.OpenNanoCols(T, frame)
        local K = T.CFG
        if T.spineMod then X.StartSpine(T, frame) end
        local best, bestScore
        for ci, cnd in ipairs(Candidates(T)) do
            if ci > 1 and best and best.name == "away" and best.L.nc == K.NC_NANO_COLS and best.room >= K.NC_MIN_ROOM then break end
            for n = K.NC_NANO_COLS, 1, -1 do
                local L = LAYOUT.New({ ox = cnd.ox, oz = cnd.oz, ux = cnd.ux, uz = cnd.uz, vx = cnd.vx, vz = cnd.vz, nc = n,
                                       mapX = T.L.mapX, mapZ = T.L.mapZ, margin = K.NC_MARGIN, windRowGap = K.NC_WIND_ROWGAP })
                L.RowOK = MakeRowOK(T, L)
                local up, down = 0, 0
                if L.RowOK(0) then up, down = Room(L, 30) end
                LogNC(string.format("[NC] placement %s: %d nano columns (%d wide) at (%d, %d): room %d block rows up, %d down",
                    cnd.name, n, L.width, cnd.ox, cnd.oz, up, down))
                if up + down >= math.min(K.NC_MIN_ROOM, 8) then
                    local score = n * 1000 + math.min(up + down, K.NC_MIN_ROOM)
                    if not bestScore or score > bestScore then best, bestScore = { L = L, name = cnd.name, room = up + down }, score end
                    break
                end
            end
        end
        if not best then
            LogNC("[NC] no room for the block next to the line: nano columns off")
            T.nc = { off = true }
            return false
        end
        local L = best.L
        local ox, oz, ux, uz, vx, vz = L.ox, L.oz, L.ux, L.uz, L.vx, L.vz
        local nc = { L = L, blocks = {}, rows = {}, fronts = {}, fk = {}, run = { mex = 0, wind = 0, moho = 0, energy = 0, windOut = 0 },
                     count = { mexT1 = 0, windT1 = 0, gap = 0 }, labsPlanned = 0, t2 = false, ecoUnits = 0, added = 0,
                     nanoRowsBuilt = 0, startFrame = frame, nanos = {}, nanoN = 0, parked = {}, focus = {}, reclaiming = {}, parkTarget = 0, helpers = {}, ferryRows = {} }
        T.nc = nc
        -- WG.NanoCols (2026-11-23): area_defence's "nanocols" area (NC_AREA) and the defence interrupts read the block's members and strip
        if T.WG then
            T.WG.NanoCols = {
                Members = function()
                    local out = {}
                    for uid in pairs(nc.nanos) do if Spring.GetUnitDefID(uid) then out[#out + 1] = uid end end
                    table.sort(out)
                    return out
                end,
                OnStrip = function(x, z, pad)
                    local c = (x - L.ox) * L.vx + (z - L.oz) * L.vz
                    return c >= -(pad or 0) and c <= L.width + (pad or 0)
                end,
                -- the strip's frame: origin, the rows' axis (u), across it (v, 0 .. width)
                Axes = function() return L.ox, L.oz, L.ux, L.uz, L.vx, L.vz, L.width end,
                -- the predicted full extent along u (local a0 .. a1; slot_spine OFFSHOOTS' base outline)
                Extent = function() local e = nc.extent; if e then return e.a0, e.a1 end; return nil end,
            }
        end
        if X.NcLiftApi then X.NcLiftApi(T, nc) end      -- nc.LiftPick / nc.Forget (the metal sink's air lift, nanos.lua)
        local mid = L.width / 2
        local function Add(kind, col, cc)
            for _, d in ipairs({ 1, -1 }) do
                local f = { kind = kind, col = col, dir = d, step = 0, active = 0, ring = math.abs(cc - mid), skipped = {}, redo = {} }
                nc.fronts[#nc.fronts + 1] = f
                nc.fk[kind .. ":" .. col .. ":" .. d] = f
            end
        end
        for i = 0, L.nc - 1 do Add("nano", i, L.NC0(i) + LAYOUT.NW / 2) end
        for j = 0, L.nb - 1 do
            Add("build", j, L.BC0(j) + LAYOUT.BW / 2)
            Add("retro", j, L.BC0(j) + LAYOUT.BW / 2)
        end
        table.sort(nc.fronts, function(a, b)
            if a.ring ~= b.ring then return a.ring < b.ring end
            if a.kind ~= b.kind then return KIND_RANK[a.kind] < KIND_RANK[b.kind] end
            if a.dir ~= b.dir then return a.dir > b.dir end
            return a.col < b.col
        end)
        if not (X.NcLeapOpen and X.NcLeapOpen(T, nc, frame)) then X.NcFerryOpen(T, nc, frame) end     -- NC_LEAP: crews instead of the ferry
        local up, down = Room(L, 200)
        nc.roomUp, nc.roomDown = up, down
        -- the block's predicted FULL length (2026-11-25, slot_spine OFFSHOOTS: the base's final outline): rows of room each way, cut to the unit
        -- budget (the cheapest row: mex blocks + 4 nano rows per block row), split evenly as the fronts grow both ways
        do
            local per = 0
            for j = 0, L.nb - 1 do per = per + #L.BlockItems("mex", j, 0) end
            for i = 0, L.nc - 1 do for q = 0, 3 do per = per + #L.NanoItems(i, q) end end
            local total = math.floor(Budget(T) / math.max(1, per))
            local u = math.min(up, math.ceil(total / 2))
            local d = math.min(down, total - u)
            u = math.min(up, total - d)
            nc.extent = { a0 = -d * LAYOUT.ROW_H - 96, a1 = (u - 1) * LAYOUT.ROW_H + 96, rows = total, perRow = per }
        end
        local cx, cz = L.World(0, L.width)
        LogNC(string.format("[NC] %s layout (%s side): %d nano + %d building columns, %d wide, origin (%d, %d) along (%d, %d), across (%d, %d) to (%d, %d); room %d block rows up, %d down; unit budget %d",
            Clock(frame), best.name, L.nc, L.nb, L.width, ox, oz, ux, uz, vx, vz, cx, cz, up, down, math.floor(Budget(T))))
        return true
    end

    -- ── per-update work ────────────────────────────────────────────────────────────────────────────────

    -- eco units: extractors, energy (wind / fusions / converters), storage and nano turrets -- the economy's own structures.  Labs, cons and
    -- decoys are the army's / the sink's (the sink's labs and decoys grew to ~360 units by 20:00 in eco_sim and must not eat the block's room).
    local ECO_DEF = {}
    local function IsEco(defID)
        local e = ECO_DEF[defID]
        if e == nil then
            local d = UnitDefs[defID]
            e = d ~= nil and not d.isFactory and (d.speed or 0) == 0 and ((d.extractsMetal or 0) > 0 or (d.energyMake or 0) > 0 or (d.windGenerator or 0) > 0
                or (d.metalStorage or 0) > 0 or (d.energyStorage or 0) > 0 or (d.isBuilder and (d.buildSpeed or 0) > 0) or (d.customParams and d.customParams.energyconv_capacity ~= nil))
            ECO_DEF[defID] = e
        end
        return e
    end
    local function CountEcoUnits(T)
        local n = 0
        for _, uid in ipairs(UQ.snapshot(T.teamID).ids) do
            local defID = Spring.GetUnitDefID(uid)
            if defID and IsEco(defID) then n = n + 1 end
        end
        return n
    end

    -- [NC] map: one line per block row (top = furthest +a); building columns show the block (lower case T1, upper case T2:
    -- m/M mex/moho, w wind, g gap, F fusion, A afus, L lab, ~ being built, . empty); nano columns the nano rows standing (0-4)
    local MAPCH = { mex = "m", wind = "w", gap = "g", lab = "L", moho = "M", fusion = "F", afus = "A", nursery = "n" }
    local function MapDump(T, nc)
        local lo, hi = 0, -1
        for _, b in pairs(nc.blocks) do lo, hi = math.min(lo, b.r), math.max(hi, b.r) end
        for _, f in ipairs(nc.fronts) do
            if f.kind == "nano" then
                local r = nc.L.RowOfNano(RowOfStep(f))
                lo, hi = math.min(lo, r), math.max(hi, r)
            end
        end
        LogNC(string.format("[NC] map %s (rows %d..%d; columns B N B ..., away side to the right)", Clock(T.frame), lo, hi))
        for r = hi, lo, -1 do
            local s = {}
            for j = 0, nc.L.nb - 1 do
                local b = Block(nc, j, r)
                local ch = "."
                if b then
                    if b.state == "final" then ch = MAPCH[b.target] or "?"
                    elseif b.state == "t1done" then ch = MAPCH[b.kind] or "?"
                    elseif b.state == "retro" then ch = (MAPCH[b.target] or "?") .. "~"
                    else ch = (MAPCH[b.kind] or "?") .. "~" end
                end
                s[#s + 1] = string.format("%-2s", ch)
                if j < nc.L.nc then
                    local n = 0
                    for m = 0, 3 do if nc.rows[j .. ":" .. (4 * r + m)] == "built" then n = n + 1 end end
                    s[#s + 1] = tostring(n)
                end
            end
            LogNC(string.format("[NC] map %+4d |%s|", r, table.concat(s, " ")))
        end
    end

    local function Status(T, nc, frame)
        local active, want = {}, {}
        for _, f in ipairs(nc.fronts) do
            active[f.kind] = (active[f.kind] or 0) + f.active
            if Startable(T, nc, f) then want[f.kind] = (want[f.kind] or 0) + 1 end
        end
        local c = nc.count
        local parked, focus = 0, 0
        for _ in pairs(nc.parked) do parked = parked + 1 end
        for _ in pairs(nc.focus) do focus = focus + 1 end
        LogNC(string.format("[NC] %s blocks T1 mex %d wind %d gap %d | T2 moho %d fusion %d afus %d | labs %d | nano rows %d, nanos %d (parked %d, focus %d) | cons on nano %d build %d retro %d, work waiting %d / %d / %d | eco units %d / %d | t2 %s",
            Clock(frame), c.mexT1, c.windT1, c.gap, c.moho or 0, c.fusion or 0, c.afus or 0, nc.labsPlanned, nc.nanoRowsBuilt, nc.nanoN, parked, focus,
            active.nano or 0, active.build or 0, active.retro or 0, want.nano or 0, want.build or 0, want.retro or 0,
            nc.ecoUnits, math.floor(Budget(T)), tostring(nc.t2)))
    end

    function X.UpdateNanoCols(T, frame, res)
        local nc = T.nc
        if not nc or nc.off then return end
        local K = T.CFG
        -- the early air-con cap (GRID_START) lifts when the first nano row stands, or after GRID_START.wait
        if not T.firstGridOK then
            local GS = K.GRID_START
            if nc.nanoRowsBuilt >= 1 then LiftAirConCap(T, "the first nano row of the block stands")
            elseif not GS or (GS.wait and frame - nc.startFrame >= GS.wait) then LiftAirConCap(T, "the block started without a nano row") end
        end
        if not nc.t2 and (CB.Count(T.CB, 2) > 0 or (nc.labIDs and next(nc.labIDs))) then
            nc.t2 = true
            Echo(T, "T2 started: no more wind blocks, energy gaps where the projection wants energy")
        end
        if frame % 60 == 0 then nc.ecoUnits, nc.added = CountEcoUnits(T), 0 end
        if K.NC_T2_LAB_NEED and frame % 30 == 0 and nc.labIDs and next(nc.labIDs) then      -- lab utilization (NC_T2_LAB_NEED's gate)
            nc.lu = nc.lu or LU.New{ teamID = T.teamID, TARGET_S = K.NC_T2_LAB_TARGET_S }
            local ids = {}
            for id in pairs(nc.labIDs) do ids[#ids + 1] = id end
            table.sort(ids)
            nc.lu.Sample(frame, ids)
            if frame % 1800 == 0 then
                local parts = {}
                for _, id in ipairs(ids) do parts[#parts + 1] = string.format("%d:%.2f (busy %.2f, fed %.2f)", id, nc.lu.Util(id) or 0, nc.lu.Busy(id) or 0, nc.lu.Fed(id) or 0) end
                Echo(T, "T2 air lab utilization %s (next lab at %.2f on every lab; %d planned)", table.concat(parts, " "), K.NC_T2_LAB_UTIL or 0.5, nc.labsPlanned)
            end
        end
        if K.NC_AIR_PREP and frame % 30 == 0 and X.NcAirPrep(T) then
            local st = X.NcAirPrepState(T, nc, res)
            if frame % 900 == 0 then
                Echo(T, "air prep: %d labs, air bp %d / target %d, spend %.2f of income, energy cover %.2f", st.labs, st.bp, st.target, st.spend_frac, st.e_cover)
            end
        end
        X.UpdateNcHelpers(T, frame)
        X.NcFerryUpdate(T, nc, frame)
        if X.NcLeapUpdate then X.NcLeapUpdate(T, nc, frame, res) end
        X.NcRecover(T, nc, frame, res)
        -- NC_CON_LAB: the oldest T2 air lab of the block is held for T2 cons (macro_runtime's TileLabHold) while the retro fronts want cons;
        -- the other labs are free for the lab controller (raid Wasps, the defence floor)
        if K.NC_CON_LAB and frame % 30 == 0 then
            if not (nc.conLab and Spring.GetUnitDefID(nc.conLab)) then
                nc.conLab = nil
                for id in pairs(nc.labIDs or {}) do if not nc.conLab or id < nc.conLab then nc.conLab = id end end
            end
            nc.conLabHeld = nc.conLab ~= nil and Want(T, "retro") > 0
        end
        NcNanos(T, nc, frame, res)
        -- NC_SKIP (user 2026-11-04: "give the fronts some basic ability to skip to what is needed if there is a larger short fall"): while the plan is
        -- severe, build sessions of the other kind that are less than NC_SKIP_MAX_DONE built stop; their blocks wait on f.later and the cons start
        -- what is needed (at most NC_SKIP_PER_TICK per tick)
        if K.NC_PLAN and frame % (K.NC_PLAN_EVERY or 60) == 0 then X.NcPlan(T, nc, res) end
        if K.NC_PLAN and K.NC_SKIP and frame % (K.NC_PLAN_EVERY or 60) == 0 then
            local P = X.NcPlan(T, nc, res)
            if P and P.severe then
                local n = 0
                for _, st in ipairs(T.ncSessions.build) do
                    if n >= K.NC_SKIP_PER_TICK then break end
                    local b = st.nc and st.nc.block
                    local t = b and KindType(b.kind)
                    if not st.done and t and t ~= P.severe then
                        local built, total = 0, #st.queue
                        for _, it in ipairs(st.queue) do if it.built then built = built + 1 end end
                        if total > 0 and built / total < K.NC_SKIP_MAX_DONE then
                            st.ncSkip, st.done = true, true
                            if st.builderID and Spring.GetUnitDefID(st.builderID) then Spring.GiveOrderToUnit(st.builderID, X.CMD_STOP, {}, {}) end
                            n = n + 1
                            nc.skips = (nc.skips or 0) + 1
                            Echo(T, "%s: skips block %d (%s, %d/%d built): %s is short -- it comes back later", FrontName(st.nc.front), b.r, b.kind, built, total, P.severe)
                        end
                    end
                end
            end
        end
        if frame % K.NC_LOG_EVERY == 0 then Status(T, nc, frame) end
        -- a session whose builder has stood with an empty queue for 20 s: log what its queue holds (a stuck session holds its con for ever)
        if frame % 900 == 0 then
            for _, kind in ipairs({ "nano", "build", "retro" }) do
                for _, st in ipairs(T.ncSessions[kind]) do
                    local n = st.builderID and Spring.GetUnitCommands(st.builderID, 0) or -1
                    if n == 0 then st.ncIdleSince = st.ncIdleSince or frame else st.ncIdleSince = nil end
                    if st.ncIdleSince and frame - st.ncIdleSince >= 600 then
                        local built, rel, skip, pend = 0, 0, 0, 0
                        for _, it in ipairs(st.queue) do
                            if it.status == "skipped" then skip = skip + 1 elseif it.built then built = built + 1
                            elseif it.released then rel = rel + 1 else pend = pend + 1 end
                        end
                        Echo(T, "idle session: %s con %d (%s) idle %ds -- items built %d released %d skipped %d pending %d, current %s, done %s orphaned %s",
                            FrontName(st.nc.front), st.builderID or -1, tostring(Spring.GetUnitDefID(st.builderID or -1) ~= nil), math.floor((frame - st.ncIdleSince) / 30),
                            built, rel, skip, pend, tostring(st.currentTask and st.currentTask.n), tostring(st.done), tostring(st.orphaned))
                    end
                end
            end
        end
        if K.NC_MAP_EVERY and frame % K.NC_MAP_EVERY == 0 then MapDump(T, nc) end
        X.NcPackageBTick(T, nc, frame)
    end

    -- T2 cons for the retro fronts (the retro job's produce): spread over the T2 air labs, what the broker says is short
    local function RetroProduce(T, frame, res)
        if frame % 150 ~= 0 or FreeT2(T) > 0 then return end
        if frame - (T.ncT2Frame or -1e9) < 450 or ConHold(T, frame, "nano-column T2 cons") then return end
        local waiting = Want(T, "retro")
        if waiting == 0 then return end
        local n = OrderT2Spread(T, frame, math.min(waiting, math.max(0, T2Shortfall(T, frame))), T.CFG.T2_LAB_DEPTH)
        if n > 0 then
            T.ncT2Frame = frame
            Echo(T, "%d retro front(s) waiting -> %d T2 con(s) ordered", waiting, n)
        end
    end

    function X.NcUnitFinished(T, unitID, defID, x, z)
        local nc = T.nc
        if not nc or nc.off or not x then return end
        local ud = UnitDefs[defID]
        if not ud then return end
        if ud.name == ROLES.Get("lab_t2_air") then
            local a, c = nc.L.Local(x, z)
            if c >= 0 and c <= nc.L.width then
                nc.labIDs = nc.labIDs or {}
                nc.labIDs[unitID] = { x = x, z = z }
                nc.labsDone = (nc.labsDone or 0) + 1         -- (NC_T2_LAB_NEED: labs finished, ever)
            end
        end
        X.NcFerryUnitFinished(T, nc, unitID, defID)
        if not (X.NcLeapUnitFinished and X.NcLeapUnitFinished(T, nc, unitID, defID)) then NcNanoFinished(T, nc, unitID, defID, x, z) end
        X.NcRecoverUnitFinished(T, nc, unitID, defID, x, z)
    end

    function X.NcUnitDestroyed(T, unitID)
        local nc = T.nc
        if not nc or nc.off then return end
        if nc.labIDs then nc.labIDs[unitID] = nil end
        NcNanoDestroyed(T, nc, unitID)
        if X.NcLeapDestroyed then X.NcLeapDestroyed(T, nc, unitID) end
    end

    -- con_broker jobs (registered by line_transition's RegisterJobs; nothing is registered without NANO_COLS)
    local function AddJob(T, cb, kind, prio, tier, produce)
        -- NC_GROUND (2026-11-29, user: "ground cons first; air cons only for T2 and walled-off nano columns"): the T1 jobs take any con, ground
        -- first (the free line cons: line_transition LINE_DONE "pool"); an air con only as ConFits allows.  AIR = "none": the labs make air cons
        -- only for what air may work (labWant).
        local G = T.CFG.NC_GROUND and kind ~= "retro" and T.CFG.NC_GROUND or nil
        local canTake, labWant
        if G then
            canTake = function(id)
                if not X.NcIsAir(id) then return true end
                local nc = T.nc
                if not nc or nc.off or nc.t2 or G.AIR ~= "none" then return true end
                for _, f in ipairs(nc.fronts) do if f.kind == kind and f.airOnly and Startable(T, nc, f) then return true end end
                return false
            end
            if G.AIR == "none" then
                labWant = function()
                    local nc = T.nc
                    if not nc or nc.off then return 0 end
                    if nc.t2 then return Want(T, kind) end
                    local n = 0
                    for _, f in ipairs(nc.fronts) do if f.kind == kind and f.airOnly and Startable(T, nc, f) then n = n + 1 end end
                    return n
                end
            end
        end
        CB.AddJob(cb, { name = "nc" .. kind, section = "nanocols", prio = prio, tier = tier, useReserve = true,
            kind = G and "any" or nil, prefer = G and "ground" or nil, canTake = canTake, labWant = labWant,
            sessions = T.ncSessions[kind],
            want = function() return Want(T, kind) end,
            near = function()
                local nc = T.nc
                if not nc or nc.off then return nil end
                return nc.L.World(0, nc.L.width / 2)
            end,
            start = function(id, frame, res) return Start(T, kind, id, frame, res) end,
            onDone = function(st)
                SessionDone(T, st)
                if st.builderID and Spring.GetUnitDefID(st.builderID) then CB.Release(cb, st.builderID) end
            end,
            produce = produce })
    end
    X.jobs = X.jobs or {}
    X.jobs.ncnano = function(T, cb)
        if not T.CFG.NANO_COLS then return end
        T.ncSessions = T.ncSessions or { nano = {}, build = {}, retro = {} }
        AddJob(T, cb, "nano", 72, "t1")
    end
    X.jobs.ncbuild = function(T, cb)
        if not T.CFG.NANO_COLS then return end
        T.ncSessions = T.ncSessions or { nano = {}, build = {}, retro = {} }
        -- NC_BUILD_AFTER_NANOS (user 2026-10-30: the block waited for all its nanos before the first mex / wind): once this many nanos stand the build job
        -- outranks the nano job (72), within NC_BUILD_EARLY_MAX sessions until the block has NC_BUILD_EARLY_NANOS nanos
        AddJob(T, cb, "build", function()
            local after, nc = T.CFG.NC_BUILD_AFTER_NANOS, T.nc
            if nc and X.NcLeapCrews and X.NcLeapCrews(nc) then return 74 end      -- NC_LEAP: the crews' fronts are the block's only T1 work
            return (after and nc and nc.nanoN >= after) and 74 or 70
        end, "t1")
    end
    X.jobs.ncretro = function(T, cb)
        if not T.CFG.NANO_COLS then return end
        T.ncSessions = T.ncSessions or { nano = {}, build = {}, retro = {} }
        AddJob(T, cb, "retro", 50, "t2", function(frame, res) RetroProduce(T, frame, res) end)
    end

    -- NC_RADAR (user 2026-11-09, off by default: "I was seeing raids get closer than they should just because there was not radar coverage"): once
    -- NC_RADAR_AFTER ferried nanos stand in the block (nano_cols/ferry.lua), the next free T1 con builds a radar tower in the free side slot of the
    -- first ferried nano's row (48 from it: the nano assists); that row stays the radar's (the nano front skips it).  Rebuilt when it dies
    -- (NC_RADAR_RETRY after a failed try).  Job "ncradar", prio NC_RADAR_PRIO (over the block's nano / build jobs).  [NC] radar rows.
    local function RadarDef() return Def("radar") end
    local function RadarStands(nc)
        local ud, s = RadarDef(), nc.radarSpot
        if not (ud and s) then return false end
        for _, uid in ipairs(Spring.GetUnitsInCylinder(s.x, s.z, 40) or {}) do
            if Spring.GetUnitDefID(uid) == ud.id then return true end      -- finished or being built
        end
        return false
    end
    local function RadarWant(T)
        local nc = T.nc
        if not nc or nc.off or nc.radarRun or not RadarDef() then return 0 end
        if not nc.radarSpot and X.NcLeapCrews and X.NcLeapCrews(nc) then
            local s = X.NcLeapRadarSpot(T, nc)                              -- NC_LEAP: beside the first crew that stands
            if not s then return 0 end
            nc.radarSpot = s
            nc.radarRows = nc.radarRows or {}
            nc.radarRows[s.i .. ":" .. s.q] = true
            Echo(T, "radar: a crew stands -- a radar tower goes behind it at (%d,%d), nano column %d row %d", s.x, s.z, s.i, s.q)
        end
        if not nc.radarSpot then
            local fe, placed, first = nc.ferry, 0, nil
            for _, it in ipairs((fe and fe.items) or {}) do
                if it.state == "placed" and Spring.GetUnitDefID(it.unit) then placed = placed + 1; first = first or it end
            end
            if placed < (T.CFG.NC_RADAR_AFTER or 2) then return 0 end
            local slot = nc.L.NanoItems(first.i, first.q)[1]
            nc.radarSpot = { x = slot.x, z = slot.z, i = first.i, q = first.q }
            nc.radarRows = nc.radarRows or {}
            nc.radarRows[first.i .. ":" .. first.q] = true
            Echo(T, "radar: %d ferried nanos stand -- a radar tower goes beside them at (%d,%d), nano column %d row %d", placed, slot.x, slot.z, first.i, first.q)
        end
        if (T.frame or 0) < (nc.radarRetryF or 0) or RadarStands(nc) then return 0 end
        return 1
    end
    X.jobs.ncradar = function(T, cb)
        if not (T.CFG.NANO_COLS and T.CFG.NC_RADAR) then return end
        T.ncSessions = T.ncSessions or { nano = {}, build = {}, retro = {} }
        T.ncSessions.radar = T.ncSessions.radar or {}
        CB.AddJob(cb, { name = "ncradar", section = "nanocols", prio = T.CFG.NC_RADAR_PRIO or 78, tier = "t1", useReserve = true,
            sessions = T.ncSessions.radar,
            want = function() return RadarWant(T) end,
            near = function() local s = T.nc and T.nc.radarSpot; if s then return s.x, s.z end end,
            start = function(id, frame)
                local nc, s = T.nc, T.nc and T.nc.radarSpot
                if not (nc and s) then return false end
                local st = NewSession(T, id, { { role = "radar", x = s.x, z = s.z } }, s.x, s.z)
                nc.radarRun = true
                Echo(T, "radar: con %d builds the block's radar tower", id)
                return st
            end,
            onDone = function(st)
                local nc = T.nc
                if nc then
                    nc.radarRun = false
                    if Complete(st) then Echo(T, "radar: built")
                    else nc.radarRetryF = (T.frame or 0) + (T.CFG.NC_RADAR_RETRY or 900); Echo(T, "radar: not finished -- tried again later") end
                end
                if st.builderID and Spring.GetUnitDefID(st.builderID) then CB.Release(cb, st.builderID) end
            end })
    end

    -- HELPERS (the "nchelp" job): free T1 cons guard the builders of the block's sessions -- NC_HELP_NANO per nano row (a lone air con
    -- takes ~96 s per nano: the first nanos are the bootstrap of everything else), NC_HELP_BUILD per T1 block, NC_HELP_RETRO per retrofit
    -- (a T1 con assists a T2 frame; once the unit budget is full the T1 cons have nothing else to do) -- at most NC_HELPER_CAP.
    -- Any front takes them back at once (preemptable).
    local function HelpSlots(T)
        local nc, K = T.nc, T.CFG
        local out, total = {}, 0
        if not nc or nc.off then return out, 0 end
        local have = {}
        for _, st in pairs(nc.helpers) do have[st] = (have[st] or 0) + 1 end
        for _, kind in ipairs({ "nano", "build", "retro" }) do
            local per = (kind == "nano" and K.NC_HELP_NANO) or (kind == "build" and K.NC_HELP_BUILD) or K.NC_HELP_RETRO
            if kind ~= "retro" and X.NcLeapCrews and X.NcLeapCrews(nc) then per = 0 end     -- NC_LEAP: one air con a front, no guards
            for _, st in ipairs(T.ncSessions[kind]) do
                if not st.done and st.builderID and Spring.GetUnitDefID(st.builderID) then
                    local open = per - (have[st] or 0)
                    if open > 0 then out[#out + 1] = { st = st, n = open, nano = kind == "nano" }; total = total + open end
                end
            end
        end
        local held = 0
        for _ in pairs(nc.helpers) do held = held + 1 end
        local cap = K.NC_HELPER_CAP
        if K.NC_HELPER_CAP_RECOVER and X.NcPendingRows(nc) > 0 then cap = math.max(cap, K.NC_HELPER_CAP_RECOVER) end
        return out, math.max(0, math.min(total, cap - held))
    end

    local function StartHelper(T, id)
        local slots, n = HelpSlots(T)
        if n <= 0 then return false end
        local x, _, z = Spring.GetUnitPosition(id)
        local best, bd
        for _, sl in ipairs(slots) do
            local bx, _, bz = Spring.GetUnitPosition(sl.st.builderID)
            local d = (bx and x) and ((bx - x) ^ 2 + (bz - z) ^ 2) or 0
            if not sl.nano then d = d + 1e8 end            -- nano rows first
            if not bd or d < bd then best, bd = sl.st, d end
        end
        if not best then return false end
        Spring.GiveOrderToUnit(id, X.CMD_GUARD, { best.builderID }, {})
        T.nc.helpers[id] = best
        return true
    end

    function X.UpdateNcHelpers(T, frame)
        local nc = T.nc
        if not nc or nc.off or frame % 15 ~= 0 then return end
        for id, st in pairs(nc.helpers) do
            if not Spring.GetUnitDefID(id) then nc.helpers[id] = nil
            elseif st.done then nc.helpers[id] = nil; CB.Release(T.CB, id, true) end
        end
    end

    X.jobs.nchelp = function(T, cb)
        if not T.CFG.NANO_COLS then return end
        T.ncSessions = T.ncSessions or { nano = {}, build = {}, retro = {} }
        CB.AddJob(cb, { name = "nchelp", section = "nanocols", prio = 20, tier = "t1", preemptable = true, urgent = false,
            want = function() local _, n = HelpSlots(T); return n end,
            start = function(id) return StartHelper(T, id) end,
            onPreempt = function(id) if T.nc and T.nc.helpers then T.nc.helpers[id] = nil end end,
            onLost = function(id) if T.nc and T.nc.helpers then T.nc.helpers[id] = nil end end })
    end

    -- ── package B helpers (2026-11-29) ──────────────────────────────────────────────────────────────────

    function X.NcIsAir(id)
        local d = UnitDefs[Spring.GetUnitDefID(id) or -1]
        return d ~= nil and d.canFly == true
    end

    -- NC_KEEP_OFF_SPINE: the block's predicted length from the building columns that are really being built (OpenNanoCols assumed all of them:
    -- with only the inner columns open the block grew past that length into the spine's offshoots).  Every 10 s.
    local function UpdateExtent(T, nc)
        local L, used = nc.L, {}
        for _, b in pairs(nc.blocks) do used[b.j] = true end
        for _, f in ipairs(nc.fronts) do if f.kind == "build" and (f.leap or f.active > 0) then used[f.col] = true end end
        local per, nb, lo, hi = 0, 0, 0, -1
        local ncols = {}
        for j in pairs(used) do
            nb = nb + 1
            per = per + #L.BlockItems("mex", j, 0)
            for _, i in ipairs({ j - 1, j }) do if i >= 0 and i < L.nc then ncols[i] = true end end
        end
        if nb == 0 then return end
        for _ in pairs(ncols) do per = per + 12 end
        for _, b in pairs(nc.blocks) do lo, hi = math.min(lo, b.r), math.max(hi, b.r) end
        local total = math.floor(Budget(T) / math.max(1, per))
        local up, down = nc.roomUp or 0, nc.roomDown or 0
        local u = math.min(up, math.ceil(total / 2))
        local d = math.min(down, total - u)
        u = math.min(up, total - d)
        u, d = math.max(u, hi + 1), math.max(d, -lo)
        local e = nc.extent or {}
        local a0, a1 = -d * LAYOUT.ROW_H - 96, (u - 1) * LAYOUT.ROW_H + 96
        if e.a0 ~= a0 or e.a1 ~= a1 then
            Echo(T, "extent: %d building columns in use -> %d block rows (%d up, %d down), was %s..%s", nb, total, u, d, tostring(e.a0), tostring(e.a1))
        end
        nc.extent = { a0 = a0, a1 = a1, rows = total, perRow = per }
    end

    -- NC_MEASURE / NC_CHAIN / NC_GROUND counters (a [NCM] row each minute, NcMeasureRow)
    function X.NcMeasure(nc)
        nc.m = nc.m or { rows = 0, chained = 0, airT1 = 0, airT2 = 0, ground = 0, lifts = 0 }
        return nc.m
    end
    -- a nano row started: was its first nano in reach of a standing nano?
    function X.NcMeasureNanoRow(T, nc, items)
        if not (T.CFG.NC_MEASURE and items[1]) then return end
        local m = X.NcMeasure(nc)
        m.rows = m.rows + 1
        if #((X.NcStripNanos and X.NcStripNanos(T, nc, items[1].x, items[1].z)) or T.BP.NanosInRange(items[1].x, items[1].z) or {}) > 0 then m.chained = m.chained + 1 end
    end
    local function MeasureRow(T, nc, frame)
        local m = X.NcMeasure(nc)
        local past, nearSpine = 0, 0
        local e = nc.extent
        local SP = T.spineOn and T.spineMod
        for _, b in pairs(nc.blocks) do
            local a = nc.L.RowA(b.r)
            if e and (a < e.a0 or a > e.a1) then past = past + 1 end
            local cx, cz = nc.L.BlockCenter(b.j, b.r)
            if SP and SP.OnLattice and SP.OnLattice(cx, cz, 200) then nearSpine = nearSpine + 1 end
        end
        local L = nc.L
        Spring.Echo(string.format("[NCM] %s nano rows %d (first nano in reach %d) | T1 sessions air %d ground %d, T2 air %d, lifts %d | blocks %d past extent %d near spine %d | t2 %s | origin %d %d u %d %d v %d %d w %d",
            Clock(frame), m.rows, m.chained, m.airT1, m.ground, m.airT2, m.lifts, (function() local n = 0; for _ in pairs(nc.blocks) do n = n + 1 end; return n end)(),
            past, nearSpine, tostring(nc.t2), L.ox, L.oz, L.ux, L.uz, L.vx, L.vz, L.width))
    end
    function X.NcPackageBTick(T, nc, frame)
        if T.CFG.NC_KEEP_OFF_SPINE and frame % 300 == 0 then UpdateExtent(T, nc) end
        if T.CFG.NC_MEASURE and frame % 1800 == 0 then MeasureRow(T, nc, frame) end
    end

    X.NcBlock = Block
    X.NcRowOfStep = RowOfStep
    X.NcNewSession = NewSession
end

return M
