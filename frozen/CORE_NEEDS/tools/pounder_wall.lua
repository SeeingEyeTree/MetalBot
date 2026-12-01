-- Seed tool (2026-11-22, a first guess made from the area-defence walls -- rewrite freely).  Format: tools/README.md.
local M = {}
M.name = "pounder_wall"
M.desc = [=[A wall of Pounders in front of our eco: splash that breaks raids of cheap units.]=]
M.control = [=[MOVE onto a line in front of what it guards (never FIGHT: raiders walk past). Hold; chase only inside the eco.]=]
M.targets = { "home" }
M.budget = { min = 600, max = 5000 }
M.pros = { "Splash kills packs of cheap raiders", "Long enough range to hold a line" }
M.cons = { "Slow: cannot catch a raid that goes round it", "No anti-air" }
M.good_vs = {
    { ref = "tool:incisor_raid", note = "the splash kills a pack" },
    { ref = "tag:t1_spam", note = "" },
}
M.bad_vs = {
    { ref = "tag:air_to_ground", note = "no AA" },
    { ref = "tag:heavy_army", note = "" },
}
M.units = {
    { n = "corlevlr", share = 1.0, note = [=[Pounder]=] },
}
return M
