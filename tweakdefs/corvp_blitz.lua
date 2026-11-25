-- tweakdefs/corvp_blitz.lua (2026-11-24, user: "make a tweak def and add the ability for t1 cor vp to build Blitz armflash, and have the bot use
-- that"): the Cortex T1 vehicle plant can build the Armada Blitz.  Passed to a match with METALBOT_TWEAKDEFS=tweakdefs/corvp_blitz.lua
-- (bot_testing.py / single_client.py base64url-encode it into the tweakdefs modoption; both teams get it).
local vp = UnitDefs["corvp"]
if vp then
    vp.buildoptions = vp.buildoptions or {}
    local have = false
    for _, n in ipairs(vp.buildoptions) do if n == "armflash" then have = true end end
    if not have then vp.buildoptions[#vp.buildoptions + 1] = "armflash" end
end
