-- Seed tool (2026-11-22, a first guess made from the stop element + t2 stances -- rewrite freely).  Format: tools/README.md.
local M = {}
M.name = "tzar_push"
M.desc = [=[T2 heavy push: Tzars in front with Lashers behind for AA.]=]
M.control = [=[Slow units set the pace; Lashers stay behind the Tzars and kite.]=]
M.targets = { "labs", "commander", "army" }
M.budget = { min = 5000, max = 30000 }
M.pros = { "Beats T1 armies and light turrets head on", "Lashers give it some AA" }
M.cons = { "Slow: the enemy sees it coming and can trade eco for it", "Expensive: a lost push sets us back" }
M.good_vs = {
    { ref = "tool:brute_blob", note = "" },
    { ref = "tag:static_defence", note = "" },
}
M.bad_vs = {
    { ref = "tag:heavy_army", note = "a mirror at best" },
}
M.units = {
    { n = "corgol", share = 0.8, note = [=[Tzar]=] },
    { n = "cormist", share = 0.2, note = [=[Lasher: AA cover]=], behaviors = { "range_kite" } },
}
return M
