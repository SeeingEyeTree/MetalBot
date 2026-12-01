-- bar_framework/behaviors/demon_press.lua
-- Demons in a fight (user 2026-11-09): "I want to see demons fighting more, it looked like they were being too hesitant ... they should keep the
-- pressure on and try and fire where they can.  They only have 500 range so they need to get closeish.  If a demon is behind another demon I believe
-- it cannot shoot through it ... move them in a line and try to keep them firing.  Enemy towards move back, enemy moving away move forward."
-- (range_kite used maxWeaponRange, which for the Demon is its 700-range AA weapon: it held ground enemies at ~600, out of its 500 flamer's reach.)
--
-- Per unit, every `period` frames (behavior_host cfg.period), with the nearest armed ground enemy within scan_mult x the GROUND weapon range R and
-- where it will be in lead_s seconds (its velocity relative to ours):
--   * it outranges us                       -> close in to close_to x R (backing off only feeds it free shots);
--   * predicted distance > hold_hi x R      -> step in to press_to x R of its predicted spot (out of reach, or moving away);
--   * closing and predicted < back_lo x R   -> a short step back to back_to x R (it walks into us);
--   * otherwise in the band                 -> hold and fire, unless another Demon stands in the line of fire (within lane_w of it): then
--                                              sidestep to the freer side, so the line stays abreast and every gun fires.
-- No enemy near -> nothing (click_army moves the line).  Not while defending (ctx.Defending), not under retreat_hp (unit_runtime's pull back and
-- repair owns the unit).
--
-- ctx needs:  ctx.EnemiesNear(x, z, r) -> { {uid, x, z, range, value, mobile, vx, vz} }
-- optional:   ctx.Defending(uid)   ctx.Clamp(x, z)

local M = {
    name = "demon_press",
    cfg = {
        period     = 4,      -- frames between decisions (behavior_host runs it between its ticks)
        gap        = 8,      -- frames: a changed order of the same kind may follow this soon (host:Order gap)
        scan_mult  = 1.8,    -- look for enemies within this x our ground range
        lead_s     = 0.6,    -- predict the enemy this far ahead
        hold_hi    = 0.88,   -- predicted distance above this x R: step in
        press_to   = 0.72,   -- ...to this x R
        back_lo    = 0.55,   -- closing and predicted under this x R: step back
        back_to    = 0.7,
        close_to   = 0.6,    -- an enemy that outranges us: close to this x R
        min_step   = 80,
        lane_w     = 70,     -- a friend within this of the line of fire blocks it
        sidestep   = 110,
        retreat_hp = 0.30,   -- unit_runtime RETREAT_HP: below it the pull back / repair owns the unit
        hold_f     = 12,     -- frames a decision holds the unit (others keep their hands off)
        range_fallback = 500,
        log_every  = 300,
    },
}

local CMD_MOVE, CMD_FIGHT = 10, 16

local rangeCache = {}
-- The longest weapon that can hit ground targets (the Demon's 700 AA weapon does not count).
local function GroundRange(def, cfg)
    local r = rangeCache[def]
    if r then return r end
    r = 0
    local ud = UnitDefs and UnitDefs[def]
    for _, w in ipairs((ud and ud.weapons) or {}) do
        local ot = w.onlyTargets
        local airOnly = ot and ot.vtol and not ot.surface and not ot.notair
        local wd = WeaponDefs and WeaponDefs[w.weaponDef]
        if not airOnly and wd and (wd.range or 0) > r then r = wd.range end
    end
    if r <= 0 then r = tonumber(ud and ud.customParams and ud.customParams.maxrange) or cfg.range_fallback end
    rangeCache[def] = r
    return r
end
M.GroundRange = GroundRange

function M.Init(st)
    st.logF, st.n = -1e9, { back = 0, press = 0, close = 0, lane = 0, hold = 0 }
end

local function Order(host, frame, uid, cmd, x, z, cfg, ctx)
    if ctx.Clamp then x, z = ctx.Clamp(x, z) end
    host:Order(frame, uid, cmd, x, z, nil, cfg.gap)
    if host.Hold then host:Hold(uid, frame + cfg.hold_f) end
end

function M.Update(st, group, ctx, frame, host)
    local cfg = group.cfg
    local claimed, any = {}, false
    for _, u in ipairs(group.list) do
        if not (ctx.Defending and ctx.Defending(u.uid)) and u.hp >= cfg.retreat_hp then
            local R = GroundRange(u.def, cfg)
            local near, nd
            for _, e in ipairs(ctx.EnemiesNear(u.x, u.z, R * cfg.scan_mult) or {}) do
                local d = math.sqrt((u.x - e.x) ^ 2 + (u.z - e.z) ^ 2)
                if not nd or d < nd then near, nd = e, d end
            end
            if near then
                local mvx, mvz = 0, 0
                if Spring.GetUnitVelocity then
                    local a, _, b = Spring.GetUnitVelocity(u.uid)
                    mvx, mvz = (a or 0) * 30, (b or 0) * 30
                end
                local ex, ez = near.x + (near.vx or 0) * cfg.lead_s, near.z + (near.vz or 0) * cfg.lead_s
                local rx, rz = u.x - near.x, u.z - near.z                         -- from the enemy to us
                local rl = math.max(1, math.sqrt(rx * rx + rz * rz))
                rx, rz = rx / rl, rz / rl
                local closing = ((near.vx or 0) - mvx) * rx + ((near.vz or 0) - mvz) * rz
                local pd = nd - closing * cfg.lead_s
                local kind
                if (near.range or 0) >= R and near.mobile then
                    if pd > cfg.close_to * R + 50 then
                        kind = "close"
                        Order(host, frame, u.uid, CMD_MOVE, ex + rx * cfg.close_to * R, ez + rz * cfg.close_to * R, cfg, ctx)
                    end
                elseif pd > cfg.hold_hi * R then
                    kind = "press"
                    Order(host, frame, u.uid, CMD_MOVE, ex + rx * cfg.press_to * R, ez + rz * cfg.press_to * R, cfg, ctx)
                elseif near.mobile and closing > 0 and pd < cfg.back_lo * R then
                    kind = "back"
                    local step = math.max(cfg.min_step, cfg.back_to * R - pd)
                    Order(host, frame, u.uid, CMD_MOVE, u.x + rx * step, u.z + rz * step, cfg, ctx)
                end
                if not kind then
                    -- in the band: is another Demon in the line of fire?
                    local fx, fz = -rx, -rz                                       -- toward the enemy
                    local block
                    for _, o in ipairs(group.list) do
                        if o.uid ~= u.uid then
                            local ox, oz = o.x - u.x, o.z - u.z
                            local along = ox * fx + oz * fz
                            if along > 0 and along < nd then
                                local lat = ox * -fz + oz * fx
                                if math.abs(lat) < cfg.lane_w then block = lat; break end
                            end
                        end
                    end
                    if block then
                        kind = "lane"
                        local side = (block >= 0) and -1 or 1                     -- away from the blocker
                        local px, pz = -fz * side, fx * side
                        Order(host, frame, u.uid, CMD_MOVE, u.x + px * cfg.sidestep, u.z + pz * cfg.sidestep, cfg, ctx)
                    else
                        kind = "hold"
                        host:Order(frame, u.uid, CMD_FIGHT, u.x, u.z)              -- stand and fire (de-duplicated by the host)
                        if host.Hold then host:Hold(u.uid, frame + cfg.hold_f) end
                    end
                end
                st.n[kind] = st.n[kind] + 1
                claimed[u.uid], any = true, true
            end
        end
    end
    if any and frame - st.logF >= cfg.log_every then
        st.logF = frame
        local sec = math.floor(frame / 30)
        Spring.Echo(string.format("[DPRESS] %d:%02d %d Demon(s): decisions so far press %d, close %d, hold %d, lane %d, back %d",
            math.floor(sec / 60), sec % 60, #group.list, st.n.press, st.n.close, st.n.hold, st.n.lane, st.n.back))
    end
    return any and claimed or nil
end

function M.Describe(cfg)
    return string.format("Demons press: keep the nearest ground enemy at %d-%d%% of the ground range (step in / back by its predicted spot), sidestep a friend in the line of fire",
        math.floor(cfg.back_lo * 100), math.floor(cfg.hold_hi * 100))
end

return M
