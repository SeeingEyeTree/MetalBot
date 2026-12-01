-- bar_framework/behaviors/group_kite.lua  (user 2026-11-25: range kite spreads the units out; they need to kite while staying as a group)
-- range_kite for a GROUP: units that stand together step back together, so the enemy gets no flank and every unit can focus fire.
--
-- The units of the behaviour's cohort are clustered (units within cluster_r of each other, so two groups on opposite sides of the map are two
-- clusters).  Per cluster:
--   FRONT   the distance of the nearest enemy armed mobile ground unit to ANY unit of the cluster (not to each unit: that was the scatter).
--   KITE    the front is inside edge x range, the enemy does not outrange us, and it is not much faster than the cluster (speed_ratio: a
--           faster enemy catches a backing-off unit and gets free shots, so the cluster stands and fights).
--           Every unit moves by the SAME vector (away from the enemy's centre, step = back_to x range - front, at most max_step),
--           so the formation keeps its shape; a unit further than cohere_r from the cluster's centre is pulled back toward it on the way.
--   HOLD    all units hold for the step's time at the SLOWEST unit's speed, then the cluster is re-evaluated together.
--   ODDS    when the enemy's value near the front is above odds x ours the cluster kites, otherwise it stands (a hp-heavy cluster ahead
--           on value soaks and fires instead of giving ground); odds = 0 always kites.
--
-- ctx needs:  ctx.EnemiesNear(x, z, r) -> { {uid, x, z, range, value, mobile, vx, vz, speed?} }, optional ctx.Range(def), ctx.Speed(def),
--             ctx.Value(def), ctx.Defending(uid), ctx.Clamp(x, z)
local M = {
    name = "group_kite",
    cfg = {
        edge          = 0.85,   -- kite when the front enemy is inside this share of our range
        back_to       = 0.95,
        min_step      = 100,
        max_step      = 320,
        outranged     = 1.0,    -- enemy range >= this x ours: do not kite
        scan_mult     = 1.3,
        speed_ratio   = 1.15,   -- enemy faster than this x our slowest unit: stand and fight instead
        cluster_r     = 450,    -- units within this chain-distance are one cluster
        cohere_r      = 220,    -- stragglers further than this from the cluster centre come back toward it
        odds          = 0.0,    -- kite only while enemy value near > odds x ours (0 = always kite when the other rules say so)
        hold_scale    = 1.0,
        speed_fallback = 50,
        range_fallback = 0,
        stagger       = false,  -- only the units whose OWN nearest enemy is inside edge x range step back (the rest keep firing); the step
                                -- uses the cluster's shared direction and ends within cohere_r of the cluster centre, so the front rotates, not scatters
        log_every     = 300,
    },
}

local CMD_MOVE = 10

function M.Init(st) st.holdUntil, st.logF, st.n = {}, -1e9, 0 end

local function Range(ctx, def, cfg)
    local r = ctx.Range and ctx.Range(def)
    if not r and UnitDefs and UnitDefs[def] then r = UnitDefs[def].maxWeaponRange end
    return (r and r > 0) and r or cfg.range_fallback
end
local function Speed(ctx, def, cfg)
    local s = ctx.Speed and ctx.Speed(def)
    if not s and UnitDefs and UnitDefs[def] then s = UnitDefs[def].speed end
    return (s and s > 0) and s or cfg.speed_fallback
end
local function Value(ctx, def)
    if ctx.Value then return ctx.Value(def) end
    local d = UnitDefs and UnitDefs[def]
    return d and ((d.metalCost or 0) + (d.energyCost or 0) / 70) or 0
end

-- chain clusters: a unit joins the cluster of any unit within r of it
local function Clusters(list, r)
    local out, seen = {}, {}
    local r2 = r * r
    for i = 1, #list do
        if not seen[i] then
            local cl, stack = {}, { i }
            seen[i] = true
            while #stack > 0 do
                local a = table.remove(stack)
                cl[#cl + 1] = list[a]
                for j = 1, #list do
                    if not seen[j] then
                        local dx, dz = list[a].x - list[j].x, list[a].z - list[j].z
                        if dx * dx + dz * dz <= r2 then seen[j] = true; stack[#stack + 1] = j end
                    end
                end
            end
            out[#out + 1] = cl
        end
    end
    return out
end

function M.Update(st, group, ctx, frame, host)
    local cfg = group.cfg
    local claimed, any = {}, false
    local units = {}
    for _, u in ipairs(group.list) do
        if not (ctx.Defending and ctx.Defending(u.uid)) then units[#units + 1] = u end
    end
    for _, cl in ipairs(Clusters(units, cfg.cluster_r)) do
        local n = #cl
        local cx, cz, vo, R, minSpeed = 0, 0, 0, 1e9, 1e9
        for _, u in ipairs(cl) do
            cx, cz = cx + u.x, cz + u.z
            vo = vo + Value(ctx, u.def)
            local r = Range(ctx, u.def, cfg)
            if r > 0 and r < R then R = r end            -- the cluster kites at its SHORTEST range (everyone must still reach)
            minSpeed = math.min(minSpeed, Speed(ctx, u.def, cfg))
        end
        cx, cz = cx / n, cz / n
        local holding = true
        for _, u in ipairs(cl) do if frame >= (st.holdUntil[u.uid] or -1) then holding = false end end
        if holding then
            for _, u in ipairs(cl) do claimed[u.uid], any = true, true end
        elseif R < 1e8 then
            local span = 0
            for _, u in ipairs(cl) do span = math.max(span, math.sqrt((u.x - cx) ^ 2 + (u.z - cz) ^ 2)) end
            local front, near, ev, ex, ez, esp, enemyRange = 1e18, 0, 0, 0, 0, 0, 0
            for _, e in ipairs(ctx.EnemiesNear(cx, cz, R * cfg.scan_mult + span) or {}) do
                if e.mobile then
                    local d = 1e18
                    for _, u in ipairs(cl) do
                        local dd = (u.x - e.x) ^ 2 + (u.z - e.z) ^ 2
                        if dd < d then d = dd end
                    end
                    d = math.sqrt(d)
                    if d <= R * cfg.scan_mult then
                        near = near + 1
                        local w = math.max(1, e.value or 1)
                        ev, ex, ez = ev + w, ex + e.x * w, ez + e.z * w
                        local sp = e.speed or math.sqrt((e.vx or 0) ^ 2 + (e.vz or 0) ^ 2)
                        if sp > esp then esp = sp end
                        if (e.range or 0) > enemyRange then enemyRange = e.range or 0 end
                        if d < front then front = d end
                    end
                end
            end
            local kite = near > 0 and front < cfg.edge * R and enemyRange < cfg.outranged * R
                and esp <= cfg.speed_ratio * minSpeed and (cfg.odds <= 0 or ev > cfg.odds * vo)
            if kite then
                ex, ez = ex / ev, ez / ev
                local dx, dz = cx - ex, cz - ez
                local dd = math.sqrt(dx * dx + dz * dz)
                if dd < 1 then dx, dz, dd = 1, 0, 1 end
                dx, dz = dx / dd, dz / dd
                local step = math.min(cfg.max_step, math.max(cfg.min_step, cfg.back_to * R - front))
                for _, u in ipairs(cl) do
                    local own = 1e18
                    if cfg.stagger then
                        for _, e in ipairs(ctx.EnemiesNear(u.x, u.z, R * cfg.edge + 1) or {}) do
                            if e.mobile then
                                local d = math.sqrt((u.x - e.x) ^ 2 + (u.z - e.z) ^ 2)
                                if d < own then own = d end
                            end
                        end
                    end
                    if cfg.stagger and frame < (st.holdUntil[u.uid] or -1) then
                        claimed[u.uid], any = true, true         -- its step is still under way
                    elseif cfg.stagger and own >= cfg.edge * R then
                        claimed[u.uid], any = nil, any          -- not in danger: keeps fighting
                    else
                    local ustep = cfg.stagger and math.min(cfg.max_step, math.max(cfg.min_step, cfg.back_to * R - own)) or step
                    -- the same displacement for everyone; a straggler also drifts toward the centre
                    local ox, oz = u.x - cx, u.z - cz
                    local od = math.sqrt(ox * ox + oz * oz)
                    local px, pz = 0, 0
                    if od > cfg.cohere_r then px, pz = -ox / od * (od - cfg.cohere_r), -oz / od * (od - cfg.cohere_r) end
                    local x, z = u.x + dx * ustep + px, u.z + dz * ustep + pz
                    if ctx.Clamp then x, z = ctx.Clamp(x, z) end
                    host:Order(frame, u.uid, CMD_MOVE, x, z)
                    local hold = frame + math.floor(ustep / minSpeed * 30 * cfg.hold_scale)
                    st.holdUntil[u.uid] = hold
                    if host.Hold then host:Hold(u.uid, hold) end
                    claimed[u.uid], any = true, true
                    end
                end
                st.n = st.n + 1
                if frame - st.logF >= cfg.log_every then
                    st.logF = frame
                    Spring.Echo(string.format("[GKITE] f%d cluster of %d steps back %dm: front enemy %dm (our range %d, %d enemies, enemy speed %d vs %d), %d steps so far",
                        frame, n, step, front, R, near, esp, minSpeed, st.n))
                end
            end
        end
    end
    return any and claimed or nil
end

function M.Describe(cfg)
    return string.format("range kite as a group: the cluster steps back together (front enemy inside %d%% of the shortest range), not from faster enemies",
        math.floor(cfg.edge * 100))
end

return M
