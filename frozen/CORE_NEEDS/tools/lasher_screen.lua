-- Seed tool (2026-11-22, a first guess made from the aa support element -- rewrite freely).  Format: tools/README.md.
local M = {}
M.name = "lasher_screen"
M.desc = [=[Lashers: missile trucks that shoot air and ground; the AA cover for a raid group or the base.]=]
M.control = [=[Stay behind the group they cover; range_kite: keep the enemy at the edge of range.]=]
M.targets = { "home", "army" }
M.budget = { min = 600, max = 4000 }
M.pros = { "Hits air and ground", "Out-ranges T1 ground units when kiting" }
M.cons = { "Fragile in melee", "Low damage per metal against ground" }
M.good_vs = {
    { ref = "tag:air_to_ground", note = "bombers and gunships" },
    { ref = "tool:whirlwind_bombers", note = "" },
}
M.bad_vs = {
    { ref = "tool:brute_blob", note = "Brutes close in and crush it" },
}
M.units = {
    { n = "cormist", share = 1.0, note = [=[Lasher]=], behaviors = { "range_kite" } },
}
return M
