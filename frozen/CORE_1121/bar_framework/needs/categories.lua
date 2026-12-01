-- bar_framework/needs/categories.lua -- the units a need can ask for, by category (2026-11-26, needs.lua).
--
-- User 2026-11-26: "You would add on new units by giving them a priority, and category."  This file is the ONE place to add a unit: a row
-- { n = name, cat = category, q = quality rank in the category (1 = the cheapest / first), behaviors = {...}, cfg = {...} }.
-- The behaviours are what the stance used to attach (behavior_host via strategy:BehaviorsFor).  A unit the engine does not know is dropped.
--
-- Categories:
--   raider   the mass need: count first (q1), quality as the budget allows (mass.lua's mix, one q level at a time)
--   anchor   a spine block under ground threat: the unit its lab type makes (per lab, `lab` = the lab's name; user: T1 vehicle -> Pounder,
--            T2 bot -> Sumo, no anchor for T2 vehicle labs)
--   heavy    the heavy push (Pounder, Sumo, Shiva)   dragon  the endgame (Dragons; the sink's job in the spine)
--   fighter  the bombing run's escort   bomber  the bombing run   stunner  Shurikens (area_defence's air squad)   aa  ground AA
local M = {}

M.UNITS = {
    -- raider: user 2026-11-26 "prio 1 gators, brutes, tigers, demons"
    { n = "corgator", cat = "raider", q = 1, behaviors = { "gator_raid" } },
    { n = "corraid",  cat = "raider", q = 2, behaviors = { "brute_raid" } },
    { n = "correap",  cat = "raider", q = 3 },
    { n = "cordemon", cat = "raider", q = 4, behaviors = { "demon_press" } },
    -- heavy (2026-11-27, needs/portfolio.lua's heavy push: "100 units, of the highest tier, same way as mass"; user: "Shiva can be heavy t3")
    { n = "corlevlr", cat = "heavy", q = 1, behaviors = { "range_kite" } },
    { n = "corcan",   cat = "heavy", q = 2 },
    { n = "corshiva", cat = "heavy", q = 3 },
    -- dragons (2026-11-27: the sink's job moves into the spine -- user: "The spine can just make bot labs t2 air and dragons itself")
    { n = "corcrwh",  cat = "dragon", q = 1, behaviors = { "dragon_raid", "dragon_defend" } },
    { n = "cordecom", cat = "decoy",  q = 1 },     -- decoy commanders: build power that guards (assists) the Dragon labs (lab_rules SPINE_DECOYS)
    -- anchor
    { n = "corlevlr", cat = "anchor", lab = "corvp",  behaviors = { "range_kite" } },
    { n = "corcan",   cat = "anchor", lab = "coralab" },
    -- air
    { n = "corveng",  cat = "fighter", q = 1 },
    { n = "corvamp",  cat = "fighter", q = 2 },
    { n = "corshad",  cat = "bomber",  q = 1 },
    { n = "corhurc",  cat = "bomber",  q = 2 },
    { n = "corbw",    cat = "stunner", q = 1 },
    -- ground AA (a threatened block's air need): flak first where a T2 vehicle plant stands, else the Lasher (area_defence AA_PICKS order)
    { n = "corsent",  cat = "aa", q = 2 },
    { n = "cormist",  cat = "aa", q = 1 },
}

-- Units the needs never BUILD but whose behaviours the doctrine stance carries (the sink's Dragons; macro_runtime adds SINK_EXTRAS too).
M.EXTRAS = {
    { n = "corcrwh", behaviors = { "dragon_raid", "dragon_defend" } },
}

-- { [cat] = { rows sorted by q } } for the units the engine knows (defID filled in)
function M.ByCat(units)
    local out = {}
    for _, u in ipairs(units or M.UNITS) do
        local ud = UnitDefNames and UnitDefNames[u.n]
        if ud then
            local r = {}
            for k, v in pairs(u) do r[k] = v end
            r.defID = ud.id
            r.cost = (ud.metalCost or 0) + (ud.energyCost or 0) / 70
            r.bt = ud.buildTime or 1
            out[u.cat] = out[u.cat] or {}
            local l = out[u.cat]
            l[#l + 1] = r
        end
    end
    for _, l in pairs(out) do table.sort(l, function(a, b) return (a.q or 1) < (b.q or 1) end) end
    return out
end

return M
