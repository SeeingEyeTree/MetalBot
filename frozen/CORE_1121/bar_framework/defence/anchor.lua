-- bar_framework/defence/anchor.lua -- the anchors of a threatened spine block (2026-11-26, phase 3 of the needs plan; unit_runtime ANCHORS).
--
-- User 2026-11-26: "If ground units are threatening the grid then it should make pounders to make it as hard to kill as possible ... The down side of
-- slow units does not exist if they are trying to push directly into us."  needs/guard.lua asks the block's labs for anchors (Pounders / Sumos) and
-- publishes each guard (WG.Needs.Guard(key): bx, bz the labs, tx, tz the threat, seen = the last frame the threat was listed).  This squad owns them:
--   NoteCreated(uid, defID, builderID)   a unit started by a guard's lab, of the guard's anchor type, is the guard's (WG.Needs.GuardFor)
--   Take(uid, defID)                     on UnitFinished: true = ours (reserved "ANCHOR" in army_broker, so no other planner takes it)
--   Step(frame)                          while the threat is live: MOVE at the threat itself, spread across its approach (no post -- user 2026-11-27;
--                                        MOVE only: FIGHT / ATTACK let raiders walk past).  Once it is no longer listed, the anchors hold where they
--                                        are until their ZONE (ZONE_R round the guard's labs) has been QUIET_S without an armed enemy in sight, then
--                                        go free (heavy_push's squads take them, TO_PUSH).  A freed anchor still within RECALL_R of a live guard's
--                                        labs -- or RECALL_S of walking -- is taken back for it.
--   Counts()                             { [guardKey] = anchors } -> WG.MetalBot.anchors (the guard need's `have`)
-- User 2026-11-27 (after game 2): anchors out as heavy waves as soon as the threat is dealt with, no post; (after game 3) "Have anchor units wait for 15
-- seconds of quiet in their zone before moving out, I saw units leaving while enemy units were attacking.  Give them the ability to be recalled while
-- they are within 400 elmos of the base still.  10 seconds move time."
local M = {}
M.CFG = { SPREAD = 90, TO_PUSH = true, QUIET_S = 15, ZONE_R = 900, RECALL_R = 400, RECALL_S = 10, FREED_KEEP_S = 120 }

function M.New(o)
    local ARMY, WGt, offer = o.ARMY, o.WG, o.offer
    local self = { born = {}, units = {}, zone = {}, freed = {} }
    local C = M.CFG
    local myTeam = Spring.GetMyTeamID()

    function self.NoteCreated(uid, defID, builderID)
        local N = WGt and WGt.Needs
        if not (builderID and N and N.GuardFor) then return end
        local key = N.GuardFor(builderID, defID)
        if key then self.born[uid] = key end
    end

    local function Own(uid, key)
        self.units[uid] = key
        self.freed[uid] = nil
        ARMY.Reserve(uid, "ANCHOR")
    end

    function self.Take(uid, defID)
        local key = self.born[uid]
        self.born[uid] = nil
        if not key then return false end
        local N = WGt and WGt.Needs
        if not (N and N.Guard and N.Guard(key)) then return false end
        Own(uid, key)
        return true
    end

    local function Release(uid, frame)
        self.units[uid] = nil
        ARMY.Unreserve(uid)
        ARMY.Release(uid)
        if Spring.GetUnitDefID(uid) then
            self.freed[uid] = frame
            if not C.TO_PUSH and offer then offer(uid, Spring.GetUnitDefID(uid)) end   -- (TO_PUSH: free -> heavy_push's squads)
        end
    end

    -- an armed ground enemy we can see within r of (x, z)?
    local function EnemyNear(x, z, r)
        for _, u in ipairs(Spring.GetUnitsInCylinder(x, z, r) or {}) do
            local t = Spring.GetUnitTeam(u)
            if t and not Spring.AreTeamsAllied(t, myTeam) then
                local d = UnitDefs[Spring.GetUnitDefID(u) or -1]
                if d and d.weapons and #d.weapons > 0 and not d.canFly then return true end
            end
        end
        return false
    end

    local function Live(g, frame) return g ~= nil and frame - (g.seen or 0) <= 90 end   -- (the record outlives its threat: listed in the last 3 s)

    function self.Step(frame)
        local N = WGt and WGt.Needs
        for uid in pairs(self.born) do if not Spring.GetUnitDefID(uid) then self.born[uid] = nil end end   -- (lab_orders counts the ones in production itself)
        -- RECALL: a freed anchor near a live guard's labs is taken back for it
        if N and N.Guards then
            local guards = N.Guards()
            for uid, f in pairs(self.freed) do
                if not Spring.GetUnitDefID(uid) or frame - f > C.FREED_KEEP_S * 30 then self.freed[uid] = nil
                else
                    local ux, _, uz = Spring.GetUnitPosition(uid)
                    local d = UnitDefs[Spring.GetUnitDefID(uid)]
                    local reach = math.max(C.RECALL_R, ((d and d.speed) or 0) * C.RECALL_S)
                    if ux then
                        for key, g in pairs(guards) do
                            if Live(g, frame) and g.bx and (ux - g.bx) ^ 2 + (uz - g.bz) ^ 2 <= reach * reach then
                                Own(uid, key)
                                Spring.Echo(string.format("[DEF] %d:%02d anchor %d recalled to %s (%.0f from its labs)", math.floor(frame / 1800),
                                    math.floor(frame / 30) % 60, uid, key, math.sqrt((ux - g.bx) ^ 2 + (uz - g.bz) ^ 2)))
                                break
                            end
                        end
                    end
                end
            end
        end
        local byKey = {}
        for uid, key in pairs(self.units) do
            if not Spring.GetUnitDefID(uid) then self.units[uid] = nil
            else byKey[key] = byKey[key] or {}; local l = byKey[key]; l[#l + 1] = uid end
        end
        for key, list in pairs(byKey) do
            local g = N and N.Guard and N.Guard(key)
            if g and g.bx then
                self.zone[key] = self.zone[key] or {}
                self.zone[key].x, self.zone[key].z = g.bx, g.bz
            end
            local zn = self.zone[key]
            if not Live(g, frame) then
                -- the threat is no longer listed: hold until the zone has been quiet QUIET_S
                if zn and EnemyNear(zn.x, zn.z, C.ZONE_R) then zn.quietF = nil
                elseif zn then zn.quietF = zn.quietF or frame end
                if not zn or frame - (zn.quietF or frame) >= C.QUIET_S * 30 then
                    for _, uid in ipairs(list) do Release(uid, frame) end
                    self.zone[key] = nil
                end
            else
                if zn then zn.quietF = nil end
                -- MOVE at the threat, spread across its approach
                local tx, tz = g.tx or g.px, g.tz or g.pz
                local dx, dz = tx - g.bx, tz - g.bz
                local dl = math.max(1, math.sqrt(dx * dx + dz * dz))
                local sx, sz = -dz / dl, dx / dl
                table.sort(list)
                for i, uid in ipairs(list) do
                    local off = (i - (#list + 1) / 2) * C.SPREAD
                    local x, z = tx + sx * off, tz + sz * off
                    ARMY.Claim(ARMY.PRIO.RESPOND, uid, { role = "ANCHOR", cmd = ARMY.CMD_MOVE, x = x, z = z, y = Spring.GetGroundHeight(x, z) }, frame)
                end
            end
        end
    end

    function self.Counts()
        local out = {}
        for uid, key in pairs(self.units) do out[key] = (out[key] or 0) + 1 end
        return out
    end

    function self.Owns(uid) return self.units[uid] ~= nil end
    return self
end

return M
