-- t1_air_t2: the FIRST CORE_T1G_AIR machine (T2 air all-in, 2026-11-26; 0 of 3 vs CORE_T1G -- knowledge/bots/core_t1g_air_2026-11-26.md), kept for the record.
-- t1_air (2026-11-26, CORE_T1G_AIR, user: "same opener then swap to full spend air and bomb"; "13 min is an arbitrary number ... do it based on
-- game state, income, bp ready"): t1_goals' raid opener with a slow swap to Brutes, then an air all-in once the base can feed it.
--
-- STANCE MACHINE (every edge is game state)
--   raid       Incisors (t1g_raid)
--   mix        income >= 180: Incisors + Brutes (t1ga_mix)
--   prep       income >= 300 (20 s): Brutes raid while the nano columns build T2 air labs, their nanos and energy (t1ga_prep: plan.air_prep)
--   air        the air build power can spend >= 45% of the income on the air comp and the energy covers >= 80% of what it burns (20 s):
--              the all-in (t1ga_air).  No posture flip leaves it, except air <-> air_hold: while the goal says home is not covered
--              (fortify), 40% Brutes / Pounders (t1ga_air_hold), back once it is covered (20 s).
--   fortify / bomb / mass   the goal system's postures, as in t1_goals, only before prep (a flip must not stop the air base or the air)
-- SHARE MACHINE: t1_goals' (open, start, spam, main, build, attack), plus prep (0.5: the eco builds the air base) and allin (0.95).
return {
  name = "t1_air_t2", version = 1,

  stance_machine = {
    initial = "raid",
    nodes = {
      raid    = { stance = "t1g_raid",    x = 60,  y = 260 },
      mix     = { stance = "t1ga_mix",    x = 260, y = 260 },
      prep    = { stance = "t1ga_prep",   x = 460, y = 260 },
      air     = { stance = "t1ga_air",    x = 660, y = 260 },
      air_hold = { stance = "t1ga_air_hold", x = 860, y = 260 },
      fortify = { stance = "t1g_fortify", x = 260, y = 60 },
      bomb    = { stance = "t1g_bomb",    x = 460, y = 60 },
      mass    = { stance = "t1g_mass",    x = 660, y = 60 },
    },
    edges = {
      { from = "raid", to = "mix", prio = 10, hold_s = 5, note = "income >= 180 m/s: Brutes join the Incisors",
        when = { sig = "metal_income", op = ">=", val = 180 } },
      { from = "mix", to = "prep", prio = 10, hold_s = 20, note = "income >= 300 m/s: Brutes raid, the nano columns build the air base",
        when = { sig = "metal_income", op = ">=", val = 300 } },
      { from = "prep", to = "air", prio = 200, hold_s = 20, note = "the air build power and energy can take most of the income: all in",
        when = { all = { { sig = "air_spend_frac", op = ">=", val = 0.45 }, { sig = "air_e_cover", op = ">=", val = 0.8 } } } },
      { from = "air", to = "air_hold", prio = 100, hold_s = 3, note = "goal: home is not covered -- the all-in holds the front too",
        when = { sig = "goal_posture", op = "==", val = "fortify" } },
      { from = "air_hold", to = "air", prio = 100, hold_s = 20, note = "home is covered again: back to the full all-in",
        when = { sig = "goal_posture", op = "!=", val = "fortify" } },
    },
    any_edges = {
      { to = "fortify", prio = 100, note = "goal: home is not covered (before prep)",
        when = { all = { { sig = "goal_posture", op = "==", val = "fortify" }, { sig = "stance", op = "!=", val = "t1ga_prep" }, { sig = "stance", op = "!=", val = "t1ga_air" }, { sig = "stance", op = "!=", val = "t1ga_air_hold" } } } },
      { to = "bomb", prio = 90, hold_s = 3, note = "goal: the air is open, bomb (before prep)",
        when = { all = { { sig = "goal_posture", op = "==", val = "bomb" }, { sig = "stance", op = "!=", val = "t1ga_prep" }, { sig = "stance", op = "!=", val = "t1ga_air" }, { sig = "stance", op = "!=", val = "t1ga_air_hold" } } } },
      { to = "mass", prio = 80, hold_s = 3, note = "goal: mass one army on one target (before prep)",
        when = { all = { { sig = "goal_posture", op = "==", val = "mass" }, { sig = "stance", op = "!=", val = "t1ga_prep" }, { sig = "stance", op = "!=", val = "t1ga_air" }, { sig = "stance", op = "!=", val = "t1ga_air_hold" } } } },
      { to = "prep", prio = 72, hold_s = 3, note = "goal: raid, income >= 300 (back from a posture)",
        when = { all = { { sig = "goal_posture", op = "==", val = "raid" }, { sig = "metal_income", op = ">=", val = 300 }, { sig = "stance", op = "!=", val = "t1ga_air" }, { sig = "stance", op = "!=", val = "t1ga_air_hold" } } } },
      { to = "mix", prio = 71, hold_s = 3, note = "goal: raid, income 180-300 (back from a posture)",
        when = { all = { { sig = "goal_posture", op = "==", val = "raid" }, { sig = "metal_income", op = ">=", val = 180 }, { sig = "metal_income", op = "<", val = 300 },
                         { sig = "stance", op = "!=", val = "t1ga_prep" }, { sig = "stance", op = "!=", val = "t1ga_air" }, { sig = "stance", op = "!=", val = "t1ga_air_hold" } } } },
      { to = "raid", prio = 70, hold_s = 3, note = "goal: raid, income < 180 (back from a posture)",
        when = { all = { { sig = "goal_posture", op = "==", val = "raid" }, { sig = "metal_income", op = "<", val = 180 },
                         { sig = "stance", op = "!=", val = "t1ga_prep" }, { sig = "stance", op = "!=", val = "t1ga_air" }, { sig = "stance", op = "!=", val = "t1ga_air_hold" } } } },
    },
  },

  share_machine = {
    initial = "open",
    nodes = {
      open   = { share = 0.0,  ramp_s = 1,  x = 60,   y = 100 },
      start  = { share = 0.6,  ramp_s = 5,  x = 60,   y = 260 },
      spam   = { share = 0.75, ramp_s = 5,  x = 300,  y = 260 },
      main   = { share = 0.7,  ramp_s = 10, x = 560,  y = 260 },
      build  = { share = 0.8,  ramp_s = 10, x = 810,  y = 100 },
      attack = { share = 0.8,  ramp_s = 3,  x = 1060, y = 420 },
      prep   = { share = 0.5,  ramp_s = 10, x = 560,  y = 500 },   -- the eco builds the air base (labs, nanos, energy)
      allin  = { share = 0.95, ramp_s = 5,  x = 810,  y = 500 },   -- the air all-in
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
      { to = "allin", prio = 200, note = "the air all-in",
        when = { any = { { sig = "stance", op = "==", val = "t1ga_air" }, { sig = "stance", op = "==", val = "t1ga_air_hold" } } } },
      { to = "attack", prio = 50, note = "a real attack the built defence does not cover (not during the all-in)",
        when = { all = { { sig = "minute", op = ">=", val = 4 }, { any = { { sig = "under_attack" }, { sig = "enemy_near_base", op = ">=", val = 600 } } },
                         { ["not"] = { sig = "def_covered" } }, { sig = "stance", op = "!=", val = "t1ga_air" }, { sig = "stance", op = "!=", val = "t1ga_air_hold" } } } },
      { to = "prep", prio = 40, note = "the air base is being built (no attack on)",
        when = { all = { { sig = "stance", op = "==", val = "t1ga_prep" }, { ["not"] = { sig = "under_attack" } }, { sig = "enemy_near_base", op = "<", val = 600 } } } },
    },
  },
}
