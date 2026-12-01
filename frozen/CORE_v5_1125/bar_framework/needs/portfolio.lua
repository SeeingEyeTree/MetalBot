-- bar_framework/needs/portfolio.lua -- the flow of army spending: mass first, then a ladder over mass / bombing / heavy push, Dragons at the end
-- (2026-11-27, called from needs.lua's Tick).
--
-- User 2026-11-27: "It all goes to mass until mass has enough to fill with brutes, you still need to have the floor of figs ... then once the mass need
-- can be met the spine can try and spend the extra on a t1 bombing run, the least figs that it needs and then a bank of 60 t1 bombers ... If the
-- bombing run goes well it tries to follow up with another wave of bombers if it goes poorly it stops trying to make bombers and starts spending extra
-- metal on a heavy push, it still needs to keep up the heavy push at 100 units, of the highest tier, same way as mass ... After it meets heavy push at
-- 100 sumos it upgrades mass to tigers, after tigers it builds up a t2 bombing run.  You are looping through the 3 different types of problems and
-- upgrading them as the eco allows with a slight bias towards what is working, and what might work ... Everything is always there once mass is done.
-- The fig floor also needs to stay."  (+ "Shiva can be heavy t3"; "Demons can be added into mass but ... dragons ... are the best end game";
-- "size the bombing run based on income", T2 at least 30.)
-- Thin margins (memory feedback-every-metal-solves-a-problem): every class asks only what its need costs; what nobody needs goes back to mass.
--
-- Step(c) -> plan.  c = { frame, rate (army m/s), income, bank, H, byCat, LabCost(defID), Count(defID), CatCount(cat), Dmass (smoothed missing raiders),
--                        massTarget, goal (mb.goal: tags, enemyFighters, ourFighters, bombers), bomb (mb.bomb: waves, lastRatio), pushTrade }
-- plan = { step, mass = { frac, rows, mix }, heavy = { frac, rows, mix } | nil, parts = { { defID, frac, cls } ... }, info = {...} }
-- (frac = share of the army spend)
local MASS = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/needs/mass.lua")

local M = {}
M.CFG = {
    HEAVY_N       = 100,
    HEAVY_FLOOR   = 0.1,        -- at its target the heavy push still replaces losses (this share of HEAVY_N solved for)
    WAVE_MIN      = { 60, 30 }, -- bombers in a wave, T1 (Whirlwinds) / T2 (Hailstorms) ...
    WAVE_INCOME_S = 15,         -- ... or this many seconds of income in bombers, whichever is more (fixed when the bank starts)
    GOOD_RATIO    = 1.0,        -- a wave that killed at least its own value went well
    PAUSE_MAX_S   = 360,        -- a paused bombing run tries again after this at the latest ...
    PAUSE_DROP    = 0.3,        -- ... or once the enemy's fighters fell this much from the wave's, or its AA changed (heavy_aa off / no_aa on)
    AIR_RATIO     = 1.5,        -- the escort: our fighters >= this x the enemy's (the goal system's rule)
    W_MIN = 0.5, W_MAX = 2.0,   -- the results' multiplier range
    TRADE_MIN     = 400,        -- the push's trade counts once this much value changed hands in the window
    BIAS = { no_aa = 1.5, heavy_aa = 0.5, heavy_army = 1.5, t1_spam = 1.5 },
    MASS_UP_FRAC  = 0.25,       -- "after Tigers": step 3 needs this share of the mass target alive AT the cap level (Tigers), not only "met"
    OWN_WAVE_FRAC = 0.5,        -- a bomb_run wave counts as the bombing run's only with >= this share of the bank's bombers (game 5, 2026-11-27:
                                -- bomb_run's own 6-bomber waves were read as the bank's results and paused it three times)
    CHANGE_HOLD_S = 60,         -- the enemy's air / AA change must hold this long to end a pause (game 5: the tags flickered, pauses ended in 2-4 s)
    INCOME_TAU_S  = 60,         -- the wave is sized on income smoothed this long (game 5: 69 -> 496 Whirlwinds on income spikes)
    DECOYS_PER_LAB = 16,        -- decoy commanders the dragon class keeps per standing Dragon lab (user 2026-11-27: "build the decoy commanders as well for the
    DECOY_FRAC     = 0.35,      -- sink labs"; at most this share of the dragon class goes to them)
    CAP_UP_FRAC   = 0.8,        -- (2026-11-27, user: "when it is near unit cap it tries to start making the higher tier units") at this share of the unit cap
                                -- mass stops chasing its count (losses only) and may climb to its top tier; the heavy push buys only its top tier
    STEP_MIN_S    = 60,         -- (2026-11-27, user: "I never saw any tigers or a t2 bombing run or it getting past sumos and it had the metal") a float
                                -- (FLOAT_S / FLOAT_HOLD_S / FLOAT_MIN_INCOME below) moves the ladder one step up, at most once per STEP_MIN_S; the
                                -- dragons come only at its end, so a float buys the next tier first
    FLOAT_MIN_INCOME = 500,     -- no float-Dragons below this income (eco_sim 2026-11-27: the opening's bank is "30 s of income" at 20 m/s; the old sink: 500)
    FLOAT_S       = 30,         -- dragons before the ladder's end: the bank holds more than this many seconds of income ...
    FLOAT_HOLD_S  = 30,         -- ... for this long (the labs cannot spend it)
}

local S = { step = 0, bomb = { state = "build", tier = 1 }, floatF = nil, ladderLog = {} }

local function Clock(f) return string.format("%d:%02d", math.floor(f / 1800), math.floor(f / 30) % 60) end
local function Cut(rows, cap) local out = {}; for _, r in ipairs(rows or {}) do if (r.q or 1) <= cap then out[#out + 1] = r end end; return out end
local function FillCost(rows, D, LabCost)
    local top = rows[#rows]
    if not top or D <= 0 then return 0 end
    return D * top.cost + LabCost(top.defID)
end
local function Clamp(x, a, b) return math.max(a, math.min(b, x)) end

local function Ladder(frame, to, why)
    if S.step >= to then return end
    S.step, S.stepF = to, frame
    Spring.Echo(string.format("[NEED] %s ladder step %d: %s", Clock(frame), to, why))
end

function M.Step(c)
    local C = M.CFG
    local frame, rate, H = c.frame, math.max(1, c.rate or 0), c.H
    local B = rate * H
    local plan = { step = S.step, parts = {}, info = {} }
    local dtS = S.lastF and (frame - S.lastF) / 30 or 0
    S.lastF = frame
    local ki = dtS > 0 and math.exp(-dtS / C.INCOME_TAU_S) or 0
    S.incSm = S.incSm and (S.incSm * ki + (c.income or 0) * (1 - ki)) or (c.income or 0)
    local tags = (c.goal and c.goal.tags) or {}

    -- ── mass, at its cap ──
    local massCap = (S.step >= 4 and 4) or (S.step >= 2 and 3) or 2
    local capTight = (c.capFrac or 0) >= C.CAP_UP_FRAC
    if capTight then
        -- one level above the ladder's cap, not the top (game 9, 2026-11-27: the top was Demons -- a gantry and a T2 con to place it, the slowest chain;
        -- 6 gantries planned, none stood, and the T1 plants filled the cap with Incisors meanwhile)
        massCap = math.min(#(c.byCat.raider or {}), massCap + 1)
        if not S.capLogged then S.capLogged = true; Spring.Echo(string.format("[NEED] %s unit cap %.0f%% full: mass replaces losses only and climbs to its top tier, the heavy push buys its top tier", Clock(frame), 100 * (c.capFrac or 0))) end
    elseif S.capLogged and (c.capFrac or 0) < C.CAP_UP_FRAC - 0.05 then S.capLogged = nil end
    local mrows = Cut(c.byCat.raider, massCap)
    local Dm = math.max(0, c.Dmass or 0)
    if capTight then Dm = math.min(Dm, c.Dfloor or Dm) end
    local mFill = FillCost(mrows, Dm, c.LabCost)
    local massMet = B >= mFill
    local massFrac = massMet and (mFill / B) or 1
    -- ladder: mass met at Brutes -> step 1; met at Tigers (step 2) -> step 3
    if massMet and S.step == 0 then Ladder(frame, 1, "mass can be filled with Brutes: the bombing run and the heavy push start on the extra") end
    local topM = mrows[#mrows]
    if massMet and S.step == 2 and massCap == 3 and topM and c.Count(topM.defID) >= C.MASS_UP_FRAC * (c.massTarget or 500) then
        Ladder(frame, 3, string.format("mass has %d Tigers: a T2 bombing run", c.Count(topM.defID)))
    end
    local extra = 1 - massFrac
    -- THE METAL IS THERE: a float the labs cannot spend moves the ladder up one step (Tigers, the T2 bombing run, Demons / Shivas / Dragons)
    local floating = (c.income or 0) >= C.FLOAT_MIN_INCOME and (c.bank or 0) > C.FLOAT_S * math.max(1, c.income or 0)
    if floating then S.floatF = S.floatF or frame else S.floatF = nil end
    local floatOn = S.floatF and frame - S.floatF >= C.FLOAT_HOLD_S * 30
    if floatOn and S.step < 4 and frame - (S.stepF or -1e9) >= C.STEP_MIN_S * 30 then
        local names = { "mass can be filled with Brutes", "mass to Tigers", "a T2 bombing run", "Demons, Shivas and Dragons" }
        Ladder(frame, S.step + 1, string.format("metal floats (%.0f banked at %.0f m/s): %s", c.bank or 0, c.income or 0, names[S.step + 1]))
        S.floatF = frame                    -- (the next step needs the float to hold again)
        if S.step == 3 then S.bomb.state, S.bomb.W = "build", nil end    -- (the T2 run starts now)
        if S.step == 4 then S.bomb.t2Waves = math.max(S.bomb.t2Waves or 0, 1) end
    end

    -- ── the classes on the extra ──
    local classes = {}
    if S.step >= 1 then
        -- heavy push: count first, quality as its share allows, up to its cap
        local hCap = S.step >= 4 and 3 or 2         -- (near the cap: its top level within this cap, below -- not a new tier: game 9's Shivas dropped the Sumos' lab)
        local hrows = Cut(c.byCat.heavy, hCap)
        local hAlive = c.CatCount("heavy")
        local Dh = math.max(C.HEAVY_N - hAlive, math.ceil(C.HEAVY_FLOOR * C.HEAVY_N))
        -- (the count is there: the push's need becomes HEAVY_N at its TOP level -- the user's "100 sumos"; the low ones die in the pushes and are
        -- replaced at the top.  eco_sim 2026-11-27: with the count alone 100 Pounders stood and the Sumos never came)
        local hTop = hrows[#hrows]
        if (hAlive >= C.HEAVY_N or capTight) and hTop then
            local atTop = c.Count(hTop.defID)
            Dh = math.max(math.ceil(C.HEAVY_FLOOR * C.HEAVY_N), C.HEAVY_N - atTop)
            hrows = { hTop }
        end
        local sumo = c.byCat.heavy and c.byCat.heavy[2]
        if S.step == 1 and sumo and c.Count(sumo.defID) >= C.HEAVY_N then Ladder(frame, 2, string.format("the heavy push has %d Sumos: mass goes to Tigers", C.HEAVY_N)) end
        local hw = 1
        if tags.t1_spam then hw = hw * C.BIAS.t1_spam end
        local pt = c.pushTrade
        if pt and (pt.killed or 0) + (pt.lost or 0) >= C.TRADE_MIN then hw = hw * Clamp((pt.killed or 0) / math.max(1, pt.lost or 0), C.W_MIN, C.W_MAX) end
        classes[#classes + 1] = { key = "heavy", w = hw, req = FillCost(hrows, Dh, c.LabCost) / B, rows = hrows, D = Dh, alive = hAlive }

        -- the bombing run: the escort, then the bank; a wave's result decides the next
        local bs = S.bomb
        local tier = S.step >= 3 and 2 or 1
        if bs.tier ~= tier and bs.state == "build" then bs.tier, bs.W = tier, nil end
        local brow = c.byCat.bomber and c.byCat.bomber[bs.tier]
        local sum = c.bomb or {}
        -- a wave ended (bomb_run's wave count rose): read its result
        if (sum.waves or 0) > (bs.waves0 or 0) then
            bs.waves0 = sum.waves
            if bs.W and (sum.lastBombers or 0) < C.OWN_WAVE_FRAC * bs.W then
                Spring.Echo(string.format("[NEED] %s bombing run: a wave of %d bombers flew -- not the bank's (%d), its result does not count",
                    Clock(frame), sum.lastBombers or 0, bs.W))
            elseif bs.W then
                local r = sum.lastRatio or 0
                bs.lastRatio = r
                if bs.tier == 2 then bs.t2Waves = (bs.t2Waves or 0) + 1 end
                if r >= C.GOOD_RATIO then
                    bs.state, bs.W = "build", nil
                    Spring.Echo(string.format("[NEED] %s bombing run: the wave killed %.2fx its value -- another wave", Clock(frame), r))
                else
                    bs.state, bs.W = "paused", nil
                    bs.pausedF, bs.ef0, bs.tags0 = frame, (c.goal and c.goal.enemyFighters) or 0, { heavy_aa = tags.heavy_aa, no_aa = tags.no_aa }
                    Spring.Echo(string.format("[NEED] %s bombing run: the wave killed only %.2fx its value -- paused until the enemy's air / AA changes (%ds at most); the extra goes to the heavy push",
                        Clock(frame), r, C.PAUSE_MAX_S))
                end
            end
        end
        if (bs.t2Waves or 0) >= 1 then Ladder(frame, 4, "the T2 bombing run has flown: mass may take Demons, the heavy push Shivas, and Dragons start") end
        if bs.state == "paused" then
            local ef = (c.goal and c.goal.enemyFighters) or 0
            local now = ef <= (1 - C.PAUSE_DROP) * (bs.ef0 or 0) and (bs.ef0 or 0) > 0
                        or (bs.tags0.heavy_aa and not tags.heavy_aa) or (not bs.tags0.no_aa and tags.no_aa)
            if now then bs.changeF = bs.changeF or frame else bs.changeF = nil end
            local changed = bs.changeF ~= nil and frame - bs.changeF >= C.CHANGE_HOLD_S * 30
            if changed or frame - bs.pausedF >= C.PAUSE_MAX_S * 30 then
                bs.changeF = nil
                bs.state, bs.W = "build", nil
                Spring.Echo(string.format("[NEED] %s bombing run: %s -- one more try", Clock(frame), changed and "the enemy's air / AA changed" or "the pause is over"))
            end
        end
        if bs.state == "build" and brow then
            if not bs.W then
                bs.W = math.max(C.WAVE_MIN[bs.tier] or 30, math.ceil(C.WAVE_INCOME_S * S.incSm / math.max(1, brow.cost)))
                Spring.Echo(string.format("[NEED] %s bombing run: a T%d wave of %d %s (by income %.0f, smoothed)", Clock(frame), bs.tier, bs.W, UnitDefs[brow.defID].name, S.incSm))
            end
            local g = c.goal or {}
            local escort = math.max(0, C.AIR_RATIO * (g.enemyFighters or 0) - (g.ourFighters or 0))
            local have = c.Count(brow.defID)
            local need = escort + math.max(0, bs.W - have) * brow.cost
            local bw = 1
            if tags.no_aa and not tags.fighters then bw = bw * C.BIAS.no_aa end
            if tags.heavy_aa then bw = bw * C.BIAS.heavy_aa end
            if tags.heavy_army then bw = bw * C.BIAS.heavy_army end
            if bs.lastRatio then bw = bw * Clamp(bs.lastRatio, C.W_MIN, C.W_MAX) end
            classes[#classes + 1] = { key = "bomb", w = bw, req = need / B, escort = escort, bomberVal = math.max(0, bs.W - have) * brow.cost,
                                      brow = brow, have = have }
        end
    end
    -- dragons: the ladder's end (a float before it moves the ladder instead, above)
    local drow = c.byCat.dragon and c.byCat.dragon[1]
    if drow and S.step >= 4 then
        local req = 1
        classes[#classes + 1] = { key = "dragon", w = 1, req = req, drow = drow }
    end

    -- ── split the extra by weight, no class past what its need costs (water-filling); the rest back to mass ──
    local left, open = extra, {}
    for _, k in ipairs(classes) do k.got = 0; if k.req > 0 and k.w > 0 then open[#open + 1] = k end end
    for _ = 1, 4 do
        if left <= 1e-6 or #open == 0 then break end
        local ws = 0
        for _, k in ipairs(open) do ws = ws + k.w end
        local nextOpen, used = {}, 0
        for _, k in ipairs(open) do
            local give = left * k.w / ws
            if k.got + give >= k.req then used = used + (k.req - k.got); k.got = k.req
            else k.got = k.got + give; used = used + give; nextOpen[#nextOpen + 1] = k end
        end
        left = left - used
        open = nextOpen
    end
    massFrac = massFrac + math.max(0, left)

    -- ── the plan ──
    plan.mass = { frac = massFrac, rows = mrows, mix = MASS.Solve(mrows, math.max(1, Dm), massFrac * B, c.LabCost), met = massMet, cap = massCap }
    for _, k in ipairs(classes) do
        if k.key == "heavy" and k.got > 0 then
            plan.heavy = { frac = k.got, rows = k.rows, mix = MASS.Solve(k.rows, k.D, k.got * B, c.LabCost) }
        elseif k.key == "bomb" and k.got > 0 then
            local tot = k.escort + k.bomberVal
            local fr = c.byCat.fighter and c.byCat.fighter[1]
            if fr and k.escort > 0 then plan.parts[#plan.parts + 1] = { defID = fr.defID, frac = k.got * k.escort / tot, cls = "escort" } end
            if k.bomberVal > 0 then plan.parts[#plan.parts + 1] = { defID = k.brow.defID, frac = k.got * k.bomberVal / tot, cls = "bomb" } end
        elseif k.key == "dragon" and k.got > 0 then
            -- the decoys first take what the standing Dragon labs' missing decoys cost (at most DECOY_FRAC of the class), the Dragons the rest
            local dec = c.byCat.decoy and c.byCat.decoy[1]
            local dfrac = 0
            if dec and (c.dragonLabs or 0) > 0 then
                local miss = math.max(0, C.DECOYS_PER_LAB * c.dragonLabs - c.Count(dec.defID))
                dfrac = math.min(k.got * C.DECOY_FRAC, miss * dec.cost / B)
                if dfrac > 0 then plan.parts[#plan.parts + 1] = { defID = dec.defID, frac = dfrac, cls = "decoy" } end
            end
            plan.parts[#plan.parts + 1] = { defID = k.drow.defID, frac = k.got - dfrac, cls = "dragon" }
        end
    end
    plan.step = S.step
    plan.info = { classes = classes, extra = extra, massMet = massMet, massCap = massCap, bomb = S.bomb, floatOn = floatOn, capTight = capTight }
    return plan
end

-- the bank bomb_run holds for (unit_runtime raises the goal's BombPlan need to it), nil while not banking
function M.BombWave()
    local bs = S.bomb
    return (S.step >= 1 and bs.state == "build" and bs.W) or nil
end

function M.Describe(plan)
    local p = {}
    for _, k in ipairs(plan.info.classes or {}) do
        local extra = ""
        if k.key == "bomb" then extra = string.format(" T%d wave %s have %d escort %.0f", S.bomb.tier, tostring(S.bomb.W), k.have or 0, k.escort or 0)
        elseif k.key == "heavy" then extra = string.format(" alive %d", k.alive or 0) end
        p[#p + 1] = string.format("%s w%.2f req %.0f%% got %.0f%%%s", k.key, k.w, 100 * k.req, 100 * (k.got or 0), extra)
    end
    return string.format("step %d, mass cap %d %s %.0f%%, bomb %s%s | %s", plan.step, plan.info.massCap, plan.info.massMet and "met" or "filling",
        100 * plan.mass.frac, S.bomb.state, S.bomb.lastRatio and string.format(" (last %.2fx)", S.bomb.lastRatio) or "",
        #p > 0 and table.concat(p, "; ") or "-")
end

return M
