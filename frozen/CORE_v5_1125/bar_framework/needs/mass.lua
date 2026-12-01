-- bar_framework/needs/mass.lua -- the mass need's mix: COUNT first, quality second (2026-11-26).
--
-- User 2026-11-26: "The most important part is getting many units on the field, getting better ones is secondary ... you get up to 300 gators,
-- and then see with my budget I could buy brutes to fill the last 200.  Give it like 120 second horizon.  It is only as it gets closer to the
-- number of units wanted where it can start making higher quality ones."
--
-- Solve(rows, D, B, labCost) -> { [defID] = n }, the units to add over the horizon:
--   rows     the raider category, q ascending (categories.lua ByCat: defID, cost, q)
--   D        how many raiders are missing (target - alive - in production); at least `floor` (losses keep being replaced at D = 0)
--   B        metal the mass need can spend over the horizon
--   labCost  function(defID) -> extra metal needed before this unit can be made at all (its lab, and the lab's enablers), 0 if a lab stands
-- All D start as q1.  The metal left upgrades them one LEVEL at a time: as many as it pays for go q1 -> q2; only once all D are q2 does the rest
-- go q2 -> q3, and so on.  A level whose lab is missing first pays that lab once (the user: the gate is "can it fill the target in time", not income).
-- When even all-q1 does not fit in B, it is all q1 (count first).
local M = {}

function M.Solve(rows, D, B, labCost)
    local out = {}
    if not rows or #rows == 0 or D <= 0 then return out, 1 end
    local base = rows[1]
    out[base.defID] = D
    local left = B - D * base.cost
    local top = 1
    if left <= 0 then return out, top end
    local cur = 1                     -- every unit is at least this level
    local atCur = D                   -- how many are at level `cur` (the rest are already one level up)
    for k = 2, #rows do
        local lo, hi = rows[cur], rows[k]
        local step = hi.cost - lo.cost
        local lab = labCost and labCost(hi.defID) or 0
        if left <= lab or step <= 0 then break end
        local n = math.min(atCur, math.floor((left - lab) / step))
        if n <= 0 then break end
        left = left - lab - n * step
        out[lo.defID] = out[lo.defID] - n
        if out[lo.defID] <= 0 then out[lo.defID] = nil end
        out[hi.defID] = (out[hi.defID] or 0) + n
        top = k
        if n < atCur then break end    -- the metal ran out inside this level: no unit goes further
        cur, atCur = k, n
    end
    return out, top
end

-- The mix as value shares (what strategy's pick rule needs): { [defID] = share of the mass spend }, summing to 1.
function M.Shares(rows, mix)
    local byDef, sum = {}, 0
    for _, r in ipairs(rows) do byDef[r.defID] = r end
    local out = {}
    for d, n in pairs(mix) do
        local v = n * (byDef[d] and byDef[d].cost or 0)
        if v > 0 then out[d] = v; sum = sum + v end
    end
    if sum > 0 then for d, v in pairs(out) do out[d] = v / sum end end
    return out
end

return M
