-- t1_air (2026-11-26, CORE_T1G_AIR v2; user: "using t1 bombers instead of t2 ... give bombers a ramping function of the metal that would go to
-- eco ... Doing it as one big swap would turn the game into a commander or base race"; "time is not a great unit").  The first version (a T2
-- swap) is machines/t1_air_t2.lua.
--
-- STANCE MACHINE (game state only)
--   raid    Incisors (t1g_raid)
--   mix     income >= 180: Incisors + Brutes (t1ga_mix)
--   ramp    income >= 300 (20 s): Brutes raid on the share they had; the share machine eases the army share up and the extra goes to Whirlwinds
--           (t1ga_ramp, plan.bomber_ramp).  Absorbing: the goal's postures act only before it (the ground keeps its spend, Shurikens answer raids).
--   burst   the timing attack has flown (bomb_big_waves >= 1): share 0.3, no Whirlwinds -> the spine reclaims the T1 air plants into eco
--   t2air   caught up (eco_ratio >= 1) or 3 min of burst: T2 air -- Hailstorm waves, Wasps, Nighthawks (t1ga_t2air)
--   fortify / bomb / mass   the goal system's postures, as in t1_goals, before the ramp
-- SHARE MACHINE: t1_goals' nodes, plus ramp: 0.95, eased in over 6 minutes (ramp_s 360) -- the eco's metal moves to the bombers gradually.
return {
  name = "t1_air", version = 3,

  stance_machine = {
    initial = "raid",
    nodes = {
      raid    = { stance = "t1g_raid",    x = 60,  y = 260 },
      mix     = { stance = "t1ga_mix",    x = 260, y = 260 },
      ramp    = { stance = "t1ga_ramp",   x = 460, y = 260 },
      burst   = { stance = "t1ga_burst",  x = 660, y = 260 },
      t2air   = { stance = "t1ga_t2air",  x = 860, y = 260 },
      fortify = { stance = "t1g_fortify", x = 260, y = 60 },
      bomb    = { stance = "t1g_bomb",    x = 460, y = 60 },
      mass    = { stance = "t1g_mass",    x = 660, y = 60 },
    },
    edges = {
      { from = "raid", to = "mix", prio = 10, hold_s = 5, note = "income >= 180 m/s: Brutes join the Incisors",
        when = { sig = "metal_income", op = ">=", val = 180 } },
      { from = "mix", to = "ramp", prio = 10, hold_s = 20, note = "income >= 300 m/s: the eco's metal starts ramping into Whirlwinds",
        when = { sig = "metal_income", op = ">=", val = 300 } },
      { from = "ramp", to = "burst", prio = 50, hold_s = 5, note = "the timing attack has flown (a big wave ended): eco burst, the T1 air plants reclaimed",
        when = { sig = "bomb_big_waves", op = ">=", val = 1 } },
      { from = "burst", to = "t2air", prio = 50, hold_s = 20, note = "caught up (our income >= the enemy's scouted estimate), or 3 min of burst: T2 air",
        when = { any = { { sig = "eco_ratio", op = ">=", val = 1.0 }, { sig = "stance_age_s", op = ">=", val = 180 } } } },
    },
    any_edges = {
      { to = "fortify", prio = 100, note = "goal: home is not covered (before the ramp)",
        when = { all = { { sig = "goal_posture", op = "==", val = "fortify" }, { sig = "stance", op = "!=", val = "t1ga_ramp" }, { sig = "stance", op = "!=", val = "t1ga_burst" }, { sig = "stance", op = "!=", val = "t1ga_t2air" } } } },
      { to = "bomb", prio = 90, hold_s = 3, note = "goal: the air is open, bomb (before the ramp)",
        when = { all = { { sig = "goal_posture", op = "==", val = "bomb" }, { sig = "stance", op = "!=", val = "t1ga_ramp" }, { sig = "stance", op = "!=", val = "t1ga_burst" }, { sig = "stance", op = "!=", val = "t1ga_t2air" } } } },
      { to = "mass", prio = 80, hold_s = 3, note = "goal: mass one army on one target (before the ramp)",
        when = { all = { { sig = "goal_posture", op = "==", val = "mass" }, { sig = "stance", op = "!=", val = "t1ga_ramp" }, { sig = "stance", op = "!=", val = "t1ga_burst" }, { sig = "stance", op = "!=", val = "t1ga_t2air" } } } },
      { to = "ramp", prio = 72, hold_s = 3, note = "goal: raid, income >= 300 (back from a posture)",
        when = { all = { { sig = "goal_posture", op = "==", val = "raid" }, { sig = "metal_income", op = ">=", val = 300 }, { sig = "stance", op = "!=", val = "t1ga_ramp" }, { sig = "stance", op = "!=", val = "t1ga_burst" }, { sig = "stance", op = "!=", val = "t1ga_t2air" } } } },
      { to = "mix", prio = 71, hold_s = 3, note = "goal: raid, income 180-300 (back from a posture)",
        when = { all = { { sig = "goal_posture", op = "==", val = "raid" }, { sig = "metal_income", op = ">=", val = 180 }, { sig = "metal_income", op = "<", val = 300 },
                         { sig = "stance", op = "!=", val = "t1ga_ramp" }, { sig = "stance", op = "!=", val = "t1ga_burst" }, { sig = "stance", op = "!=", val = "t1ga_t2air" } } } },
      { to = "raid", prio = 70, hold_s = 3, note = "goal: raid, income < 180 (back from a posture)",
        when = { all = { { sig = "goal_posture", op = "==", val = "raid" }, { sig = "metal_income", op = "<", val = 180 }, { sig = "stance", op = "!=", val = "t1ga_ramp" }, { sig = "stance", op = "!=", val = "t1ga_burst" }, { sig = "stance", op = "!=", val = "t1ga_t2air" } } } },
    },
  },

  share_machine = {
    initial = "open",
    nodes = {
      open   = { share = 0.0,  ramp_s = 1,   x = 60,   y = 100 },
      start  = { share = 0.6,  ramp_s = 5,   x = 60,   y = 260 },
      spam   = { share = 0.75, ramp_s = 5,   x = 300,  y = 260 },
      main   = { share = 0.7,  ramp_s = 10,  x = 560,  y = 260 },
      build  = { share = 0.8,  ramp_s = 10,  x = 810,  y = 100 },
      attack = { share = 0.8,  ramp_s = 3,   x = 1060, y = 420 },
      ramp   = { share = 0.95, ramp_s = 360, x = 810,  y = 500 },   -- the eco's metal eased into bombers over 6 minutes
      burst  = { share = 0.30, ramp_s = 10,  x = 1060, y = 500 },   -- the eco catches up after the timing attack
      t2air  = { share = 0.80, ramp_s = 60,  x = 1310, y = 500 },   -- T2 air
    },
    edges = {
      { from = "open", to = "start", prio = 30, note = "4:00: the army starts spending",
        when = { sig = "minute", op = ">=", val = 4 } },
      { from = "start", to = "spam", prio = 15, hold_s = 10, note = "income >= 126 m/s: all the spine's nanos on",
        when = { sig = "metal_income", op = ">=", val = 126 } },
      { from = "start", to = "main", prio = 9, note = "9:00",
        when = { sig = "minute", op = ">=", val = 9 } },
      { from = "spam", to = "main", prio = 9, hold_s = 5, note = "9:00: only the opening spams",
        when = { sig = "minute", op = ">=", val = 9 } },
      { from = "spam", to = "main", prio = 8, hold_s = 20, note = "income fell under 111 m/s",
        when = { sig = "metal_income", op = "<", val = 111 } },
      { from = "main", to = "build", prio = 18, hold_s = 5, note = "the goal saves up for a bomb wave / a mass army",
        when = { all = { { any = { { sig = "goal_posture", op = "==", val = "bomb" }, { sig = "goal_posture", op = "==", val = "mass" } } },
                         { ["not"] = { sig = "goal_ready" } } } } },
      { from = "build", to = "main", prio = 18, hold_s = 5, note = "the wave / army is ready, or the goal changed",
        when = { any = { { sig = "goal_ready" }, { all = { { sig = "goal_posture", op = "!=", val = "bomb" }, { sig = "goal_posture", op = "!=", val = "mass" } } } } } },
      { from = "attack", to = "main", prio = 20, hold_s = 20, note = "the attack is over",
        when = { all = { { ["not"] = { sig = "under_attack" } }, { sig = "enemy_near_base", op = "<", val = 300 }, { sig = "minute", op = ">=", val = 9 } } } },
      { from = "attack", to = "start", prio = 19, hold_s = 20, note = "the attack is over (before 9:00)",
        when = { all = { { ["not"] = { sig = "under_attack" } }, { sig = "enemy_near_base", op = "<", val = 300 } } } },
    },
    any_edges = {
      { to = "ramp", prio = 200, note = "the bomber ramp",
        when = { sig = "stance", op = "==", val = "t1ga_ramp" } },
      { to = "burst", prio = 201, note = "the eco burst",
        when = { sig = "stance", op = "==", val = "t1ga_burst" } },
      { to = "t2air", prio = 202, note = "T2 air",
        when = { sig = "stance", op = "==", val = "t1ga_t2air" } },
      { to = "attack", prio = 50, note = "a real attack the built defence does not cover (not during the ramp)",
        when = { all = { { sig = "minute", op = ">=", val = 4 }, { any = { { sig = "under_attack" }, { sig = "enemy_near_base", op = ">=", val = 600 } } },
                         { ["not"] = { sig = "def_covered" } }, { sig = "stance", op = "!=", val = "t1ga_ramp" }, { sig = "stance", op = "!=", val = "t1ga_burst" }, { sig = "stance", op = "!=", val = "t1ga_t2air" } } } },
    },
  },
}
