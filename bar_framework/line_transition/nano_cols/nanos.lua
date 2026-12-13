-- bar_framework/line_transition/nano_cols/nanos.lua
-- The nano-column block's nanos (user 2026-10-30).  Besides the engine's own auto-assist they get exactly three kinds of order:
--   FOCUS   (NC_FOCUS, every 30 frames) the "interrupts": an eco frame of the type the economy needs now (energy frames while energy
--           binds, extractor frames while metal does; a T2 air lab frame always) gets up to NC_FOCUS_MAX nanos in reach at NANO.PRIO.FOCUS,
--           and those nanos are switched to HIGH builder priority (BAR GameCMD.PRIORITY) until the frame is done (NC_FOCUS_HIGH)
--   PARK    (NC_PARK, every 60 frames) to meet the army share: while the army gets less than its share of the spending (spend_governor's
--           measure) and the metal bank is low, NC_PARK_STEP more of the nanos are parked; over the share or floating, fewer.  At least
--           NC_MIN_ACTIVE of them always stay active, focused nanos are never parked, and the cons keep placing new buildings.
--   RECLAIM (NC_RECLAIM_NANOS, every 300 frames, T2 only) a nano every block of whose reach is finished at T2 is reclaimed by a neighbour
--           (frees unit cap for more mohos further out); the NC_LAB_NANOS nearest each T2 air lab of the block stay to support it.
-- Part of line_transition (installed before nano_cols/fronts.lua, which calls these).  Options read (LT.CFG): NC_*.

local M = {}

function M.Install(X)
    local Clock = X.Clock
    local UQ = VFS.Include("LuaUI/Widgets/bar_framework/unit_query.lua")
    local ROLES = VFS.Include("LuaUI/Widgets/bar_framework/roles.lua")

    local REACH_ITEM = 432          -- nano build reach to a mex-sized target (400 + its half footprint)
    local function CmdPriority()
        local gc = Game and Game.CustomCommands and Game.CustomCommands.GameCMD
        return (gc and gc.PRIORITY) or 34571
    end
    local function SetHigh(id, on)
        if Spring.GetUnitDefID(id) then Spring.GiveOrderToUnit(id, CmdPriority(), { on and 1 or 0 }, {}) end
    end

    local FOCUS_ROLE = {}           -- defID -> "metal" | "energy" | "lab"
    local function FocusRole(defID)
        if next(FOCUS_ROLE) == nil then
            for role, kind in pairs({ mex = "metal", moho = "metal", wind = "energy", fusion = "energy", afus = "energy", lab_t2_air = "lab" }) do
                local ud = UnitDefNames[ROLES.Get(role)]
                if ud then FOCUS_ROLE[ud.id] = kind end
            end
        end
        return FOCUS_ROLE[defID]
    end

    local function Reach(defID, dx, dz)
        local ud = UnitDefs[defID or -1]
        local half = ud and math.max(ud.xsize or 0, ud.zsize or 0) * 4 or 32
        local r = 400 + half
        return dx * dx + dz * dz <= r * r
    end

    -- ── nano registry ──────────────────────────────────────────────────────────────────────────────────

    function X.NcNanoFinished(T, nc, unitID, defID, x, z)
        local ud = UnitDefs[defID]
        if not (ud and ud.name == ROLES.Get("nano")) then return end
        local a, c = nc.L.Local(x, z)
        local kind, i = nc.L.ColumnAt(c)
        if kind ~= "N" then return end
        local q = math.floor((a + 72 + 24) / 48)
        nc.nanos[unitID] = { x = x, z = z, a = a, c = c, i = i, q = q, reach = nc.L.BlocksInReach(a, c, REACH_ITEM),
                             fill = (nc.fillRows and nc.fillRows[i .. ":" .. q]) and true or false }      -- a fill row's nano (the sink's lift takes these first)
        nc.nanoN = nc.nanoN + 1
    end

    function X.NcNanoDestroyed(T, nc, unitID)
        if not nc.nanos[unitID] then return end
        local n = nc.nanos[unitID]
        nc.nanos[unitID] = nil
        nc.nanoN = nc.nanoN - 1
        if nc.focus[unitID] then nc.focus[unitID] = nil end
        nc.parked[unitID] = nil
        if nc.reclaiming[unitID] then
            nc.reclaiming[unitID] = nil
            nc.rows[n.i .. ":" .. n.q] = "reclaimed"
            nc.reclaimed = (nc.reclaimed or 0) + 1
        end
    end

    -- ── focus ──────────────────────────────────────────────────────────────────────────────────────────

    local function NeedType(res)
        local m = (res.metalStorage or 0) > 0 and res.metal / res.metalStorage or 0.5
        local e = (res.energyStorage or 0) > 0 and res.energy / res.energyStorage or 0.5
        if e < 0.25 and (res.energyPullS or 0) >= 0.95 * (res.energyIncomeS or 0) then return "energy" end
        if e < m then return "energy" end
        return "metal"
    end

    local function Focus(T, nc, frame, res)
        local K, NANO = T.CFG, T.BP.NANO
        local P = NANO.PRIO.FOCUS
        -- focus that ended (frame done, nano taken by a higher job): back to low priority
        for id, tgt in pairs(nc.focus) do
            local a = NANO.Assignment(id)
            if not a or a.target ~= tgt or a.prio ~= P then
                nc.focus[id] = nil
                if K.NC_FOCUS_HIGH then SetHigh(id, false) end
            end
        end
        local need = NeedType(res)
        local frames = {}
        local L = nc.L
        for _, uid in ipairs(UQ.snapshot(T.teamID).ids) do
            local defID = Spring.GetUnitDefID(uid)
            local role = defID and FocusRole(defID)
            if role and (role == need or role == "lab") then
                local being, prog = Spring.GetUnitIsBeingBuilt(uid)
                if being then
                    local x, _, z = Spring.GetUnitPosition(uid)
                    if x then
                        local _, c = L.Local(x, z)
                        if c >= 0 and c <= L.width then frames[#frames + 1] = { id = uid, def = defID, x = x, z = z, p = prog or 0, lab = role == "lab" } end
                    end
                end
            end
        end
        if #frames == 0 then return end
        table.sort(frames, function(a, b)
            if a.lab ~= b.lab then return a.lab end
            return a.p > b.p
        end)
        local count = {}
        for _, tgt in pairs(nc.focus) do count[tgt] = (count[tgt] or 0) + 1 end
        for _, fr in ipairs(frames) do
            local have = count[fr.id] or 0
            if have < K.NC_FOCUS_MAX then
                local cands = {}
                for id, n in pairs(nc.nanos) do
                    if not nc.parked[id] and not nc.focus[id] and not nc.reclaiming[id] then
                        local dx, dz = n.x - fr.x, n.z - fr.z
                        if Reach(fr.def, dx, dz) then cands[#cands + 1] = { id = id, d = dx * dx + dz * dz } end
                    end
                end
                table.sort(cands, function(a, b) return a.d < b.d end)
                for _, cnd in ipairs(cands) do
                    if have >= K.NC_FOCUS_MAX then break end
                    if NANO.Assist(P, cnd.id, fr.id) then
                        nc.focus[cnd.id] = fr.id
                        have = have + 1
                        if K.NC_FOCUS_HIGH then SetHigh(cnd.id, true) end
                    end
                end
                count[fr.id] = have
            end
        end
    end

    -- ── parking ────────────────────────────────────────────────────────────────────────────────────────

    local function Park(T, nc, frame, res)
        local K, NANO = T.CFG, T.BP.NANO
        local spine = T.spineMod
        local share = (spine and spine.Share and spine.Share()) or 0
        local list = {}
        for id in pairs(nc.nanos) do
            if not nc.reclaiming[id] and not Spring.GetUnitIsBeingBuilt(id) then list[#list + 1] = id end
        end
        local n = #list
        local maxPark = math.floor(n * (1 - K.NC_MIN_ACTIVE))
        local step = math.max(1, math.ceil(n * K.NC_PARK_STEP))
        local target = nc.parkTarget
        if not K.NC_PARK or share <= 0 then
            target = 0
        else
            local G = T.sg
            -- the bank in seconds of income (a share of storage reads "low" late: every moho adds 600 storage, user 2026-10-30)
            local inc = math.max(1, res.metalIncomeS or res.metalIncome or 1)
            local secs = (res.metal or 0) / inc
            if G and G.realized then
                -- NC_PARK_STARVED: a paused nano helps the army only if the army's builders are short of metal (pulling under that share of
                -- what they could unstarved); an army held back by its own build power gets nothing from it, and the eco loses the nano
                local starved = not K.NC_PARK_STARVED or (G.a or 0) < K.NC_PARK_STARVED * (G.aPot or 0)
                if G.realized < share - 0.05 and secs < K.NC_PARK_LOW_S and starved then target = target + step
                elseif G.realized > share + 0.05 or secs > K.NC_PARK_FLOAT_S or not starved then target = target - step end
            else
                target = math.floor(n * share)
            end
        end
        target = math.max(0, math.min(maxPark, target))
        nc.parkTarget = target
        -- the least useful first: furthest (along the columns) from where the fronts are working
        local work = {}
        for _, f in ipairs(nc.fronts) do
            if not f.done and f.kind ~= "retro" then
                local r = X.NcRowOfStep(f)
                work[#work + 1] = (f.kind == "nano") and nc.L.NanoA(r) or nc.L.RowA(r)
            end
        end
        if K.NC_PARK_RETRO then
            for _, b in pairs(nc.blocks) do
                if b.state == "retro" then work[#work + 1] = nc.L.RowA(b.r) end
            end
        end
        local function Dist(id)
            local a, best = nc.nanos[id].a, math.huge
            for _, w in ipairs(work) do best = math.min(best, math.abs(a - w)) end
            return best
        end
        local cands = {}
        for _, id in ipairs(list) do
            if not nc.focus[id] and not (nc.allocTop and nc.allocTop[id]) then cands[#cands + 1] = { id = id, d = Dist(id) } end
        end
        table.sort(cands, function(a, b) if a.d ~= b.d then return a.d > b.d end return a.id < b.id end)
        local want = {}
        for k = 1, math.min(target, #cands) do want[cands[k].id] = true end
        for id in pairs(nc.parked) do
            if not want[id] then NANO.Release(id); nc.parked[id] = nil end
        end
        for id in pairs(want) do
            if not nc.parked[id] then
                local a = K.NC_ALLOC and NANO.Assignment(id)
                if a and a.prio == NANO.PRIO.ALLOC then NANO.Release(id) end      -- the allocator's own order gives way to the army share
                if NANO.Park(NANO.PRIO.SPINE, id) then nc.parked[id] = true end
            end
        end
    end

    -- ── reclaim behind the retrofits ───────────────────────────────────────────────────────────────────

    local function Reclaim(T, nc, frame)
        local K, NANO = T.CFG, T.BP.NANO
        -- keepers: the NC_LAB_NANOS nearest each T2 air lab of the block
        local keep = {}
        for _, lab in pairs(nc.labIDs or {}) do
            local d = {}
            for id, n in pairs(nc.nanos) do d[#d + 1] = { id = id, d = (n.x - lab.x) ^ 2 + (n.z - lab.z) ^ 2 } end
            table.sort(d, function(a, b) return a.d < b.d end)
            for k = 1, math.min(K.NC_LAB_NANOS, #d) do keep[d[k].id] = true end
        end
        -- CAP_MODE (user 2026-11-08: "Eco and nanos in the nano cols should be reclaimed as they can"): at the unit cap with too few slots free, a block
        -- past T1 counts as done too
        local cm = T.WG and T.WG.CapMode
        local capShort = cm and cm.on and (cm.free or 0) < (cm.want or 0)
        local function Final(j, r)
            local b = X.NcBlock(nc, j, r)
            if b then return b.state == "final" or (b.state == "t1done" and (b.kind == "lab" or capShort)) end
            return not nc.L.RowOK(r)              -- a row off the map (or on the line / spine / enemy side) never gets built
        end
        local targets = {}
        for id, n in pairs(nc.nanos) do
            if not keep[id] and not nc.reclaiming[id] then
                local all = #n.reach > 0
                for _, br in ipairs(n.reach) do
                    if not Final(br.j, br.r) then all = false; break end
                end
                if all then targets[#targets + 1] = id end
            end
        end
        if #targets == 0 then return end
        local busy, started = {}, 0
        for _, id in ipairs(targets) do busy[id] = true end
        for _, id in ipairs(targets) do
            if started >= K.NC_RECLAIM_BATCH then break end
            local t = nc.nanos[id]
            local best, bd
            for rid, n in pairs(nc.nanos) do
                if rid ~= id and not nc.parked[rid] and not nc.reclaiming[rid] and not busy[rid] then
                    local d = (n.x - t.x) ^ 2 + (n.z - t.z) ^ 2
                    if d <= 424 * 424 and (not bd or d < bd) then best, bd = rid, d end
                end
            end
            if not best then
                -- every neighbour is going too: the last of a finished stretch is reclaimed by another of them
                for rid, n in pairs(nc.nanos) do
                    if rid ~= id and not nc.parked[rid] and not nc.reclaiming[rid] then
                        local d = (n.x - t.x) ^ 2 + (n.z - t.z) ^ 2
                        if d <= 424 * 424 and (not bd or d < bd) then best, bd = rid, d end
                    end
                end
            end
            if best and NANO.Reclaim(NANO.PRIO.WIND_RECLAIM, best, id) then
                nc.reclaiming[id] = best
                if nc.parked[id] then NANO.Release(id); nc.parked[id] = nil end
                started = started + 1
            end
        end
        if started > 0 then
            Spring.Echo(string.format("[NC] %s reclaiming %d nano(s) whose blocks are all finished (%d eligible, %d kept for T2 labs, %d reclaimed so far)",
                Clock(frame), started, #targets, (function() local k = 0; for _ in pairs(keep) do k = k + 1 end; return k end)(), nc.reclaimed or 0))
        end
        -- a reclaim that stopped (reclaimer taken by a higher job): try again next time
        for id, rid in pairs(nc.reclaiming) do
            local a = NANO.Assignment(rid)
            if not a or a.target ~= id then nc.reclaiming[id] = nil end
        end
    end

    -- ── nanos the metal sink may fly away (bar_framework/sink_lift.lua, user 2026-11-04) ─────────────────────────────────────
    -- nc.LiftPick(n, x, z, busy, maxTier): up to n block nanos for the sink (maxTier 0: only reclaim candidates, 0.5: + fill rows, 1: + parked, 2: any), nearest (x, z) first, where those the reclaim rule would take anyway (every
    -- block in reach final) beat parked ones by 800 elmos and parked ones beat the rest by 800.  Never a focused / reclaiming / unfinished nano, one on work at
    -- HANDOFF priority or higher, or one of the NC_LAB_NANOS kept by each T2 air lab.  busy(id) -> true skips more.
    -- nc.Forget(id): the nano left the block (carried away): out of the registry, so focus / park / reclaim leave it alone.  Its spot reads
    -- empty, so recovery rebuilds it while a block in its reach still needs build power.
    function X.NcLiftApi(T, nc)
        local function Final(j, r)
            local b = X.NcBlock(nc, j, r)
            if b then return b.state == "final" or (b.state == "t1done" and b.kind == "lab") end
            return not nc.L.RowOK(r)
        end
        function nc.LiftPick(n, x, z, busy, maxTier)
            local K, NANO = T.CFG, T.BP.NANO
            local keep = {}
            for _, lab in pairs(nc.labIDs or {}) do
                local d = {}
                for id, nn in pairs(nc.nanos) do d[#d + 1] = { id = id, d = (nn.x - lab.x) ^ 2 + (nn.z - lab.z) ^ 2 } end
                table.sort(d, function(a, b) return a.d < b.d end)
                for k = 1, math.min(K.NC_LAB_NANOS or 0, #d) do keep[d[k].id] = true end
            end
            local cands = {}
            for id, nn in pairs(nc.nanos) do
                if not keep[id] and not nc.focus[id] and not nc.reclaiming[id] and not (busy and busy(id))
                   and not Spring.GetUnitIsBeingBuilt(id) and not (NANO and NANO.IsBusy(id, NANO.PRIO.HANDOFF)) then
                    local all = #nn.reach > 0
                    for _, br in ipairs(nn.reach) do if not Final(br.j, br.r) then all = false; break end end
                    -- distance first (a flight is the bottleneck), each tier counts as 800 elmos further
                    -- fill-row nanos (extra density: the pattern left the row empty in T1) right after the reclaim candidates
                    local tier = all and 0 or (nn.fill and 0.5) or (nc.parked[id] and 1 or 2)
                    if tier <= (maxTier or 2) then cands[#cands + 1] = { id = id, tier = tier, d = math.sqrt((nn.x - x) ^ 2 + (nn.z - z) ^ 2) + 800 * tier } end
                end
            end
            table.sort(cands, function(a, b) if a.d ~= b.d then return a.d < b.d end return a.id < b.id end)
            local out = {}
            for k = 1, math.min(n, #cands) do out[k] = cands[k].id end
            return out
        end
        -- nc.NurseryPick(n, x, z, busy): up to n finished nanos standing in nursery blocks, nearest (x, z) first (they are not in the registry)
        function nc.NurseryPick(n, x, z, busy)
            local nd = UnitDefNames[ROLES.Get("nano")]
            if not nd then return {} end
            local cands = {}
            for _, b in pairs(nc.blocks) do
                if b.kind == "nursery" then
                    for _, it in ipairs(nc.L.BlockItems("nursery", b.j, b.r)) do
                        for _, uid in ipairs(Spring.GetUnitsInCylinder(it.x, it.z, 20, T.teamID) or {}) do
                            if Spring.GetUnitDefID(uid) == nd.id and not Spring.GetUnitIsBeingBuilt(uid) and not (busy and busy(uid)) then
                                cands[#cands + 1] = { id = uid, d = (it.x - x) ^ 2 + (it.z - z) ^ 2 }
                            end
                        end
                    end
                end
            end
            table.sort(cands, function(a, b) if a.d ~= b.d then return a.d < b.d end return a.id < b.id end)
            local out = {}
            for k = 1, math.min(n, #cands) do out[k] = cands[k].id end
            return out
        end
        function nc.Forget(id)
            if not nc.nanos[id] then return end
            nc.nanos[id] = nil
            nc.nanoN = nc.nanoN - 1
            nc.focus[id], nc.parked[id], nc.reclaiming[id] = nil, nil, nil
        end
    end

    -- ── allocator (NC_ALLOC, user 2026-12-13) ──────────────────────────────────────────────────────────────────────────────────
    -- Replaces FOCUS and PARK for the block's nanos.  Every NC_ALLOC_EVERY frames:
    --   BUDGET   what the block's nanos may draw.  metal = income - the army's part (its share of income, at most what its builders can pull,
    --            spend_governor's aPot) - what other eco builders pull (cons: metal pull - the army's pull - the nanos' own last draw) +
    --            (bank - NC_ALLOC_MBANK_S x income) / NC_ALLOC_TAU.  energy = income - what everything else pulls + (bank - NC_ALLOC_EBANK x
    --            storage) / NC_ALLOC_TAU.  The banks are the feedback: what the estimates miss shows up there and is corrected.
    --   JOBS     reclaiming the T1 buildings under an energy retrofit (no cost, first: the fusion cannot start until they are gone); T2 air
    --            lab frames; eco frames in the block ranked by what they add per metal-equivalent still to spend (energy priced at the
    --            plan's E/M target; the plan's wanted kind x NC_ALLOC_WANT; frames well under way are cheaper to finish, so they come first);
    --            nano frames at NC_ALLOC_NANO_SCORE.
    --   ASSIGN   job by job, best first: every free nano in reach, while each one's draw (build speed x the frame's cost / build time) fits the
    --            budget left, and no more than finish the frame in about a second.  A job that does not fit is skipped and cheaper ones in the
    --            binding resource are tried.  Every nano left over is paused (nc.parked, as PARK did), so nothing builds outside the plan.
    -- Nanos on more important work (raid / defence / energy guard / lift / wind reclaim: NANO priority under ALLOC) and the NC_LAB_NANOS kept
    -- by each T2 air lab are left alone.  Row "[NCA]" every NC_ALLOC_LOG frames: budget, estimated draw, measured eco spend, banks, nanos.
    local ECO_ROLE = nil            -- defID -> { kind, dm, de } (dm / de: metal / energy per second the finished unit adds)
    local function EcoRole(defID)
        if not ECO_ROLE then
            ECO_ROLE = {}
            local wd = UnitDefNames[ROLES.Get("wind")]
            local cap = wd and wd.windGenerator or 25
            local lo, hi = (Game and Game.windMin) or 0, (Game and Game.windMax) or cap
            local function put(role, kind, dm, de)
                local ud = UnitDefNames[ROLES.Get(role)]
                if ud then ECO_ROLE[ud.id] = { kind = kind, dm = dm, de = de - math.max(0, ud.energyUpkeep or 0) } end
            end
            put("mex", "metal", 2.37, 0)
            put("moho", "metal", 9.48 - 2.37, 0)                -- a retrofit: what it adds over the mex it replaces
            put("wind", "energy", 0, math.min(cap, (lo + hi) / 2))
            for _, role in ipairs({ "fusion", "afus" }) do
                local ud = UnitDefNames[ROLES.Get(role)]
                put(role, "energy", 0, ud and ud.energyMake or 0)
            end
            put("lab_t2_air", "lab", 0, 0)
            put("nano", "nano", 0, 0)
            put("storage", "storage", 0, 0)
        end
        return ECO_ROLE[defID]
    end

    local function Alloc(T, nc, frame, res)
        local K, NANO = T.CFG, T.BP.NANO
        local A = nc.alloc or { m = 0, e = 0, n = 0 }
        nc.alloc = A
        local P = nc.plan
        local R = (P and P.R) or K.NC_E_RATIO or 10
        -- energy's price in metal: the plan's 1 / R, moved by how full the two banks are (energy short while metal floats -> energy dearer)
        local fm = (res.metal or 0) / math.max(1, res.metalStorage or 1)
        local fe = (res.energy or 0) / math.max(1, res.energyStorage or 1)
        local tilt = math.max(1 / K.NC_ALLOC_TILT_MAX, math.min(K.NC_ALLOC_TILT_MAX, math.exp(K.NC_ALLOC_TILT * (fm - fe))))
        R = R / tilt
        -- NC_ALLOC_PRICES: what metal, energy and build power are worth right now, in metal, from the game state alone.  Start: energy =
        -- metal income / energy income, BP = metal income / all our build power (what a BP-second spends when everything is used).  Then
        -- every pass each price moves with its excess demand: a resource that stalls (pull over income, bank near empty) gets dearer, one
        -- that floats (bank filling) cheaper; BP gets dearer when neither metal nor energy is short (the banks fill: BP is what binds).
        local PR = nc.prices
        do
            local miS = math.max(1, res.metalIncomeS or res.metalIncome or 1)
            local eiS = math.max(1, res.energyIncomeS or res.energyIncome or 1)
            local function Excess(pull, inc, frac, tgt)
                if frac < tgt then return math.max(-1, math.min(1, (pull - inc) / inc)) * (1 - frac / tgt) end
                return -math.min(1, (frac - tgt) / math.max(0.01, 1 - tgt))
            end
            local xM = Excess(res.metalPullS or res.metalPull or 0, miS, fm, K.NC_ALLOC_MBANK_FRAC)
            local xE = Excess(res.energyPullS or res.energyPull or 0, eiS, fe, K.NC_ALLOC_EBANK)
            local xB = -math.max(xM, xE)
            -- the base prices from the game now (they move as the economy grows): energy = metal income / energy income, BP = metal
            -- income / all our build power; then each is moved by how short it is right now (smoothed over NC_ALLOC_PRICE_TAU seconds)
            local bpAll = 0
            for _, uid in ipairs(UQ.snapshot(T.teamID).ids) do
                local ud = UnitDefs[Spring.GetUnitDefID(uid) or -1]
                if ud and (ud.buildSpeed or 0) > 0 and not Spring.GetUnitIsBeingBuilt(uid) then bpAll = bpAll + ud.buildSpeed end
            end
            if not PR then PR = { xM = xM, xE = xE, xB = xB }; nc.prices = PR end
            local w = math.min(1, (K.NC_ALLOC_EVERY / 30) / K.NC_ALLOC_PRICE_TAU)
            PR.xM = PR.xM + w * (xM - PR.xM)
            PR.xE = PR.xE + w * (xE - PR.xE)
            PR.xB = PR.xB + w * (xB - PR.xB)
            local k = K.NC_ALLOC_PRICE_K
            PR.le, PR.lb = k * (PR.xE - PR.xM), k * (PR.xB - PR.xM)      -- metal is the unit
            PR.pe = miS / eiS * math.exp(PR.le)
            PR.pb = miS / math.max(1, bpAll) * math.exp(PR.lb)
        end
        local want = P and P.want
        local dt = K.NC_ALLOC_EVERY / 30
        -- ── budget ──
        local mi, ei = res.metalIncomeS or res.metalIncome or 0, res.energyIncomeS or res.energyIncome or 0
        local mp, ep = res.metalPullS or res.metalPull or 0, res.energyPullS or res.energyPull or 0
        local share = (T.spineMod and T.spineMod.Share and T.spineMod.Share()) or 0
        local G = T.sg
        local armyPot = (G and G.aPot) or share * mi
        -- pull is demand, not spend: under a stall everyone's pull is over income.  So the eco's part of income (what the army is not
        -- given) goes to the nanos, less what the other eco builders ask for, but they are given at most NC_ALLOC_OTHER of it.
        local armyM = math.min(share * mi, armyPot)
        local ecoM = mi - armyM
        local otherM = math.min(math.max(0, mp - A.m - armyPot), K.NC_ALLOC_OTHER * ecoM)
        local otherE = math.min(math.max(0, ep - A.e), K.NC_ALLOC_OTHER * ei)
        local tau = K.NC_ALLOC_TAU
        local mb = ecoM - otherM + ((res.metal or 0) - K.NC_ALLOC_MBANK_S * mi) / tau
        local eb = ei - otherE + ((res.energy or 0) - K.NC_ALLOC_EBANK * (res.energyStorage or 0)) / tau
        mb, eb = math.max(0, mb), math.max(0, eb)
        -- ── the nanos we may order ──
        local keep = {}
        for _, lab in pairs(nc.labIDs or {}) do
            local d = {}
            for id, n in pairs(nc.nanos) do d[#d + 1] = { id = id, d = (n.x - lab.x) ^ 2 + (n.z - lab.z) ^ 2 } end
            table.sort(d, function(a, b) if a.d ~= b.d then return a.d < b.d end return a.id < b.id end)
            for k = 1, math.min(K.NC_LAB_NANOS or 0, #d) do keep[d[k].id] = true end
        end
        local beingReclaimed = {}
        for id in pairs(nc.reclaiming) do beingReclaimed[id] = true end
        local free, ids, elsewhere = {}, {}, 0
        for id, n in pairs(nc.nanos) do
            if not keep[id] and not beingReclaimed[id] and not Spring.GetUnitIsBeingBuilt(id) and (K.NC_ALLOC_BUDGET or not nc.parked[id]) then
                local a = NANO.Assignment(id)
                -- someone else's order (a sink lab, a hand-off, a clear, a raid ...) is left alone; only our own, PARK's pause or none is ours
                if a and a.prio ~= NANO.PRIO.ALLOC and not (a.mode == "park" and nc.parked[id]) then
                    elsewhere = elsewhere + 1
                    nc.parked[id] = nil
                else
                    free[id] = n; ids[#ids + 1] = id
                end
            end
        end
        table.sort(ids)
        -- ── jobs ──
        local jobs = {}
        local L = nc.L
        for _, b in pairs(nc.blocks) do
            if b.state == "retro" and b.target and b.target ~= "moho" and (b.kind == "wind" or b.kind == "mex") then
                for _, it in ipairs(L.BlockItems(b.kind, b.j, b.r)) do
                    for _, uid in ipairs(Spring.GetUnitsInCylinder(it.x, it.z, 12, T.teamID) or {}) do
                        local ud = UnitDefs[Spring.GetUnitDefID(uid) or -1]
                        if ud and (ud.name == ROLES.Get("wind") or ud.name == ROLES.Get("mex")) and not Spring.GetUnitIsBeingBuilt(uid) then
                            jobs[#jobs + 1] = { id = uid, def = Spring.GetUnitDefID(uid), x = it.x, z = it.z, reclaim = true, score = 1e12, maxN = K.NC_ALLOC_RECLAIM_MAX, dm = 0, de = 0 }
                        end
                    end
                end
            end
        end
        -- a frame's group: its block (building column, block row) or its nano row; groups nearer done go first, so blocks and rows
        -- are finished in turn (the fronts wait on them) instead of every frame in the block creeping along at once
        local rowH, nanoH = L.RowA(1), L.NanoA(1) - L.NanoA(0)
        local function Group(a, c)
            local col, k = L.ColumnAt(c)
            if col == "B" then return "B" .. k .. ":" .. math.floor(a / rowH + 0.5) end
            if col == "N" then return "N" .. k .. ":" .. math.floor((a + 72) / nanoH + 0.5) end
        end
        -- frames a mobile con is building: the con waits on them, so they also hold up its next frame
        local conOn = {}
        if K.NC_ALLOC_CON_WAIT ~= 1 and Spring.GetUnitIsBuilding then
            for _, uid in ipairs(UQ.snapshot(T.teamID).ids) do
                local ud = UnitDefs[Spring.GetUnitDefID(uid) or -1]
                if ud and ud.isBuilder and ud.canMove and not ud.isFactory then
                    local tgt = Spring.GetUnitIsBuilding(uid)
                    if tgt then conOn[tgt] = math.max(conOn[tgt] or 0, (ud.techLevel or ((ud.customParams or {}).techlevel) or 1) + 0) end
                end
            end
        end
        local gDone, gAll = {}, {}
        for _, uid in ipairs(UQ.snapshot(T.teamID).ids) do
            local defID = Spring.GetUnitDefID(uid)
            if defID and EcoRole(defID) then
                local x, _, z = Spring.GetUnitPosition(uid)
                if x then
                    local a, c = L.Local(x, z)
                    local g = c and c >= 0 and c <= L.width and Group(a, c)
                    if g then
                        gAll[g] = (gAll[g] or 0) + 1
                        local being, prog = Spring.GetUnitIsBeingBuilt(uid)
                        gDone[g] = (gDone[g] or 0) + (being and (prog or 0) or 1)
                    end
                end
            end
        end
        for _, uid in ipairs(UQ.snapshot(T.teamID).ids) do
            local defID = Spring.GetUnitDefID(uid)
            local role = defID and EcoRole(defID)
            if role then
                local being, prog = Spring.GetUnitIsBeingBuilt(uid)
                if being then
                    local x, _, z = Spring.GetUnitPosition(uid)
                    local a, c
                    if x then a, c = L.Local(x, z) end
                    if c and c >= 0 and c <= L.width then
                        local ud = UnitDefs[defID]
                        local bt = math.max(1, ud.buildTime or 1)
                        local left = 1 - (prog or 0)
                        local score
                        if role.kind == "lab" then score = 1e9
                        elseif role.kind == "nano" and K.NC_ALLOC_PRICES then
                            local pe, pb = PR.pe, PR.pb
                            score = (ud.buildSpeed or 0) * pb / math.max(1e-6, left * ((ud.metalCost or 0) + (ud.energyCost or 0) * pe + bt * pb))
                        elseif role.kind == "nano" then score = K.NC_ALLOC_NANO_SCORE
                        elseif role.kind == "storage" then score = 0
                        elseif K.NC_ALLOC_PRICES then
                            local pe, pb = PR.pe, PR.pb
                            local gain = role.dm + role.de * pe
                            local cost = left * ((ud.metalCost or 0) + (ud.energyCost or 0) * pe + bt * pb)
                            score = gain / math.max(1e-6, cost)
                        else
                            local cost = left * ((ud.metalCost or 0) + (ud.energyCost or 0) / R)
                            score = (role.dm + role.de / R) / math.max(1, cost)
                            if want and role.kind == want then score = score * K.NC_ALLOC_WANT end
                        end
                        if conOn[uid] and score > 0 and score < 1e8 then score = score * K.NC_ALLOC_CON_WAIT end
                        local g = Group(a, c)
                        if g and score > 0 and score < 1e8 then score = score * (1 + K.NC_ALLOC_GROUP * (gDone[g] or 0) / math.max(1, gAll[g] or 1)) end
                        jobs[#jobs + 1] = { id = uid, def = defID, x = x, z = z, score = score, kind = role.kind,
                                            mc = (ud.metalCost or 0) / bt, ec = (ud.energyCost or 0) / bt, left = left * bt }
                    end
                end
            end
        end
        if K.NC_ALLOC_NEED_ONLY or K.NC_ALLOC_EMPTY then
            local needNow, keepJ = NeedType(res), {}
            for _, j in ipairs(jobs) do
                if not K.NC_ALLOC_EMPTY and (j.reclaim or j.kind == "lab" or j.kind == needNow) then keepJ[#keepJ + 1] = j end
            end
            jobs = keepJ
        end
        table.sort(jobs, function(a, b) if a.score ~= b.score then return a.score > b.score end return a.id < b.id end)
        -- ── assign ──
        local useM, useE, taken, nJob = 0, 0, {}, 0
        local need = NeedType(res)
        local top = {}                  -- nanos on a frame of the needed kind (or a lab): PARK leaves them alone, as it does FOCUS's
        nc.allocTop = top
        local by = {}
        local function Order(id, job)
            local a = NANO.Assignment(id)
            if a and a.prio == NANO.PRIO.ALLOC and a.target == job.id then return true end
            if a and a.prio >= NANO.PRIO.ALLOC then NANO.Release(id) end
            nc.parked[id] = nil
            if job.reclaim then return NANO.Reclaim(NANO.PRIO.ALLOC, id, job.id) end
            return NANO.Assist(NANO.PRIO.ALLOC, id, job.id)
        end
        if K.NC_ALLOC_NANOFIRST then
            -- every nano takes the best job in ITS reach that still has room: BP spreads over the block like the stock behaviour, ordered
            local bsOf = {}
            for _, id in ipairs(ids) do
                local n = free[id]
                local bs = bsOf[id] or (UnitDefs[Spring.GetUnitDefID(id) or -1] or {}).buildSpeed or 200
                for _, job in ipairs(jobs) do
                    job.got = job.got or 0
                    local maxN = job.maxN or math.max(1, math.ceil(job.left / (bs * K.NC_ALLOC_FINISH_S)))
                    if job.got < maxN and Reach(job.def, n.x - job.x, n.z - job.z) then
                        local dm, de = (job.mc or 0) * bs, (job.ec or 0) * bs
                        if not (K.NC_ALLOC_BUDGET and (useM + dm > mb + 1e-6 or useE + de > eb + 1e-6)) and Order(id, job) then
                            taken[id] = true
                            if K.NC_ALLOC_SHIELD and (job.kind == need or job.kind == "lab") and (K.NC_ALLOC_HIGH_ALL or job.got < K.NC_FOCUS_MAX) then top[id] = true end
                            useM, useE, job.got = useM + dm, useE + de, job.got + 1
                            if job.got == 1 then nJob = nJob + 1 end
                            local k = job.reclaim and "reclaim" or job.kind
                            by[k] = (by[k] or 0) + 1
                            break
                        end
                    end
                end
            end
        end
        for _, job in ipairs(K.NC_ALLOC_NANOFIRST and {} or jobs) do
            local cands = {}
            for _, id in ipairs(ids) do
                if not taken[id] then
                    local n = free[id]
                    local dx, dz = n.x - job.x, n.z - job.z
                    if Reach(job.def, dx, dz) then cands[#cands + 1] = { id = id, d = dx * dx + dz * dz } end
                end
            end
            if #cands > 0 then
                table.sort(cands, function(a, b) if a.d ~= b.d then return a.d < b.d end return a.id < b.id end)
                local bs = (UnitDefs[Spring.GetUnitDefID(cands[1].id) or -1] or {}).buildSpeed or 200
                local maxN = job.maxN or math.max(1, math.ceil(job.left / (bs * K.NC_ALLOC_FINISH_S)))
                local dm, de = (job.mc or 0) * bs, (job.ec or 0) * bs
                local got = 0
                for _, cnd in ipairs(cands) do
                    if got >= maxN then break end
                    if K.NC_ALLOC_BUDGET and (useM + dm > mb + 1e-6 or useE + de > eb + 1e-6) then break end
                    if Order(cnd.id, job) then
                        taken[cnd.id] = true
                        if K.NC_ALLOC_SHIELD and (job.kind == need or job.kind == "lab") and (K.NC_ALLOC_HIGH_ALL or got < K.NC_FOCUS_MAX) then top[cnd.id] = true end
                        useM, useE, got = useM + dm, useE + de, got + 1
                    end
                end
                if got > 0 then
                    nJob = nJob + 1
                    local k = job.reclaim and "reclaim" or job.kind
                    by[k] = (by[k] or 0) + got
                end
            end
        end
        -- HIGH builder priority, as FOCUS gave it: the nanos on the needed kind are paid first in a stall
        if K.NC_FOCUS_HIGH then
            nc.allocHigh = nc.allocHigh or {}
            for id in pairs(nc.allocHigh) do
                if not top[id] then nc.allocHigh[id] = nil; SetHigh(id, false) end
            end
            for id in pairs(top) do
                if not nc.allocHigh[id] then nc.allocHigh[id] = true; SetHigh(id, true) end
            end
        end
        local parked = 0
        for _, id in ipairs(ids) do
            if not taken[id] and not K.NC_ALLOC_BUDGET then
                -- no job in reach: back to the stock behaviour (it assists whatever is nearest)
                local a = NANO.Assignment(id)
                if a and a.prio == NANO.PRIO.ALLOC then NANO.Release(id) end
                parked = parked + 1
            elseif not taken[id] then
                local a = NANO.Assignment(id)
                if not (a and a.mode == "park") then
                    if a and a.prio >= NANO.PRIO.ALLOC then NANO.Release(id) end
                    if NANO.Park(NANO.PRIO.SPINE, id) then nc.parked[id] = true end
                else nc.parked[id] = true end
                parked = parked + 1
            end
        end
        -- the estimate is what the nanos would pull unstalled (it is compared with pull above)
        A.m, A.e, A.mb, A.eb, A.n, A.parked, A.jobs = useM, useE, mb, eb, #ids - parked, parked, nJob
        A.nJobs = #jobs
        if frame - (A.logF or -1e9) >= K.NC_ALLOC_LOG then
            A.logF = frame
            local idleT, idleD = 0, 0
            for _, id in ipairs(ids) do
                local q = Spring.GetUnitCommands and Spring.GetUnitCommands(id, 1)
                if q and #q == 0 then if taken[id] then idleT = idleT + 1 else idleD = idleD + 1 end end
            end
            if PR then
                Spring.Echo(string.format("[NCA] %s prices (metal = 1): energy %.4f (x%.2f of income ratio), BP %.4f (x%.2f) | excess demand M %+.2f E %+.2f BP %+.2f",
                    Clock(frame), PR.pe, math.exp(PR.le), PR.pb, math.exp(PR.lb), PR.xM, PR.xE, PR.xB))
            end
            local parts = {}
            for k, v in pairs(by) do parts[#parts + 1] = k .. " " .. v end
            table.sort(parts)
            local F = nc.forecast
            Spring.Echo(string.format("[NCA] %s budget M %.0f E %.0f (inc %.0f / %.0f, army %.0f, other M %.0f E %.0f) | nanos draw M %.0f E %.0f | eco spend measured %.0f m/s | banks M %.0f E %.0f/%.0f | nanos %d on %d of %d jobs (%s), %s %d, elsewhere %d, kept %d, army-parked %d of %d, want %s R %.1f",
                Clock(frame), mb, eb, mi, ei, armyM, otherM, otherE, useM, useE, F and F.spend or -1, res.metal or 0, res.energy or 0, res.energyStorage or 0,
                #ids - parked, nJob, #jobs, table.concat(parts, ", "), K.NC_ALLOC_BUDGET and "paused" or "default", parked, elsewhere, (function() local k = 0; for _ in pairs(keep) do k = k + 1 end; return k end)(),
                (function() local k = 0; for _ in pairs(nc.parked) do k = k + 1 end; return k end)(), (function() local k = 0; for _ in pairs(nc.nanos) do k = k + 1 end; return k end)(),
                tostring(want), R))
        end
    end

    -- nursery blocks (any state) and whether the sink wants another (nc.nurseryWant, set by sink_lift.lua)
    function X.NcNurseryCount(nc)
        local n = 0
        for _, b in pairs(nc.blocks) do if b.kind == "nursery" then n = n + 1 end end
        return n
    end
    function X.NcNurseryWanted(nc) return (nc.nurseryWant or 0) > X.NcNurseryCount(nc) end

    function X.NcNanos(T, nc, frame, res)
        local K = T.CFG
        if K.NC_ALLOC then
            if not K.NC_ALLOC_BUDGET and frame % 60 == 0 then Park(T, nc, frame, res) end
            if frame % K.NC_ALLOC_EVERY == 0 then Alloc(T, nc, frame, res) end
            if frame % 900 >= 15 and frame % 900 < 30 and nc.alloc and nc.alloc.midF ~= frame - frame % 900 then
                nc.alloc.midF = frame - frame % 900
                -- half a pass after the orders: how many block nanos stand with an empty queue (finished their frame, nothing next)
                local idle, act, n = 0, 0, 0
                for id in pairs(nc.nanos) do
                    if not nc.parked[id] then
                        n = n + 1
                        local q = Spring.GetUnitCommands and Spring.GetUnitCommands(id, 1)
                        if q and #q == 0 then idle = idle + 1 end
                    end
                end
                Spring.Echo(string.format("[NCA] %s mid-pass: %d of %d unparked block nanos have an empty queue", Clock(frame), idle, n))
            end
        else
            if K.NC_FOCUS and frame % 30 == 0 then Focus(T, nc, frame, res) end
            if frame % 60 == 0 then Park(T, nc, frame, res) end
        end
        local cm = T.WG and T.WG.CapMode
        if K.NC_RECLAIM_NANOS and (nc.t2 or (cm and cm.on)) and frame % 300 == 0 then Reclaim(T, nc, frame) end
    end
end

return M
