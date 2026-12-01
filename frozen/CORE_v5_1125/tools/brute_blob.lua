-- Seed tool (2026-11-22, a first guess made from raid_brutes -- rewrite freely).  Format: tools/README.md.
local M = {}
M.name = "brute_blob"
M.desc = [=[A blob of Brutes: the T1 all-rounder that can fight a small army and then kill what it was guarding.]=]
M.control = [=[Move as one blob, fight what stands in front, then the target. Pull back below half strength.]=]
M.targets = { "eco", "labs", "army" }
M.budget = { min = 1500, max = 10000 }
M.pros = { "Tough for T1: wins most even T1 fights", "Kills light turrets" }
M.cons = { "Slow to turn up: the enemy sees it coming", "No anti-air" }
M.good_vs = {
    { ref = "tag:t1_spam", note = "outlasts Grunts / Incisors" },
    { ref = "tool:incisor_raid", note = "" },
}
M.bad_vs = {
    { ref = "tag:air_to_ground", note = "no AA at all" },
    { ref = "tag:heavy_army", note = "Tzars outclass it" },
}
M.units = {
    { n = "corraid", share = 1.0, note = [=[Brute]=], behaviors = { "brute_raid" } },
}
return M
