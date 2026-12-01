-- Seed tool (2026-11-22, a first guess made from the raid stances -- rewrite freely).  Format: tools/README.md.
local M = {}
M.name = "incisor_raid"
M.desc = [=[A fast pack of Incisors that runs past the enemy army to kill mexes, winds and cons.]=]
M.control = [=[Path round the enemy army, hit the softest eco first, leave as soon as anything armed turns up. Never fight an army.]=]
M.targets = { "eco", "reclaim" }
M.budget = { min = 600, max = 4000 }
M.pros = { "Fastest T1 ground unit: gets to eco before the defence", "Cheap: losing it costs little" }
M.cons = { "Paper armour: dies to any turret or Pounder", "Useless against an army" }
M.good_vs = {
    { ref = "tag:no_aa", note = "an eco block guarded by a few slow units" },
}
M.bad_vs = {
    { ref = "tag:static_defence", note = "LLTs outrange and outlast it" },
    { ref = "tool:pounder_wall", note = "Pounder splash kills a pack" },
}
M.units = {
    { n = "corgator", share = 1.0, note = [=[Incisor]=], behaviors = { "gator_raid" } },
}
return M
