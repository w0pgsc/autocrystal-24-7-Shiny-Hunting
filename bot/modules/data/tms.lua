-- tms.lua (lives in modules/data/)
-- Who learns which TM. TMs break after one
-- use in Gold/Silver/Crystal, so each goes to whoever gains most:
--   * until the Elite Four (fewer than 8 Johto badges): kept in the bag -
--     unless one of the team's fighters (the starter, a specialist) in the
--     party gets enough more from it on its current moves (data/moveset.lua's
--     set score) - then taught right away: M.ONE_COPY (40%) for a TM there's
--     only one of (an item ball, a gift, a gym), M.SHOP (20%) for one a store
--     sells (Headbutt, the punches... - another can be bought).
-- Only TMs its species can learn (battle_data's tmcompat), never over an
-- HM move; data/moveset.lua picks the slot.
--
-- M.plan and M.phase are plain functions on tables, tested offline.

local M = {}
local D, State, Moveset, Bag, Names
local log = print

M.ONE_COPY, M.SHOP = 0.40, 0.20
M.MARGIN = 0.02
-- HMs as attacks too: the attacking ones only, any number of fighters (an HM isn't used
-- up), but only at M.HM_GAIN or more, before the Elite Four or at it - an
-- HM move can't be forgotten (only the Move Deleter in Blackthorn), so a
-- small gain now could block a better move later.
M.HM_USEFUL = {HM_SURF = true, HM_STRENGTH = true, HM_WATERFALL = true, HM_FLY = true}
M.HM_GAIN = 0.20
local function is_hm(n) return n > 50 and n <= 57 end
M.is_hm = is_hm
-- The TMs a store sells (data/items.lua's TM counters, the Game Corners).
M.SHOP_TMS = {TM_THUNDERPUNCH = true, TM_FIRE_PUNCH = true, TM_ICE_PUNCH = true, TM_HEADBUTT = true, TM_ROCK_SMASH = true,
    TM_HIDDEN_POWER = true, TM_SUNNY_DAY = true, TM_PROTECT = true, TM_RAIN_DANCE = true, TM_SANDSTORM = true,
    TM_THUNDER = true, TM_BLIZZARD = true, TM_FIRE_BLAST = true, TM_HYPER_BEAM = true, TM_DOUBLE_TEAM = true, TM_PSYCHIC_M = true}
-- need_headbutt() -> true from the second section on (play sets it): a team
-- member must know Headbutt for the Headbutt trees.
M.need_headbutt = nil
M.fighters = nil    -- () -> {[fp] = "starter"/"specialist"} (play sets it)
M.party = nil       -- () -> the party with moves, stats, fp (Fighter.party_mons)
M.enabled = true
local saidPhase = nil

local A = {tmsHms = 0xD859, johtoBadges = 0xD857}

function M.setup(battleData, state, moveset, bag, names, logger)
    D, State, Moveset, Bag, Names = battleData, state, moveset, bag, names or {}
    log = logger or print
    saidPhase = nil
end

-- "hold" (before the Elite Four) or "share" (8 Johto badges: facing them).
function M.phase(badgeByte)
    local b, n = badgeByte or State.read8(A.johtoBadges), 0
    for k = 0, 7 do if (b >> k) & 1 == 1 then n = n + 1 end end
    return n >= 8 and "share" or "hold"
end

local function tm_name(n)
    local t = D.tms and D.tms[n]
    local s = t and t[2] or ("TM" .. n)
    s = s:gsub("^TM_", ""):gsub("^HM_", ""):gsub("_M$", ""):gsub("_", " ")
    return (is_hm(n) and "HM " or "TM ") .. (s:lower():gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end))
end
M.tm_name = tm_name

-- The TM's move id.
function M.move_of(n)
    local t = D.tms and D.tms[n]
    if not t then return nil end
    local want = t[2]:gsub("^TM_", ""):gsub("^HM_", "")
    for id, m in pairs(D.moves) do if m[1] == want then return id end end
    return nil
end

function M.can_learn(species, n)
    if is_hm(n) then
        -- (hmcompat holds the HM moves themselves)
        local id = M.move_of(n)
        for _, x in ipairs(D.hmcompat and D.hmcompat[species] or {}) do if x == id then return true end end
        return false
    end
    for _, x in ipairs(D.tmcompat and D.tmcompat[species] or {}) do if x == n then return true end end
    return false
end

-- Whether a TM still in the bag (left: {[n] = count}) gets mon's moves to
-- at least s1 - then an HM, which can never be forgotten, waits.
function M.tm_beats(mon, s1, left)
    for n, c in pairs(left) do
        if not is_hm(n) and c > 0 and M.can_learn(mon.species, n) then
            local id = M.move_of(n)
            local slot, _, t1 = id and Moveset.consider(mon, id, nil)
            if slot and t1 and t1 >= s1 then return true end
        end
    end
    return false
end

-- Who learns what: mons = {{i, mon, role}}, owned = {[TM number] = count},
-- phase "hold"/"share". The teachings in order: {{i, n, move, slot, before,
-- after, gain, why}} - each worked out on the moves as they'd be after the
-- ones before it.
function M.plan(mons, owned, phase)
    local left = {}
    for n, c in pairs(owned) do
        if n <= 50 and c > 0 then left[n] = c end
        -- (an HM: any number of fighters - it isn't used up)
        local t = D.tms and D.tms[n]
        if is_hm(n) and c > 0 and t and M.HM_USEFUL[t[2]] then left[n] = math.huge end
    end
    local function min_for(n)
        if is_hm(n) then return M.HM_GAIN end
        if phase == "share" then return M.MARGIN end
        local t = D.tms and D.tms[n]
        return (t and M.SHOP_TMS[t[2]]) and M.SHOP or M.ONE_COPY
    end
    local work = {}
    for _, e in ipairs(mons) do
        local copy = {}
        for k, v in pairs(e.mon) do copy[k] = v end
        copy.moves = {}
        for k = 1, 4 do local mv = e.mon.moves and e.mon.moves[k]; copy.moves[k] = {mv and mv[1] or 0, mv and mv[2] or 0} end
        work[#work + 1] = {i = e.i, mon = copy, role = e.role}
    end
    local out = {}
    for _ = 1, 60 do
        local best = nil
        for _, e in ipairs(work) do
            for n in pairs(left) do
                if left[n] > 0 and M.can_learn(e.mon.species, n) then
                    local id = M.move_of(n)
                    if id then
                        local slot, s0, s1, why = Moveset.consider(e.mon, id, nil)
                        if slot and s0 and s0 > 0 then
                            local g = (s1 - s0) / s0
                            -- (an HM stays for good: not while a TM in the bag
                            -- would do as well for this one - the slot is kept
                            -- for it; review, 2026-11-14)
                            if is_hm(n) and g >= min_for(n) and M.tm_beats(e.mon, s1, left) then g = -1 end
                            if g >= min_for(n) and (not best or g > best.gain or (g == best.gain and n < best.n)) then
                                best = {e = e, i = e.i, n = n, move = id, slot = slot, before = s0, after = s1, gain = g, why = why,
                                    out = e.mon.moves[slot][1]}
                            end
                        end
                    end
                end
            end
        end
        if not best then break end
        out[#out + 1] = best
        left[best.n] = left[best.n] - 1
        best.e.mon.moves[best.slot] = {best.move, 10}
    end
    return out
end

-- Would a fighter in the party learn TM n now (the rule above), or is it
-- the Headbutt the team needs? For data/items.lua's shopping.
function M.wants(n)
    if not M.fighters or not M.party then return false end
    local roles, party = M.fighters() or {}, M.party() or {}
    local mons = {}
    for i, m in ipairs(party) do if m.fp and roles[m.fp] and not m.egg then mons[#mons + 1] = {i = i, mon = m, role = roles[m.fp]} end end
    if #mons == 0 then return false end
    local t = D.tms and D.tms[n]
    if t and t[2] == "TM_HEADBUTT" and (M.headbutt_missing(party) or M.headbutter_waits(party)) then return true end
    return #M.plan(mons, {[n] = 1}, M.phase()) > 0
end

-- headbutter() -> the team's headbutter's fingerprint (data/team.lua's
-- headbutt role: a Slowpoke trained to Headbutt), in the party or the box,
-- or nil (play sets it). While there is one, no fighter gives a move slot
-- to Headbutt: the headbutter is the Headbutt user, trained or in training.
M.headbutter = nil
local function knows(m, id)
    for _, mv in ipairs(m.moves or {}) do if mv[1] == id then return true end end
    return false
end
-- The headbutter in the party, not knowing Headbutt yet and able to learn
-- TM02: {i, mon} or nil.
function M.headbutter_waits(party)
    local fp = M.headbutter and M.headbutter()
    if not fp then return nil end
    local hb = M.move_of(M.HEADBUTT_TM or 2)
    for i, m in ipairs(party or {}) do
        if m.fp == fp and not m.egg and not knows(m, hb) and M.can_learn(m.species, M.HEADBUTT_TM or 2) then return {i = i, mon = m} end
    end
    return nil
end

-- The team needs a Headbutt user, nobody in the party knows it, and there's
-- no headbutter (in the party or the box) to do it.
function M.headbutt_missing(party)
    if not (M.need_headbutt and M.need_headbutt()) then return false end
    if M.headbutter and M.headbutter() then return false end
    local hb = M.move_of(M.HEADBUTT_TM or 2)
    for _, m in ipairs(party or {}) do
        for _, mv in ipairs(m.moves or {}) do if mv[1] == hb then return false end end
    end
    return true
end
M.HEADBUTT_TM = 2

local function owned_now()
    local out = {}
    for n = 1, 57 do out[n] = State.read8(A.tmsHms + n - 1) end
    return out
end

-- Teach what the plan says now. Standing in the overworld. Returns how many
-- were taught, and true when a teaching didn't go through (a phone call, a
-- menu that didn't open: worth another try later - play's M.tms_due).
function M.teach(opts)
    opts = opts or {}
    if not M.enabled or not M.fighters or not M.party or not Bag or not Bag.teach_tm then return 0 end
    local say = opts.say or log
    local roles = M.fighters() or {}
    local party = M.party() or {}
    local mons = {}
    for i, m in ipairs(party) do
        if m.fp and roles[m.fp] and not m.egg then mons[#mons + 1] = {i = i, mon = m, role = roles[m.fp]} end
    end
    if #mons == 0 then return 0 end
    local phase = M.phase()
    local owned = owned_now()
    local count = 0
    for n = 1, 50 do count = count + (owned[n] or 0) end
    if phase ~= saidPhase then
        saidPhase = phase
        if phase == "share" then
            say(string.format("Facing the Elite Four: sharing out the TMs (%d in the bag) - the biggest gain first.", count))
        elseif count > 0 then
            say(string.format("%d TMs in the bag - kept for the Elite Four, unless one is worth %d%% more to a fighter now (%d%% for one a store sells).",
                count, math.floor(M.ONE_COPY * 100 + 0.5), math.floor(M.SHOP * 100 + 0.5)))
        end
    end
    local taught, failed = 0, false
    -- (the headbutter first, when TM02 is in the bag: taught it now instead
    -- of training it to Lv 34 - its job, whatever else it knows; never over
    -- an HM move)
    local wait = (owned[M.HEADBUTT_TM] or 0) > 0 and M.headbutter_waits(party)
    if wait then
        local hb = M.move_of(M.HEADBUTT_TM)
        local m = wait.mon
        local slot = Moveset.consider(m, hb, "headbutt")
        local name = Names[m.species] or ("#" .. m.species)
        if slot then
            local out = m.moves[slot] and m.moves[slot][1] or 0
            local ok, why = Bag.teach_tm(M.HEADBUTT_TM, wait.i, out ~= 0 and slot or nil, hb)
            if ok then
                taught = taught + 1
                say(string.format("Taught TM Headbutt to %s%s - the headbutter, for the trees (it keeps it).", name,
                    out ~= 0 and (" in place of " .. Moveset.nice(out)) or ""))
                party = M.party() or {}
                owned = owned_now()
                mons = {}
                for i, pm in ipairs(party) do
                    if pm.fp and roles[pm.fp] and not pm.egg then mons[#mons + 1] = {i = i, mon = pm, role = roles[pm.fp]} end
                end
            else
                say(string.format("(Couldn't teach TM Headbutt to %s: %s.)", name, tostring(why)))
                failed = true
            end
        end
    end
    -- (the Headbutt user first, from the second section on: the fighter it
    -- costs least - the best set with Headbutt in it)
    if M.headbutt_missing(party) and (owned[M.HEADBUTT_TM] or 0) > 0 then
        local hb, best = M.move_of(M.HEADBUTT_TM), nil
        for _, e in ipairs(mons) do
            if M.can_learn(e.mon.species, M.HEADBUTT_TM) then
                local slot, s0, s1, why = Moveset.consider(e.mon, hb, nil)
                if slot and (not best or s1 / math.max(s0, 1) > best.r) then best = {e = e, slot = slot, s0 = s0, s1 = s1, r = s1 / math.max(s0, 1)} end
            end
        end
        if best then
            local m = party[best.e.i]
            local out = m.moves[best.slot] and m.moves[best.slot][1] or 0
            local ok, why = Bag.teach_tm(M.HEADBUTT_TM, best.e.i, out ~= 0 and best.slot or nil, hb)
            local name = Names[m.species] or ("#" .. m.species)
            if ok then
                taught = taught + 1
                say(string.format("Taught TM Headbutt to %s%s - the team needs a Headbutt user for the trees (it keeps it).", name,
                    out ~= 0 and (" in place of " .. Moveset.nice(out)) or ""))
                party = M.party() or {}
                owned = owned_now()
                mons = {}
                for i, pm in ipairs(party) do
                    if pm.fp and roles[pm.fp] and not pm.egg then mons[#mons + 1] = {i = i, mon = pm, role = roles[pm.fp]} end
                end
            else
                say(string.format("(Couldn't teach TM Headbutt to %s: %s.)", name, tostring(why)))
                failed = true
            end
        end
    end
    -- (one at a time: the moves change, so the rest is worked out again
    -- from the party as it is then)
    for _ = 1, 20 do
        local plan = M.plan(mons, owned, phase)
        local t = plan[1]
        if not t then break end
        local m = party[t.i]
        local name = Names[m.species] or ("#" .. m.species)
        local forget = (t.out and t.out ~= 0) and t.slot or nil
        local ok, why = Bag.teach_tm(t.n, t.i, forget, t.move)
        if not ok then
            say(string.format("(Couldn't teach %s to %s: %s.)", tm_name(t.n), name, tostring(why)))
            failed = true
            break
        end
        taught = taught + 1
        local was = (t.out and t.out ~= 0) and (" in place of " .. Moveset.nice(t.out)) or ""
        say(string.format("Taught %s to %s%s (moves %d -> %d, +%d%%: %s)%s.", tm_name(t.n), name, was, math.floor(t.before + 0.5),
            math.floor(t.after + 0.5), math.floor(t.gain * 100 + 0.5), t.why or "?",
            is_hm(t.n) and " - an HM: it keeps it for good" or (phase == "hold" and " - a major upgrade, not kept for the Elite Four" or "")))
        party = M.party() or {}
        owned = owned_now()
        mons = {}
        for i, pm in ipairs(party) do
            if pm.fp and roles[pm.fp] and not pm.egg then mons[#mons + 1] = {i = i, mon = pm, role = roles[pm.fp]} end
        end
    end
    return taught, failed
end

-- ------------------------------------------------------------ field HMs
-- Cut (and later the other field HMs) goes to the HM slave only (data/
-- team.lua's hm role: a real shiny Sentret/Furret, later Kingler) - never
-- the starter or a fighter: an HM move can't be forgotten till Blackthorn's
-- Move Deleter (section 3 plan, 2026-11-15). The story's {teachHm = "CUT"}
-- runs M.teach_hm, its {knows = "CUT"} done kind M.knows.
-- hm_slave() -> the HM slave's fingerprint, in the party or the box, or
-- nil (play sets it).
M.hm_slave = nil

-- "CUT" -> 51 (HM01's number in the TM/HM pocket), or nil.
function M.hm_number(moveName)
    local want = "HM_" .. tostring(moveName):upper()
    for n = 51, 57 do
        local t = D.tms and D.tms[n]
        if t and t[2] == want then return n end
    end
    return nil
end

local function move_id(moveName)
    local want = tostring(moveName):upper()
    for id, m in pairs(D.moves) do if m[1] == want then return id end end
    return nil
end

-- Some non-egg party member knows moveName ("CUT"). party: optional (the
-- party with moves, as M.party gives it).
function M.knows(moveName, party)
    local id = move_id(moveName)
    if not id then return false end
    party = party or (M.party and M.party()) or {}
    for _, m in ipairs(party) do
        if not m.egg and knows(m, id) then return true end
    end
    return false
end

-- The HM slave in the party, if it's there: {i, mon}, or nil and why.
function M.hm_slave_in_party(party)
    local fp = M.hm_slave and M.hm_slave()
    if not fp then return nil, "no HM slave yet" end
    for i, m in ipairs(party or {}) do
        if m.fp == fp and not m.egg then return {i = i, mon = m} end
    end
    return nil, "the HM slave isn't in the party"
end

-- A field TM ("ROCK_SMASH", section 4): taught to the first in the party
-- who can learn it - the HM slave, then the starter, then anyone (a TM: it
-- can be replaced later, so the starter is fine - docs/section4_draft.md
-- Q1) - over the move it misses least. Nobody needs it twice: true when
-- someone knows it already. opts.prefer: {fp, ...} tried first.
function M.teach_field_tm(moveName, opts)
    opts = opts or {}
    local say = opts.say or log
    local want = "TM_" .. tostring(moveName):upper()
    local n
    for i = 1, 50 do
        local t = D.tms and D.tms[i]
        if t and t[2] == want then n = i end
    end
    -- (an HM too - WATERFALL for the League: the slave first, then the
    -- starter, then anyone who can learn it)
    if not n and M.hm_number then n = M.hm_number(moveName) end
    if not n then return false, "no TM teaches " .. tostring(moveName) end
    local id = M.move_of(n)
    if not id then return false, "no move for " .. tm_name(n) end
    if not M.party or not Bag or not Bag.teach_tm then return false, "not set up" end
    local party = M.party() or {}
    for _, m in ipairs(party) do if not m.egg and knows(m, id) then return true, "known already" end end
    if State.read8(A.tmsHms + n - 1) == 0 then return false, tm_name(n) .. " isn't in the bag" end
    local order, seen = {}, {}
    local function add(fp)
        if not fp or seen[fp] then return end
        for i, m in ipairs(party) do
            if m.fp == fp and not m.egg then seen[fp] = true; order[#order + 1] = {i = i, mon = m} end
        end
    end
    for _, fp in ipairs(opts.prefer or {}) do add(fp) end
    -- (an HM: the slave first. A TM: the slave LAST - its four slots are
    -- for Cut, Surf, Strength and Whirlpool; the Gold run, 2026-12-13: Rock
    -- Smash on Krabby left no room for Whirlpool)
    local isHm = n > 50
    if isHm then add(M.hm_slave and M.hm_slave()) end
    local roles = M.fighters and M.fighters() or {}
    for fp, role in pairs(roles) do if role == "starter" then add(fp) end end
    local slaveFp = M.hm_slave and M.hm_slave()
    for _, m in ipairs(party) do if m.fp ~= slaveFp then add(m.fp) end end
    add(slaveFp)
    for _, c in ipairs(order) do
        local m = c.mon
        if M.can_learn(m.species, n) then
            local slot = Moveset.consider(m, id, nil)
            if slot then
                local name = Names[m.species] or ("#" .. m.species)
                local out = m.moves[slot] and m.moves[slot][1] or 0
                local ok, whyT = Bag.teach_tm(n, c.i, out ~= 0 and slot or nil, id)
                if not ok then
                    say(string.format("(Couldn't teach %s to %s: %s.)", tm_name(n), name, tostring(whyT)))
                    return false, whyT
                end
                say(string.format("Taught %s to %s%s - for the field (it keeps it).", tm_name(n), name,
                    out ~= 0 and (" in place of " .. Moveset.nice(out)) or ""))
                return true
            end
        end
    end
    return false, "nobody in the party can learn " .. tm_name(n)
end

-- Teach HM moveName ("CUT") to the HM slave: when the HM is in the bag,
-- the slave is in the party, can learn it and doesn't know it yet - over
-- the move it misses least (data/moveset.lua's best swap; HM moves are
-- locked there, so never over another HM), or into a free slot. Standing
-- in the overworld. Returns true (taught, or it knew it already), or
-- false and why. opts.say(text) for the log.
function M.teach_hm(moveName, opts)
    opts = opts or {}
    local say = opts.say or log
    local n = M.hm_number(moveName)
    if not n then return false, "no HM teaches " .. tostring(moveName) end
    local id = M.move_of(n)
    if not id then return false, "no move for " .. tm_name(n) end
    if not M.party or not Bag or not Bag.teach_tm then return false, "not set up" end
    local party = M.party() or {}
    local slave, why = M.hm_slave_in_party(party)
    if not slave then return false, why end
    local m = slave.mon
    local name = Names[m.species] or ("#" .. m.species)
    if knows(m, id) then return true, name .. " knows it already" end
    if State.read8(A.tmsHms + n - 1) == 0 then return false, tm_name(n) .. " isn't in the bag" end
    if not M.can_learn(m.species, n) then return false, name .. " can't learn " .. tm_name(n) end
    local slot = Moveset.consider(m, id, nil)
    local lostField = nil
    if not slot then
        -- (every slot locked - HMs and a field TM, Rock Smash: the HM goes
        -- to someone else in the party who can learn it - a second carrier,
        -- kept in the party by data/teamer.lua's hmHolders. Rock Smash's TM
        -- is a one-time gift: put over it, the Cianwood rocks and their
        -- Shuckle were gone for good - the Gold catch test, 2026-12-15, 11
        -- hours on a Shuckle no one could smash for)
        local okF, whyF = M.teach_field_tm(moveName, opts)
        if okF then return true end
        say(string.format("(Nobody else in the party can take %s (%s) - it goes over %s's field move.)", tm_name(n), tostring(whyF), name))
        -- (last resort, the Gold run, 2026-12-13: Whirlpool stuck - the
        -- field move goes, and with it what it opened)
        local hm = D.hm or {}
        for s = 1, 4 do
            local mv = m.moves[s] and m.moves[s][1] or 0
            if mv ~= 0 and not hm[mv] then slot, lostField = s, mv; break end
        end
    end
    if not slot then return false, "every move " .. name .. " knows is an HM move" end
    local out = m.moves[slot] and m.moves[slot][1] or 0
    local ok, whyT = Bag.teach_tm(n, slave.i, out ~= 0 and slot or nil, id)
    if not ok then
        say(string.format("(Couldn't teach %s to %s: %s.)", tm_name(n), name, tostring(whyT)))
        return false, whyT
    end
    say(string.format("Taught %s to %s%s - the HM slave (an HM move stays till Blackthorn's Move Deleter).%s", tm_name(n), name,
        out ~= 0 and (" in place of " .. Moveset.nice(out)) or "",
        lostField and (" (Every slot was an HM or a field move: " .. Moveset.nice(lostField) .. " is gone.)") or ""))
    return true
end

return M
