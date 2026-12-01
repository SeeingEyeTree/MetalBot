-- bar_framework/fighter_screen.lua  (unit_runtime FIGHTER_SCREEN; nil = off)
-- 2026-11-26, CORE_T1G_AIR, user: "You would want to make figs to prevent the bombers from getting scouted.  You have the figs spread around the
-- base to prevent scouting" ... "Don't have fighters stay as a screen when the bombing run goes out ... It is an all in you send everyone."
--
-- POSTS   POSTS points on a ring R_OUT outside the eco footprint (map_model Base / BaseRadius), FRONT_W x as dense on the half that faces
--         the enemy (map_model Foe; the home -> foe axis), clamped onto the map.
-- SCREEN  every fighter (air, dedicated AA, not a bomber) that nobody above home-guard priority holds is claimed through army_broker (role
--         "AIR_SCREEN", HOME_GUARD priority) and FIGHTs at a post -- fighters spread round-robin over the posts (stable: by unit id), so enemy
--         scouts that come to look at the bombers' bank meet a fighter.  At most MAX.
-- WAVES   bomb_run's launch takes AIR_SCREEN fighters as escort (its ESCORT_FROM, RAID priority, ALL_FIGHTERS): the whole screen goes with a
--         wave; fighters come back to the screen when the wave releases them (and new ones join it as they are built).
-- Runs every EVERY frames, O(fighters + posts).  [FS] rows on the log channel FS (off by default).
local LOG_FS = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/log.lua").On("FS")
local M = {}
local BC = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/bot_config.lua")

M.CFG = {
    EVERY    = 30,
    POSTS    = 10,
    R_OUT    = 1400,     -- posts this far outside the eco footprint's radius
    FRONT_W  = 2,        -- posts on the enemy-facing half per post on the back half
    MAX      = 1000,     -- fighters on the screen at most
    REORDER_R = 500,     -- a screen fighter farther than this from its post gets its order again (else the broker's last order stands)
    MARGIN   = 200,      -- posts stay this far inside the map
    LOG_EVERY = 1800,
}
local CFG = M.CFG

local ARMY, UQ, MM
local teamID
local S = { posts = nil, postsF = -1e9, nextLog = 0, on = {} }

-- roles a screen fighter may be taken from (lower priority than HOME_GUARD, or idle); anything else (a wave, a hunt, a retreat) is left alone
local TAKE = { HOME_GUARD = true, AIR_SCREEN = true, MUSTER = true, LINE = true, BLOB = true, AIRWING = true }

function M.Init(o)
    ARMY, UQ, MM, teamID = o.ARMY, o.UQ, o.MM, o.teamID
    BC.Apply("fighter_screen", CFG, o.cfg, o.label)
end

local function Posts(frame)
    if S.posts and frame - S.postsF < 900 then return S.posts end
    local bx, bz = MM.Base()
    if not bx then bx, bz = MM.Home() end
    if not bx then return nil end
    local fx, fz = MM.Foe()
    local th0 = fx and math.atan2(fz - bz, fx - bx) or 0
    local r = (MM.BaseRadius() or 0) + CFG.R_OUT
    local n = math.max(2, CFG.POSTS)
    local nFront = math.max(1, math.floor(n * CFG.FRONT_W / (CFG.FRONT_W + 1) + 0.5))
    local nBack = math.max(0, n - nFront)
    local mapX, mapZ = MM.MapSize()
    local out = {}
    local function add(a)
        local x, z = bx + r * math.cos(a), bz + r * math.sin(a)
        x = math.max(CFG.MARGIN, math.min((mapX or 1e9) - CFG.MARGIN, x))
        z = math.max(CFG.MARGIN, math.min((mapZ or 1e9) - CFG.MARGIN, z))
        out[#out + 1] = { x = x, z = z }
    end
    for i = 1, nFront do add(th0 - math.pi / 2 + math.pi * (i - 0.5) / nFront) end          -- the enemy-facing half
    for i = 1, nBack do add(th0 + math.pi / 2 + math.pi * (i - 0.5) / nBack) end            -- the back half
    S.posts, S.postsF = out, frame
    return out
end

local fighterDef = {}
local function IsFighter(defID)
    local v = fighterDef[defID]
    if v == nil then
        v = UQ.is_air(defID) and UQ.is_dedicated_aa(defID) and not UQ.is_bomber(defID) and true or false
        fighterDef[defID] = v
    end
    return v
end

function M.Update(frame)
    if frame % CFG.EVERY ~= 0 then return end
    local posts = Posts(frame)
    if not posts or #posts == 0 then return end
    local snap = UQ.snapshot(teamID)
    local list = {}
    for defID, uids in pairs(snap.byDef) do
        if IsFighter(defID) then
            for _, uid in ipairs(uids) do
                local role = ARMY.RoleOf(uid)
                if role == nil or TAKE[role] then list[#list + 1] = uid end
            end
        end
    end
    table.sort(list)
    local n = math.min(#list, CFG.MAX)
    local on = {}
    for k = 1, n do
        local uid = list[k]
        local p = posts[(k - 1) % #posts + 1]
        local x, _, z = Spring.GetUnitPosition(uid)
        local far = x and ((x - p.x) ^ 2 + (z - p.z) ^ 2 > CFG.REORDER_R ^ 2)
        if ARMY.RoleOf(uid) ~= "AIR_SCREEN" or far or S.on[uid] ~= p then
            ARMY.Claim(ARMY.PRIO.HOME_GUARD, uid, { role = "AIR_SCREEN", cmd = CMD.FIGHT, x = p.x, z = p.z }, frame)
        end
        on[uid] = p
    end
    -- fighters over MAX that we held go free
    for uid in pairs(S.on) do
        if not on[uid] and ARMY.RoleOf(uid) == "AIR_SCREEN" then ARMY.Release(uid) end
    end
    S.on = on
    if LOG_FS and frame >= S.nextLog then
        S.nextLog = frame + CFG.LOG_EVERY
        Spring.Echo(string.format("[FS] %d:%02d screen: %d fighters on %d posts (r %d)", math.floor(frame / 1800), math.floor(frame / 30) % 60,
            n, #posts, math.floor((MM.BaseRadius() or 0) + CFG.R_OUT)))
    end
end

return M
