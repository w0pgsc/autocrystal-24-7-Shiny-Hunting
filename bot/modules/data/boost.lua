-- boost.lua (lives in modules/data/)
-- Uses the items that make a team member stronger for good: vitamins and PP Ups, used on the team as soon as
-- they're in the bag - they never sit in a slot, and the full bag's
-- pick-up rule (data/items.lua) never leaves them on the ground.
--
-- Who gets what - the most use per item:
--   * CARBOS (Speed), HP UP: the catcher first (outspeeding and lasting is
--     what makes a catch safe), then the fighters;
--   * PROTEIN to the fighter that hits physically (Attack over Special),
--     CALCIUM to the one that hits specially, IRON to any fighter;
--   * PP UP: the catcher's sleep move first (fewer Center trips for PP),
--     then the fighters' moves with the fewest PP.
-- In Gen 2 a vitamin only works while that stat's stat exp is under 25600
-- (its high byte under 100: VitaminEffect's "won't have any effect"); a
-- move takes 3 PP Ups at most (the top 2 bits of its PP byte). Those are
-- read from the party struct, so nothing is used for no effect.
-- RARE CANDY is kept, not used here (a level-up can bring an evolution or
-- a move question; the bag's menus answer those with B).
--
-- M.plan is a plain function on tables, tested offline.

local M = {}
local D, State, Bag, Names
local log = print

M.enabled = true
M.roles = nil       -- () -> {[fp] = "catcher" / "starter" / "specialist"} (play sets it)
M.sleep_slot = nil  -- (mon) -> the move slot (1-4) of its sleep move, or nil (play sets it)

local PARTY, PARTY_LEN, PARTY_COUNT = 0xDCDF, 0x30, 0xDCD7
local STATEXP = {HP = 11, ATK = 13, DEF = 15, SPD = 17, SPC = 19}   -- (high bytes, big-endian words)
M.STATEXP_CAP = 100          -- (high byte: 25600)
M.VITAMIN = {HP_UP = "HP", PROTEIN = "ATK", IRON = "DEF", CARBOS = "SPD", CALCIUM = "SPC"}
M.ORDER = {"CARBOS", "HP_UP", "PROTEIN", "CALCIUM", "IRON", "PP_UP"}
local ROLE_RANK = {catcher = 1, starter = 2, specialist = 3}

function M.setup(battleData, state, bag, names, logger)
    D, State, Bag, Names = battleData, state, bag, names or {}
    if logger then log = logger end
end

local function id_of(name)
    for id, n in pairs(D.items) do if n == name then return id end end
end
M.id_of = id_of

local function base_pp(moveId)
    local m = D.moves and D.moves[moveId]
    return m and m[6] or 0
end

-- mons: {i, role, level, statexp = {HP = hi, ...}, moves = {id...}, ppups =
-- {n...}, atk, sat, sleep = slot or nil}; bag: {[name] = count}.
-- -> the next use: {i, item = name, stat = key or nil, move = slot or nil, why}
-- or nil.
function M.plan(mons, bag)
    local function by(list, rank)
        table.sort(list, function(a, b)
            local ra, rb = rank(a), rank(b)
            if ra ~= rb then return ra < rb end
            if (a.level or 0) ~= (b.level or 0) then return (a.level or 0) > (b.level or 0) end
            return a.i < b.i
        end)
        return list[1]
    end
    for _, item in ipairs(M.ORDER) do
        if (bag[item] or 0) > 0 then
            local stat = M.VITAMIN[item]
            if stat then
                local fits = {}
                for _, m in ipairs(mons) do
                    if (m.statexp[stat] or 0) < M.STATEXP_CAP then
                        local ok = true
                        if item == "PROTEIN" then ok = m.role ~= "catcher" and (m.atk or 0) >= (m.sat or 0) end
                        if item == "CALCIUM" then ok = m.role ~= "catcher" and (m.sat or 0) > (m.atk or 0) end
                        if item == "IRON" then ok = m.role ~= "catcher" end
                        if ok then fits[#fits + 1] = m end
                    end
                end
                local m = by(fits, function(x)
                    if item == "CARBOS" or item == "HP_UP" then return ROLE_RANK[x.role] or 9 end
                    return x.role == "catcher" and 9 or 1
                end)
                if m then
                    return {i = m.i, item = item, stat = stat,
                        why = (m.role == "catcher") and "the catcher" or ("a " .. (m.role or "team member"))}
                end
            else
                -- PP UP: the catcher's sleep move, then the fewest-PP moves
                local best, bestKey = nil, nil
                for _, m in ipairs(mons) do
                    for k = 1, 4 do
                        local mv = m.moves[k]
                        if mv and mv ~= 0 and (m.ppups[k] or 0) < 3 and base_pp(mv) > 1 then
                            local key
                            if m.role == "catcher" then
                                key = (m.sleep == k) and 0 or nil
                            else
                                key = 100 + base_pp(mv)
                            end
                            if key and (not bestKey or key < bestKey) then best, bestKey = {m = m, k = k}, key end
                        end
                    end
                end
                if best then
                    return {i = best.m.i, item = item, move = best.k,
                        why = bestKey == 0 and "the catcher's sleep move" or "the move with the fewest PP"}
                end
            end
        end
    end
    return nil
end

local function r(a) return State.read8(a) end

-- The party as plan() wants it (the team's members only: M.roles).
function M.mons()
    local roles = M.roles and M.roles() or {}
    local Family = require("data.family")
    local out = {}
    for i = 1, math.min(r(PARTY_COUNT), 6) do
        local b = PARTY + (i - 1) * PARTY_LEN
        if r(PARTY_COUNT + i) ~= 0xFD then
            local fp = Family.fp(r(b), r(b + 21), r(b + 22), r(b + 6) * 256 + r(b + 7))
            local role = roles[fp]
            if role then
                local m = {i = i, role = role, species = r(b), level = r(b + 31), statexp = {}, moves = {}, ppups = {},
                    atk = r(b + 38) * 256 + r(b + 39), sat = r(b + 44) * 256 + r(b + 45)}
                for s, off in pairs(STATEXP) do m.statexp[s] = r(b + off) end
                for k = 1, 4 do m.moves[k] = r(b + 2 + k - 1); m.ppups[k] = r(b + 23 + k - 1) >> 6 end
                if role == "catcher" and M.sleep_slot then m.sleep = M.sleep_slot(i) end
                out[#out + 1] = m
            end
        end
    end
    return out
end

local function bag_names()
    local out = {}
    local n = r(0xD892)
    for k = 0, math.min(n, 20) - 1 do
        local id, q = r(0xD893 + 2 * k), r(0xD894 + 2 * k)
        local name = D.items[id]
        if name then out[name] = (out[name] or 0) + q end
    end
    return out
end

-- What use depends on: the boost items in the bag and the team's stat exp /
-- PP Ups. The same key as last time: nothing new to use (cheap - checked
-- before walk steps).
function M.key()
    if not M.enabled or not M.roles then return nil end
    local bag = bag_names()
    local t = {}
    for _, item in ipairs(M.ORDER) do t[#t + 1] = item .. "x" .. (bag[item] or 0) end
    for _, m in ipairs(M.mons()) do
        t[#t + 1] = string.format("%d:%s:%d:%d:%d:%d:%d:%d", m.i, m.role, m.statexp.HP, m.statexp.ATK, m.statexp.DEF,
            m.statexp.SPD, m.statexp.SPC, m.ppups[1] + 4 * m.ppups[2] + 16 * m.ppups[3] + 64 * m.ppups[4])
    end
    return table.concat(t, ",")
end

-- Use what the plan says, one at a time, till nothing's left to use.
-- Standing in the overworld. Returns how many were used, and true when one
-- didn't go through (worth another try later).
local NICE = {HP = "HP", ATK = "Attack", DEF = "Defense", SPD = "Speed", SPC = "Special"}
function M.use_all(opts)
    opts = opts or {}
    if not M.enabled or not Bag or not Bag.use_boost then return 0 end
    local say = opts.say or log
    local n, failed, skip = 0, false, {}
    for _ = 1, 30 do
        local mons = {}
        for _, m in ipairs(M.mons()) do
            if not skip[m.i] then mons[#mons + 1] = m end
        end
        local job = M.plan(mons, bag_names())
        if not job then break end
        local b = PARTY + (job.i - 1) * PARTY_LEN
        local name = Names[r(b)] or ("#" .. r(b))
        local worked
        if job.stat then
            local addr, before = b + STATEXP[job.stat], r(b + STATEXP[job.stat])
            worked = function() return r(addr) > before end
        else
            local addr, before = b + 23 + job.move - 1, r(b + 23 + job.move - 1) >> 6
            worked = function() return (r(addr) >> 6) > before end
        end
        local itemName = (job.item:gsub("_", " "))
        local ok, why = Bag.use_boost(id_of(job.item), job.i, job.move, worked)
        if ok then
            n = n + 1
            if job.stat then
                say(string.format("Used %s on %s (%s) - its %s for good.", itemName, name, job.why, NICE[job.stat]))
            else
                local mv = D.moves[r(b + 2 + job.move - 1)]
                say(string.format("Used PP UP on %s's %s (%s) - more PP for good.", name,
                    mv and mv[1]:gsub("_", " ") or "move", job.why))
            end
        else
            failed = true
            say(string.format("(Couldn't use %s on %s: %s.)", itemName, name, tostring(why)))
            if why == "a battle started" then break end
            skip[job.i] = true
        end
    end
    return n, failed
end

return M
