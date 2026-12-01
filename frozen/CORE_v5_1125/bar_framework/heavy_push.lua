-- bar_framework/heavy_push.lua  (unit_runtime HEAVY_PUSH; nil = off)
-- 2026-11-25, user: "work on adding a pounder attack.  Pounders can be very effective but they are slow.  This is somewhat mitigated by the
-- expanding spine ... The pounders need to always move towards the enemy, you can give them range kite but they need to bias towards attacking
-- the enemy ... They would be separate from the raid groups.  They are creating a new problem that demands a response if they try and fight as
-- much as possible ... Just 3-5 pounders in a group can be a real menace" (and Thugs from the spine's bot labs, "the same control as pounders").
--
-- The heavy units (UNITS: Pounders, Thugs) that no one else holds (area_defence's walls keep what they want; with wall HANDOFF the rest are
-- free) gather in squads of MIN_N..MAX_N at a RALLY point in front of our lab nearest the enemy -- the spine's front, so the walk shortens as the
-- spine grows -- and the squad launches at MIN_N (or FORM_MIN after FORM_S).  A launched squad never pulls back: it attack-moves (FIGHT) all
-- the way to its target (then on to the enemy's start) -- the best enemy target that is not behind it (value / (1 + distance / DIST_SCALE), only targets at most
-- AHEAD_SLACK further from the enemy's start than the squad), else the enemy's start -- shooting whatever it meets on the way.  The units'
-- stance behaviour (range_kite) steps them back from an enemy inside their range and hands them back; the next order sends them forward again.
-- A squad down to one unit joins another within MERGE_R.  Orders through army_broker at MUSTER priority, role "PUSH" (click_army's raid groups
-- leave PUSH units alone; home defence / raid response at higher priority can still borrow them).  Log rows: [PUSH].
local LOG_PUSH = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/log.lua").On("PUSH")   -- [PUSH] rows are debug, off by default (2026-11-25; bar_framework/log.lua: METALBOT_LOG=PUSH / bot_testing --log PUSH turns them on)
local function LogPUSH(s) if LOG_PUSH then Spring.Echo(s) end end
local M = {}

M.CFG = {
    UNITS       = { corlevlr = true, corthud = true, armwar = true, armham = true },
    MIN_N       = 3,      -- a squad goes with this many at the rally ...
    MAX_N       = 5,      -- ... or at once with this many
    FORM_S      = 40,     -- ... or with FORM_MIN after this long
    FORM_MIN    = 2,
    FROM        = 0,      -- frame: nothing before this
    RALLY_AHEAD = 400,    -- the rally is this far in front of the front lab, toward the enemy
    RALLY_R     = 500,    -- a unit this close to the rally is there
    LEG         = nil,    -- nil: the attack-move goes all the way to the target (user 2026-11-25: "the fight command orders were not far enough
                          -- ahead of the units, they stopped moving when there was nothing in front of them"); a number caps each order's length
    DIST_SCALE  = 2500,
    AHEAD_SLACK = 300,    -- a target may be at most this much further from the enemy's start than the squad (it never walks back)
    REPICK      = 150,    -- frames between target picks
    -- ARC (2026-11-25, user: "The pounders also need to move more side by side.  If they are in one big ball they cannot shoot over each other.  You
    -- want them to fan out in an arch"): each unit gets a slot on an arc AHEAD in front of the squad's centre, SPACING apart across the way it
    -- goes, the ends BEND further forward (the arc wraps round what it walks into); slots follow the units' order left to right (no crossing).
    -- The order is a FIGHT to its slot with a FIGHT to the far point (the target, offset by the same amount sideways) queued behind it, so the
    -- lanes stay side by side and a unit that reaches its slot keeps going.  false = everyone FIGHTs to the same point (as before).
    -- GAP (user 2026-11-25: "a little less space between pounders, just like 16 elmos"): the slots are the widest unit's footprint + GAP apart
    -- (SPACING, if set, overrides it)
    ARC         = { GAP = 32, AHEAD = 400, BEND = 150 },   -- (GAP 32: user 2026-11-25, "a little bit more room between them")
    MERGE_R     = 1500,
    EVERY       = 30,
    LOG_EVERY   = 900,
}
local C = M.CFG

local ARMY, EI, MM, teamID, Log
local defs, defList = {}, {}
local squads, of, nextId = {}, {}, 1
local labsF, frontLab = -1e9, nil
local lastLog = -1e9
local CMD_MOVE, CMD_FIGHT = 10, 16

local function Dist(ax, az, bx, bz) local dx, dz = ax - bx, az - bz; return math.sqrt(dx * dx + dz * dz) end
local function Alive(uid) return uid and Spring.GetUnitDefID(uid) ~= nil end
local function Clock(f) return string.format("%d:%02d", math.floor(f / 1800), math.floor(f / 30) % 60) end

function M.Init(o)
    ARMY, EI, MM, teamID = o.ARMY, o.EI, o.MM, o.teamID
    for k, v in pairs(o.cfg or {}) do C[k] = v end
    defs, defList = {}, {}
    for name in pairs(C.UNITS) do
        local d = UnitDefNames[name]
        if d then defs[d.id] = true; defList[#defList + 1] = d.id end
    end
    Log = function(frame, fmt, ...) LogPUSH(string.format("[PUSH] %s " .. fmt, Clock(frame), ...)) end
    squads, of, nextId = {}, {}, 1
    LogPUSH("[PUSH] heavy push on: " .. #defList .. " unit types, squads of " .. C.MIN_N .. "-" .. C.MAX_N)
end

-- our finished ground lab nearest the enemy's start (the spine's front), refreshed every 10 s
local function FrontLab(frame)
    if frame - labsF < 300 and frontLab then return frontLab end
    labsF = frame
    local fx, fz = MM.Foe()
    local best, bd
    for _, uid in ipairs(Spring.GetTeamUnits(teamID) or {}) do
        local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
        if d and d.isFactory and not d.canFly and not Spring.GetUnitIsBeingBuilt(uid) and not (d.name or ""):find("ap$") then
            local x, _, z = Spring.GetUnitPosition(uid)
            if x then
                local dd = Dist(x, z, fx, fz)
                if not bd or dd < bd then best, bd = { x = x, z = z, uid = uid }, dd end
            end
        end
    end
    if not best then local hx, hz = MM.Home(); best = { x = hx, z = hz } end
    frontLab = best
    return best
end

local function Rally(frame)
    local lab = FrontLab(frame)
    local fx, fz = MM.Foe()
    local d = Dist(lab.x, lab.z, fx, fz)
    if d < 1 then return lab.x, lab.z end
    return MM.Clamp(lab.x + (fx - lab.x) / d * C.RALLY_AHEAD, lab.z + (fz - lab.z) / d * C.RALLY_AHEAD, 300)
end

-- units we may command: free, or already ours
local FREE = { BLOB = true, LINE = true, PUSH = true, MUSTER = true }
local function Mine(uid)
    local HT = HUMAN_TAKEOVER
    if HT and HT.owned[uid] then return false end
    local r = ARMY.RoleOf(uid)
    return r == nil or FREE[r]
end

local function Centroid(sq)
    local x, z, n = 0, 0, 0
    for uid in pairs(sq.members) do
        local ux, _, uz = Spring.GetUnitPosition(uid)
        if ux then x, z, n = x + ux, z + uz, n + 1 end
    end
    if n == 0 then return nil end
    return x / n, z / n, n
end

local function Count(sq) local n = 0; for _ in pairs(sq.members) do n = n + 1 end; return n end

local function Claim(frame, uid, cmd, x, z, queue, qkey)
    ARMY.Claim(ARMY.PRIO.MUSTER, uid, { role = "PUSH", cmd = cmd, x = x, z = z, queue = queue, qkey = qkey }, frame)
end

local function PickTarget(frame, cx, cz)
    local fx, fz = MM.Foe()
    local myD = Dist(cx, cz, fx, fz)
    local best, bs
    for _, t in ipairs(EI.RaidTargets(frame)) do
        if Dist(t.x, t.z, fx, fz) <= myD + C.AHEAD_SLACK then
            local v = (t.value or 0) + 4 * (t.bp or 0) + (t.eco and 150 or 0)
            local s = math.max(1, v) / (1 + Dist(cx, cz, t.x, t.z) / C.DIST_SCALE)
            if not bs or s > bs then best, bs = t, s end
        end
    end
    if best then return { x = best.x, z = best.z, uid = best.uid, name = best.defID and UnitDefs[best.defID] and UnitDefs[best.defID].name } end
    return { x = fx, z = fz, name = "the enemy start" }
end

function M.Update(frame)
    if not (ARMY and EI and MM and MM.Ready and MM.Ready()) or frame % C.EVERY ~= 0 or frame < C.FROM or #defList == 0 then return end
    -- members: drop the dead and the ones someone else took
    for id, sq in pairs(squads) do
        for uid in pairs(sq.members) do
            if not Alive(uid) or not Mine(uid) then sq.members[uid] = nil; of[uid] = nil end
        end
        if not next(sq.members) then
            if sq.state == "push" then Log(frame, "squad #%d is gone", id) end
            squads[id] = nil
        end
    end
    -- the forming squad
    local form
    for _, sq in pairs(squads) do if sq.state == "form" then form = sq end end
    for _, uid in ipairs(Spring.GetTeamUnitsByDefs(teamID, defList) or {}) do
        if not of[uid] and not Spring.GetUnitIsBeingBuilt(uid) and Mine(uid) then
            if not form then
                form = { id = nextId, state = "form", members = {}, f0 = frame }
                squads[nextId] = form
                nextId = nextId + 1
            end
            form.members[uid] = true
            of[uid] = form.id
        end
    end
    -- forming: gather at the rally; go at MIN_N there (MAX_N at once, FORM_MIN after FORM_S)
    if form then
        local rx, rz = Rally(frame)
        local n, at, i = Count(form), 0, 0
        for uid in pairs(form.members) do
            local ux, _, uz = Spring.GetUnitPosition(uid)
            if ux and Dist(ux, uz, rx, rz) <= C.RALLY_R then at = at + 1 end
            i = i + 1
            local a = i * 2.4
            Claim(frame, uid, CMD_MOVE, rx + math.cos(a) * 60 * math.sqrt(i), rz + math.sin(a) * 60 * math.sqrt(i))
        end
        if at >= C.MIN_N or n >= C.MAX_N or (at >= C.FORM_MIN and frame - form.f0 >= C.FORM_S * 30) then
            form.state, form.tf = "push", -1e9
            Log(frame, "squad #%d of %d goes from the rally (%d,%d)", form.id, n, rx, rz)
        end
    end
    -- pushing squads: merge the remnants, then attack-move a leg toward the target
    for id, sq in pairs(squads) do
        if sq.state == "push" then
            local cx, cz, n = Centroid(sq)
            if cx and n <= 1 then
                for oid, o in pairs(squads) do
                    if oid ~= id and o.state == "push" then
                        local ox, oz = Centroid(o)
                        if ox and Dist(cx, cz, ox, oz) <= C.MERGE_R then
                            for uid in pairs(sq.members) do o.members[uid] = true; of[uid] = oid end
                            sq.members = {}
                            break
                        end
                    end
                end
            end
            if cx and next(sq.members) then
                local t = sq.target
                if not t or frame - (sq.tf or -1e9) >= C.REPICK or (t.uid and not Alive(t.uid) and Dist(cx, cz, t.x, t.z) < 600) then
                    local nt = PickTarget(frame, cx, cz)
                    if not t or Dist(nt.x, nt.z, t.x, t.z) > 300 then
                        Log(frame, "squad #%d (%d) -> %s at (%d,%d), %dm", id, n, tostring(nt.name or "?"), nt.x, nt.z, Dist(cx, cz, nt.x, nt.z))
                    end
                    sq.target, sq.tf = nt, frame
                    t = nt
                end
                local d = Dist(cx, cz, t.x, t.z)
                local lx, lz = t.x, t.z
                if d <= 300 then lx, lz = MM.Foe() end                    -- (at the target: on to the enemy base, still fighting on the way)
                if C.LEG and d > C.LEG then lx, lz = cx + (t.x - cx) / d * C.LEG, cz + (t.z - cz) / d * C.LEG end
                lx, lz = MM.Clamp(lx, lz, 200)
                local A = C.ARC
                local dd = Dist(cx, cz, lx, lz)
                if A and dd > 1 then
                    -- the arc: slots across the way to (lx, lz), in the units' current order left to right
                    local ux, uz = (lx - cx) / dd, (lz - cz) / dd
                    local px, pz = -uz, ux
                    local list = {}
                    for uid in pairs(sq.members) do
                        local x, _, z = Spring.GetUnitPosition(uid)
                        if x then list[#list + 1] = { uid = uid, lat = (x - cx) * px + (z - cz) * pz } end
                    end
                    table.sort(list, function(a, b) if a.lat ~= b.lat then return a.lat < b.lat end return a.uid < b.uid end)
                    local m = #list
                    local spacing = A.SPACING
                    if not spacing then
                        local w = 0
                        for _, e in ipairs(list) do
                            local ud = UnitDefs[Spring.GetUnitDefID(e.uid) or -1]
                            if ud then w = math.max(w, 8 * math.max(ud.xsize or 0, ud.zsize or 0)) end
                        end
                        spacing = math.max(16, w) + (A.GAP or 16)
                    end
                    local half = math.max(1, (m - 1) / 2) * spacing
                    local ahead = math.min(A.AHEAD or 400, dd)
                    for k, e in ipairs(list) do
                        local l = (k - (m + 1) / 2) * spacing
                        local f = ahead + (A.BEND or 150) * (l / half) ^ 2
                        local sx, sz = MM.Clamp(cx + ux * f + px * l, cz + uz * f + pz * l, 150)
                        local fx2, fz2 = MM.Clamp(lx + px * l, lz + pz * l, 150)
                        Claim(frame, e.uid, CMD_FIGHT, sx, sz, { { cmd = CMD_FIGHT, x = fx2, z = fz2 } },
                              string.format("far:%d:%d", math.floor(fx2 / 200), math.floor(fz2 / 200)))
                    end
                else
                    local i = 0
                    for uid in pairs(sq.members) do
                        i = i + 1
                        local a = i * 2.4
                        Claim(frame, uid, CMD_FIGHT, lx + math.cos(a) * 50 * math.sqrt(i), lz + math.sin(a) * 50 * math.sqrt(i))
                    end
                end
            end
        end
    end
    if frame - lastLog >= C.LOG_EVERY then
        lastLog = frame
        local ns, nu = 0, 0
        for _, sq in pairs(squads) do if sq.state == "push" then ns = ns + 1; nu = nu + Count(sq) end end
        Log(frame, "%d squads pushing with %d units; forming %d", ns, nu, form and Count(form) or 0)
    end
end

return M
