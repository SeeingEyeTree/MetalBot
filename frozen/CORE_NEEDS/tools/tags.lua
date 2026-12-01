-- tools/tags.lua -- the enemy situations a tool's good_vs / bad_vs can name ("tag:<name>").  Plain data (+ one function each).
--
--   desc      one line, shown in tool_editor.html
--   when(F, me) -> bool    does the tag fit the enemy now?  For the goal system (bar_framework/goal_system.lua, logging only for now).
--             F  = enemy_intel Facts (aaValue, aaStatic, aaMobile, aaDedicated, staticDef, ecoValue, t2Units, airFactories, mexes ...)
--                  plus airValue / groundValue / airGround (armed air / ground / air-to-ground value remembered)
--             me = { income = our metal income m/s, army = our army value, frame }
--             Thresholds scale with our eco (user 2026-11-02: conditions from game state, not fixed numbers): "20 s of our income".
--   arena     the set-up the counter test fights (python combat_arena.py run --set counters):
--               layout  "duel" (two armies) | "eco" (the enemy holds an eco block with statics in front) | "static" (statics only)
--               units   { name = share }  the enemy's mobile units      statics { name = share }  its armed buildings
--               ratio   enemy budget = ratio x the tool's budget (statics take `static_ratio` of it when both are given)
--             A tag without `arena` cannot be tested; the arena prints a note and skips it.
-- Edit freely; run `python tool_index.py` after a change so the editor sees it.
local M = {}

M.no_aa = {
    desc = "Little or no anti-air: the enemy's AA is worth less than 10 s of our income",
    when = function(F, me) return (F.aaValue or 0) < 10 * math.max(20, me.income or 0) end,
    arena = { layout = "eco", units = { corthud = 1 }, ratio = 0.5 },
}
M.heavy_aa = {
    desc = "Lots of anti-air: AA worth more than 60 s of our income (static AA, Lashers, flak)",
    when = function(F, me) return (F.aaValue or 0) > 60 * math.max(20, me.income or 0) end,
    arena = { layout = "eco", statics = { corrl = 0.5, cormadsam = 0.5 }, units = { cormist = 1 }, ratio = 0.75, static_ratio = 0.5 },
}
M.fighters = {
    desc = "Enemy fighters: air that only shoots air is worth more than 15 s of our income",
    when = function(F, me) return math.max(0, (F.airValue or 0) - (F.airGround or 0)) > 15 * math.max(20, me.income or 0) end,
    arena = { layout = "eco", units = { corveng = 1 }, ratio = 0.5 },
}
M.static_defence = {
    desc = "Turrets (LLT / HLLT / HLT) cover what we want to hit: static defence worth more than 30 s of our income",
    when = function(F, me) return (F.staticDef or 0) > 30 * math.max(20, me.income or 0) end,
    arena = { layout = "static", statics = { corllt = 0.4, corhllt = 0.6 }, ratio = 0.75 },
}
M.t1_spam = {
    desc = "Many cheap T1 units (Grunts / Incisors / Flash): ground army mostly T1",
    when = function(F, me) return (F.groundValue or 0) > 30 * math.max(20, me.income or 0) and (F.t2Units or 0) < 5 end,
    arena = { layout = "duel", units = { corak = 0.5, corgator = 0.5 }, ratio = 1.0 },
}
M.heavy_army = {
    desc = "A heavy T2 ground army (Tzars, Mammoths, Arbiters)",
    when = function(F, me) return (F.t2Units or 0) >= 10 end,
    arena = { layout = "duel", units = { corgol = 0.6, corhrk = 0.4 }, ratio = 1.0 },
}
M.air_to_ground = {
    desc = "Enemy bombers / gunships: air that hits the ground worth more than 15 s of our income",
    when = function(F, me) return (F.airGround or 0) > 15 * math.max(20, me.income or 0) end,
    arena = { layout = "duel", units = { corape = 1 }, ratio = 1.0 },
}

return M
