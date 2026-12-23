-- held.lua (lives in modules/data/)
-- Who holds what. The team's fighters - the starter and the specialists,
-- the ones that battle trainers - each hold the item that helps them most,
-- from what's in the bag or already held by one of them.
--
-- What an item is worth to a Pokemon, as a share of its moves' score (data/
-- moveset.lua): the game's own held effects (battle_data's held, from
-- ItemAttributes):
--   * a type booster (Charcoal, Mystic Water, NeverMeltIce, Pink Bow... x1.1
--     on that type): exactly what x1.1 on its moves of that type adds to its
--     set - nothing for a Pokemon without one;
--   * Leftovers 8% (a sixteenth of its HP back every turn), Scope Lens 6%
--     (critical hits twice as often), Quick Claw 5% (first ~1 turn in 4),
--     King's Rock 4% (a flinch now and then), BrightPowder 4%, Focus Band 3%,
--     a Gold Berry 3%, a Berry or a status berry 2%, MiracleBerry 2.5%;
--   * Amulet Coin: the starter's (prize money doubled - Joey's rematches);
--   * never: Cleanse Tag (fewer wild ones - this is a hunt), the Smoke Ball,
--     the Everstone, King's Rock on anyone for evolving.
-- The pairing: the biggest gain first, one item each, as many as the bag
-- has; an empty-handed one takes anything that helps, one holding something
-- swaps only for M.MIN_GAIN more (no shuffling items back and forth).
--
-- M.value and M.plan are plain functions on tables, tested offline.

local M = {}
local D, State, Moveset, Bag, Names
local log = print

M.MIN_GAIN = 0.02
M.FLAT = {
    HELD_LEFTOVERS = 0.08, HELD_CRITICAL_UP = 0.06, HELD_QUICK_CLAW = 0.05, HELD_FLINCH = 0.04,
    HELD_BRIGHTPOWDER = 0.04, HELD_FOCUS_BAND = 0.03, HELD_HEAL_STATUS = 0.025,
    HELD_HEAL_POISON = 0.02, HELD_HEAL_PARALYZE = 0.02, HELD_HEAL_SLEEP = 0.02, HELD_HEAL_BURN = 0.015,
    HELD_HEAL_FREEZE = 0.01, HELD_HEAL_CONFUSION = 0.015, HELD_RESTORE_PP = 0.01,
}
M.NEVER = {HELD_CLEANSE_TAG = true, HELD_ESCAPE = true, HELD_METAL_POWDER = true}
M.AMULET = 0.07     -- (on the starter)
M.fighters = nil    -- () -> {[fp] = "starter"/"specialist"} (play sets it)
M.party = nil       -- () -> the party with moves, stats, held item, fp (Fighter.party_mons)
M.enabled = true

local typeIds = nil
function M.setup(battleData, state, moveset, bag, names, logger)
    D, State, Moveset, Bag, Names = battleData, state, moveset, bag, names or {}
    log = logger or print
    typeIds = {}
    for id, n in pairs(D.types or {}) do typeIds[(n:gsub("_TYPE$", ""))] = id end
end

local function item_name(id)
    local n = D.items and D.items[id] or ("#" .. tostring(id))
    return (n:gsub("_", " "):lower():gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end))
end
M.item_name = item_name

-- What item id is worth to mon (a share of its moves' score), and why.
-- role: "starter" / "specialist".
function M.value(mon, id, role)
    local h = D.held and D.held[id]
    if not h then return 0, "no held effect" end
    local eff, param = h[1], h[2]
    if M.NEVER[eff] then return 0, "never" end
    if eff == "HELD_AMULET_COIN" then
        if role == "starter" then return M.AMULET, "prize money doubled (Joey)" end
        return 0, "only the starter"
    end
    if eff == "HELD_BERRY" then return param >= 30 and 0.03 or 0.02, "HP back once" end
    if M.FLAT[eff] then return M.FLAT[eff], eff:gsub("^HELD_", ""):lower():gsub("_", " ") end
    local t = eff:match("^HELD_(%u+)_BOOST$")
    if t and typeIds and typeIds[t] then
        local ids = {}
        for i, mv in ipairs(mon.moves or {}) do ids[i] = mv[1] end
        local s0 = Moveset.score(mon, ids)
        if s0 <= 0 then return 0, "no moves" end
        Moveset.boostType = typeIds[t]
        local ok, s1 = pcall(Moveset.score, mon, ids)
        Moveset.boostType = nil
        if not ok then return 0, "?" end
        local g = (s1 - s0) / s0
        local tn = t:lower():gsub("^%l", string.upper)
        if g <= 0 then return 0, "no " .. tn .. " hits" end
        return g, string.format("its %s hits +10%%", tn)
    end
    return 0, "no use to it"
end

-- Who holds what: mons = {{i = party slot, mon, role, holds = item id or 0}},
-- bag = {[id] = count}. Returns the changes {{i, id, gain, why}} - the
-- biggest gains first.
function M.plan(mons, bag)
    local have = {}
    for id, n in pairs(bag or {}) do if n > 0 then have[id] = n end end
    for _, e in ipairs(mons) do if e.holds and e.holds ~= 0 then have[e.holds] = (have[e.holds] or 0) + 1 end end
    -- every pair worth something
    local pairs_ = {}
    for _, e in ipairs(mons) do
        for id in pairs(have) do
            local v, why = M.value(e.mon, id, e.role)
            if v > 0 then pairs_[#pairs_ + 1] = {e = e, id = id, v = v, why = why} end
        end
    end
    table.sort(pairs_, function(a, b)
        if a.v ~= b.v then return a.v > b.v end
        if a.e.i ~= b.e.i then return a.e.i < b.e.i end
        return a.id < b.id
    end)
    local given, left = {}, {}
    for id, n in pairs(have) do left[id] = n end
    for _, p in ipairs(pairs_) do
        if not given[p.e.i] and (left[p.id] or 0) > 0 then
            given[p.e.i] = p
            left[p.id] = left[p.id] - 1
        end
    end
    local out = {}
    for _, e in ipairs(mons) do
        local p = given[e.i]
        if p and p.id ~= e.holds then
            -- (empty-handed: anything that helps; holding something: only
            -- for M.MIN_GAIN more)
            local holding = e.holds and e.holds ~= 0
            local now = holding and M.value(e.mon, e.holds, e.role) or 0
            if (not holding and p.v > 0) or (holding and p.v - now >= M.MIN_GAIN) then
                out[#out + 1] = {i = e.i, id = p.id, gain = p.v, why = p.why, was = e.holds}
            end
        end
    end
    table.sort(out, function(a, b) return a.gain > b.gain end)
    return out
end

-- The bag's holdable items: {[id] = count} (the Items pocket).
local function bag_items()
    local out = {}
    local n = State.read8(0xD892)
    if n > 20 then n = 0 end
    for i = 0, n - 1 do
        local id, q = State.read8(0xD893 + i * 2), State.read8(0xD894 + i * 2)
        if D.held and D.held[id] then out[id] = (out[id] or 0) + q end
    end
    return out
end

-- What the pairing depends on, as one string: the bag's holdable items and
-- each fighter in the party (slot, role, item, level, moves). The same key
-- as last time: nothing to give that wasn't before (play's Walker.held -
-- checked before every walk step, so it must be cheap). nil: can't tell.
function M.key()
    if not M.enabled or not M.fighters or not M.party then return nil end
    local roles = M.fighters() or {}
    local t = {}
    local bag = bag_items()
    local ids = {}
    for id in pairs(bag) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do t[#t + 1] = id .. "x" .. bag[id] end
    t[#t + 1] = "|"
    for i, m in ipairs(M.party() or {}) do
        if m.fp and roles[m.fp] and not m.egg then
            t[#t + 1] = string.format("%d:%s:%s:%d:%d", i, tostring(m.fp), tostring(roles[m.fp]), m.item or 0, m.level or 0)
            for k = 1, 4 do local mv = m.moves and m.moves[k]; t[#t + 1] = mv and mv[1] or 0 end
        end
    end
    return table.concat(t, ",")
end

-- Give the team's fighters in the party what helps them most. Standing in
-- the overworld. Returns how many were given, and true when a give didn't
-- go through (worth another try later).
function M.equip(opts)
    opts = opts or {}
    if not M.enabled or not M.fighters or not Bag or not Bag.give then return 0 end
    local say = opts.say or log
    local roles = M.fighters() or {}
    local party = opts.party or (M.party and M.party()) or {}
    local mons = {}
    for i, m in ipairs(party) do
        if m.fp and roles[m.fp] and not m.egg then mons[#mons + 1] = {i = i, mon = m, role = roles[m.fp], holds = m.item or 0} end
    end
    if #mons == 0 then return 0 end
    local count = bag_items()
    local plan = M.plan(mons, count)
    -- (the plan can hand on what a teammate holds now - Gyarados's Quick
    -- Claw to Houndoom: that give waits for the swap that puts it back in
    -- the bag; biggest gain first, it went first and found no Quick Claw -
    -- the Gold run, 2026-12-17, 13 of those. Passes: each give only once
    -- its item is in the bag; one never freed is left for later)
    local todo = {}
    for _, c in ipairs(plan) do todo[#todo + 1] = c end
    local ready = {}
    local moved = true
    while moved and #todo > 0 do
        moved = false
        for k = 1, #todo do
            local c = todo[k]
            if c and (count[c.id] or 0) > 0 then
                ready[#ready + 1] = c
                count[c.id] = count[c.id] - 1
                if c.was and c.was ~= 0 then count[c.was] = (count[c.was] or 0) + 1 end
                todo[k] = false
                moved = true
            end
        end
        local rest = {}
        for _, c in ipairs(todo) do if c then rest[#rest + 1] = c end end
        todo = rest
    end
    plan = ready
    local n, failed = 0, false
    for _, c in ipairs(plan) do
        -- (one already given out by this plan to someone else: the bag's
        -- count is read again by Bag.give's menus)
        local name = Names[party[c.i].species] or ("#" .. party[c.i].species)
        local ok, why = Bag.give(c.id, c.i)
        if ok then
            n = n + 1
            say(string.format("Gave %s to %s to hold (%s, +%d%%)%s.", item_name(c.id), name, c.why, math.floor(c.gain * 100 + 0.5),
                (c.was and c.was ~= 0) and (" - the " .. item_name(c.was) .. " back in the bag") or ""))
        else
            failed = true
            say(string.format("(Couldn't give %s to %s: %s.)", item_name(c.id), name, tostring(why)))
            -- (only a battle ends the round - one failed give doesn't drop
            -- the rest of the plan; the s3 replays, 2026-11-16)
            if why == "a battle started" then break end
        end
    end
    return n, failed
end

return M
