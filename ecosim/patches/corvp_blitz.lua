-- ecosim/patches/corvp_blitz.lua (2026-11-24): the sim's version of tweakdefs/corvp_blitz.lua -- the Cortex vehicle plant can build the Blitz.
--   python eco_sim.py run --bot candidates/CORE_T1G --patch ecosim/patches/corvp_blitz.lua ...
local vp, fl
for id, d in pairs(UnitDefs) do
    if d.name == "corvp" then vp = d end
    if d.name == "armflash" then fl = id end
end
if vp and fl then
    vp.buildOptions = vp.buildOptions or {}
    local have = false
    for _, o in ipairs(vp.buildOptions) do if o == fl then have = true end end
    if not have then vp.buildOptions[#vp.buildOptions + 1] = fl end
    Spring.Echo("[PATCH] corvp can build armflash (" .. fl .. ")")
else
    Spring.Echo("[PATCH] corvp_blitz: corvp or armflash missing")
end
