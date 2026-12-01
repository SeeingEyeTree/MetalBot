-- bar_framework/combat_strength_coef.lua -- written by combat_fit.py (do not edit by hand; refit instead).
-- Coefficients of the arena-fitted combat model; bar_framework/combat_strength.lua reads them.
return {
    T_CAP = 30.0,
    NORM = 1.93885,
    k_hit = 0.66368,
    k_aoe = 20.00000,
    k_para = 0.00000,
    k_range1 = 8.00652,
    k_range2 = 7.64292,
    c_close1 = 0.10515,
    c_close2 = 0.00000,
    p = 0.41737,
    REF_GROUND = { air = false, speed = 47.67, radius = 36.18, range = 712.9 },
    REF_AIR = { air = true, speed = 136.80, radius = 51.68, range = 850.9 },
}
