-- Seed tool (2026-11-22, a first guess made from T1_bombing_run -- rewrite freely).  Format: tools/README.md.
local M = {}
M.name = "whirlwind_bombers"
M.desc = [=[T1 bombers (Whirlwinds) that strike eco or a lab's build power together, then fly home.]=]
M.control = [=[bomber_run: wait until at least 8 stand ready, all hit one static target, release after the drop.]=]
M.targets = { "eco", "labs", "commander" }
M.budget = { min = 1200, max = 9000 }
M.pros = { "Ignores ground defence and the map", "Hits deep targets the ground army cannot reach" }
M.cons = { "Dies to fighters and flak", "Needs an air lab and a lot of energy" }
M.good_vs = {
    { ref = "tag:no_aa", note = "the softest target there is" },
    { ref = "tag:static_defence", note = "turrets that cannot shoot up" },
}
M.bad_vs = {
    { ref = "tag:fighters", note = "" },
    { ref = "tag:heavy_aa", note = "" },
}
M.units = {
    { n = "corshad", share = 1.0, note = [=[Whirlwind]=], behaviors = { "bomber_run" } },
}
return M
