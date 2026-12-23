-- moveset.lua (lives in modules/data/)
-- Which moves a Pokemon keeps: an index of every move in Gold, Silver and
-- Crystal, and a score for a set of four.
--
-- The index, built from the game's own move table (battle_data.lua):
--   * an attack (156 of the 251 moves) is worth its expected damage - the
--     game's formula through Fighter.expected (power, accuracy, same-type
--     bonus, the Pokemon's own Attack or Special, hits, recharge) against a
--     typeless stand-in of its level - with a few touches the formula
--     can't see: Rage and Rollout lock it in, Thrash confuses it, a high
--     critical-hit move (Slash...) crits 1 in 4 instead of 1 in 16;
--   * every other move (95, with 70 kinds of effect) gets a ROLE and a
--     share of the set's best attack by its effect - a setup move is only
--     as good as what it sets up.
-- A set's score: its attacks (the best in full, then less for each more -
-- much less for one of a type it already has), its status moves (less for
-- a second of the same role), plus a bonus for each pair that works
-- together (Rest + Sleep Talk, a sleep move + Dream Eater, Defense Curl +
-- Rollout...).
--
-- A new move (a level-up) is tried in each slot; it's learned only when the
-- best swap raises the score by M.MARGIN. Moves offered at the same level
-- are judged together (Snore and Rest both at 36: Snore alone has no
-- partner yet). Locked moves never go: an HM move (everyone's), and by the
-- Pokemon's job - the catcher's sleep move, the trapper's Mean Look and
-- sleep move, the second catcher's weakest hit (its weakening move), the
-- headbutter's Headbutt (always learned too).
--
-- Plain functions on tables: tested offline (test_moveset.lua).

local M = {}
local D, Fighter, Names

-- A swap must raise the set's score by this share to be learned.
M.MARGIN = 0.02
-- A set with an attack of its own type: + this share of its best attack;
-- fewer than two attacks: - this share.
M.OWN_TYPE, M.TWO_ATTACKS = 0.25, 0.3

function M.setup(battleData, fighter, names)
    D, Fighter, Names = battleData, fighter, names
end

local function mv(id) return D.moves[id] end
local function name_of(id) local m = mv(id); return m and m[1] or "?" end
local function eff_of(id) local m = mv(id); return m and m[2] or "" end
local function nice(id)
    local n = name_of(id)
    if n == "PSYCHIC_M" then return "Psychic" end
    return (n:gsub("_", " "):lower():gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end))
end
M.nice = nice

local typeIds = nil
local function type_id(name)
    if not typeIds then
        typeIds = {}
        for id, n in pairs(D.types or {}) do typeIds[n] = id end
    end
    return typeIds[name]
end
local function is_special(id) local m = mv(id); return m and m[4] >= 20 end

-- ---------------------------------------------------------------- attacks
-- What the damage formula can't see (Fighter.expected has hits, recharge,
-- two-turn moves, accuracy): value only.
local TOUCH = {
    EFFECT_RAGE = 0.6,          -- locks it in, rarely builds
    EFFECT_ROLLOUT = 0.7,       -- weak at first, locks it in for 5 turns
    EFFECT_RAMPAGE = 0.85,      -- Thrash, Outrage, Petal Dance: confused after
    EFFECT_TRAP_TARGET = 0.8,   -- Wrap, Bind, Fire Spin, Whirlpool, Clamp: weak hits
    EFFECT_LEECH_HIT = 1.15,    -- drains: HP back
    EFFECT_PRIORITY_HIT = 1.1,  -- Quick Attack: first
    EFFECT_RECOIL_HIT = 0.9,    -- hurts itself
}
-- (a side effect: paralysis, burn, freeze, flinch, confusion, a stat down)
local SIDE = {EFFECT_PARALYZE_HIT = true, EFFECT_BURN_HIT = true, EFFECT_FREEZE_HIT = true, EFFECT_FLINCH_HIT = true,
    EFFECT_CONFUSE_HIT = true, EFFECT_POISON_HIT = true, EFFECT_STOMP = true, EFFECT_THUNDER = true, EFFECT_TWISTER = true,
    EFFECT_ATTACK_DOWN_HIT = true, EFFECT_DEFENSE_DOWN_HIT = true, EFFECT_SPEED_DOWN_HIT = true, EFFECT_SP_DEF_DOWN_HIT = true,
    EFFECT_ACCURACY_DOWN_HIT = true, EFFECT_TRI_ATTACK = true, EFFECT_SKY_ATTACK = true}
-- Only on a sleeping enemy / only while asleep: worth nothing alone, the
-- pairs give them their value.
local PAIR_ONLY = {EFFECT_DREAM_EATER = true, EFFECT_SNORE = true}

-- The stand-in it's measured against: its level, a base 70 Defense and
-- Special (DV 8, no stat EXP), no type.
local function dummy(level)
    local s = math.floor((70 + 8) * 2 * level / 100) + 5
    return {level = level, hp = 1e6, maxhp = 1e6, def = s, sdf = s, t1 = -1, t2 = -1, status = 0}
end

-- An attack's value for this Pokemon (0: not an attack).
function M.attack_value(mon, id)
    local m = mv(id)
    if not m or PAIR_ONLY[m[2]] then return 0 end
    local me = {}
    for k, v in pairs(mon) do me[k] = v end
    me.status = 0
    local v = Fighter.expected(me, dummy(mon.level or 5), id)
    if v <= 0 then return 0 end
    v = v * (TOUCH[m[2]] or 1)
    if D.crit and D.crit[id] then v = v * 1.25 / 1.06 end
    if SIDE[m[2]] then v = v * 1.06 end
    -- (data/held.lua: what a type-boosting held item adds - x1.1 on its type)
    if M.boostType and m[4] == M.boostType then v = v * (M.boostMult or 1.1) end
    return v
end

-- ---------------------------------------------------------------- status
-- effect -> {role, share of the set's best attack}. share nil: by accuracy
-- (sleep 0.6, paralysis 0.3, confusion 0.2 - times its accuracy).
local STATUS = {
    EFFECT_MOONLIGHT = {"heal", 0.3}, EFFECT_MORNING_SUN = {"heal", 0.3}, EFFECT_SYNTHESIS = {"heal", 0.3},
    EFFECT_PAIN_SPLIT = {"heal", 0.25},
    EFFECT_SLEEP_TALK = {"asleep", 0.03},
    EFFECT_ATTACK_UP_2 = {"setup_phys", 0.45}, EFFECT_ATTACK_UP = {"setup_phys", 0.2},
    EFFECT_BELLY_DRUM = {"setup_phys", 0.35}, EFFECT_SP_ATK_UP = {"setup_spec", 0.2},
    EFFECT_SP_DEF_UP_2 = {"defense", 0.2}, EFFECT_DEFENSE_UP_2 = {"defense", 0.2}, EFFECT_DEFENSE_UP = {"defense", 0.06},
    EFFECT_DEFENSE_CURL = {"defense", 0.06},
    EFFECT_SPEED_UP_2 = {"speed", 0.15}, EFFECT_EVASION_UP = {"evasion", 0.2},
    EFFECT_SLEEP = {"sleep"}, EFFECT_PARALYZE = {"para"}, EFFECT_CONFUSE = {"confuse"},
    EFFECT_TOXIC = {"poison", 0.3}, EFFECT_POISON = {"poison", 0.1}, EFFECT_LEECH_SEED = {"poison", 0.3},
    EFFECT_MEAN_LOOK = {"trap", 0.08}, EFFECT_PERISH_SONG = {"trap", 0.08}, EFFECT_NIGHTMARE = {"nightmare", 0.03},
    EFFECT_DESTINY_BOND = {"misc", 0.08}, EFFECT_SPITE = {"misc", 0.05}, EFFECT_DISABLE = {"misc", 0.08},
    EFFECT_ENCORE = {"misc", 0.1}, EFFECT_PROTECT = {"misc", 0.12}, EFFECT_ENDURE = {"misc", 0.04},
    EFFECT_SUBSTITUTE = {"misc", 0.18}, EFFECT_REFLECT = {"screen", 0.15}, EFFECT_LIGHT_SCREEN = {"screen", 0.15},
    EFFECT_ATTRACT = {"misc", 0.08}, EFFECT_SWAGGER = {"misc", 0.08},
    EFFECT_RAIN_DANCE = {"weather", 0.05}, EFFECT_SUNNY_DAY = {"weather", 0.05}, EFFECT_SANDSTORM = {"weather", 0.02},
    EFFECT_ATTACK_DOWN_2 = {"debuff", 0.06}, EFFECT_DEFENSE_DOWN_2 = {"debuff", 0.06}, EFFECT_SPEED_DOWN_2 = {"debuff", 0.03},
    EFFECT_ACCURACY_DOWN = {"debuff", 0.04},
}
-- Never worth a slot to the bot: they barely change a fight, or end a wild
-- one with no EXP (Whirlwind, Roar, Teleport).
local NEVER = {EFFECT_ATTACK_DOWN = true, EFFECT_DEFENSE_DOWN = true, EFFECT_SPEED_DOWN = true, EFFECT_EVASION_DOWN = true,
    EFFECT_FOCUS_ENERGY = true, EFFECT_SPLASH = true, EFFECT_TELEPORT = true, EFFECT_FORCE_SWITCH = true, EFFECT_MIST = true,
    EFFECT_CONVERSION = true, EFFECT_CONVERSION2 = true, EFFECT_FORESIGHT = true, EFFECT_LOCK_ON = true,
    EFFECT_BATON_PASS = true, EFFECT_SELFDESTRUCT = true}
M.NEVER = NEVER

-- A non-attack's role and share.
function M.status_role(mon, id)
    local m = mv(id)
    if not m then return "misc", 0 end
    local e, n = m[2], m[1]
    if PAIR_ONLY[e] then return "paironly", 0 end
    if NEVER[e] then return "never", 0 end
    if e == "EFFECT_HEAL" then
        if n == "REST" then return "rest", 0.3 end
        return "heal", 0.5                       -- Recover, Softboiled, Milk Drink
    end
    if e == "EFFECT_CURSE" then
        local g = type_id("GHOST")
        if g and (mon.t1 == g or mon.t2 == g) then return "misc", 0.05 end   -- the Ghost's Curse: half its own HP
        return "setup_phys", 0.4
    end
    local r = STATUS[e]
    if not r then return "misc", 0.03 end
    local role, share = r[1], r[2]
    if role == "sleep" then share = 0.6 * m[5] / 100
    elseif role == "para" then share = 0.3 * m[5] / 100
    elseif role == "confuse" then share = 0.2 * m[5] / 100 end
    return role, share
end

-- Pairs: {a, b, bonus (share of the best attack), why}. a/b: a role, a
-- move's name or an effect.
M.PAIRS = {
    {"rest", "asleep", 0.35, "Sleep Talk keeps it attacking while Rest has it asleep"},
    {"rest", "SNORE", 0.15, "Snore lets it hit while Rest has it asleep"},
    {"sleep", "DREAM_EATER", 0.3, "Dream Eater only works on a sleeping enemy"},
    {"sleep", "nightmare", 0.1, "Nightmare needs a sleeping enemy"},
    {"setup_phys", "rest", 0.1, "boosts last through a Rest"},
    {"setup_phys", "heal", 0.1, "a heal keeps the boosted Pokemon in"},
    {"trap", "PERISH_SONG", 0.2, "Mean Look + Perish Song"},
    {"DEFENSE_CURL", "ROLLOUT", 0.15, "Defense Curl doubles Rollout's power"},
    {"rest", "EFFECT_RAMPAGE", -0.1, "Thrash and Outrage confuse it - Rest can't fix that"},
}

-- Score a set (move ids; 0s skipped). Returns score, {pair whys}.
function M.score(mon, ids)
    local atk, stat = {}, {}
    local names, has = {}, {}
    for _, id in ipairs(ids) do
        if id and id ~= 0 then
            names[name_of(id)] = true
            has[eff_of(id)] = true
            local v = M.attack_value(mon, id)
            if v > 0 then atk[#atk + 1] = {v = v, id = id}
            else
                local role, share = M.status_role(mon, id)
                stat[#stat + 1] = {id = id, role = role, share = share}
                has[role] = true
            end
        end
    end
    table.sort(atk, function(a, b) if a.v ~= b.v then return a.v > b.v end return a.id < b.id end)
    local best = atk[1] and atk[1].v or 0
    local score, types = 0, {}
    local NEW, DUP = {1.0, 0.35, 0.15, 0.1}, {1.0, 0.1, 0.05, 0.03}
    for i, a in ipairs(atk) do
        local t = mv(a.id)[4]
        score = score + a.v * (types[t] and DUP or NEW)[i]
        types[t] = true
    end
    local phys = atk[1] and not is_special(atk[1].id)
    local seen = {}
    for _, s in ipairs(stat) do
        local share = s.share
        if s.role == "setup_phys" and not phys then share = share * 0.15 end
        if s.role == "setup_spec" and phys then share = share * 0.15 end
        if seen[s.role] then share = share * 0.25 end         -- (a second of the same role)
        seen[s.role] = true
        score = score + best * share
    end
    local why = {}
    for _, p in ipairs(M.PAIRS) do
        local a, b = p[1], p[2]
        if (has[a] or names[a]) and (has[b] or names[b]) and not (a == "setup_phys" and not phys) then
            score = score + best * p[3]
            why[#why + 1] = p[4]
        end
    end
    if has.asleep and names.SNORE then score = score - best * 0.15 end   -- (Snore next to Sleep Talk)
    -- (its own type: a set with an attack of its own type keeps one - TMs
    -- like Earthquake and Curse took a Feraligatr's last Water move in the
    -- simulation, 2026-11-14; and two attacks at least, so one type that
    -- resists doesn't stop it)
    local stab = false
    for _, a in ipairs(atk) do local t = mv(a.id)[4]; if t == mon.t1 or t == mon.t2 then stab = true end end
    if stab then score = score + best * M.OWN_TYPE end
    if #atk < 2 then score = score - best * M.TWO_ATTACKS end
    return score, why
end

-- ---------------------------------------------------------------- locks
-- Slots that never go: HM moves (anyone's), and by role - "catcher": its
-- sleep move; "trap": Mean Look and its sleep move; "weak": its weakest
-- attack (the weakening move - a Zubat's Leech Life); "headbutt": Headbutt
-- (the headbutter's job, the trees). {[slot] = true}.
function M.locked(mon, role)
    local out = {}
    local weakest, weakSlot = nil, nil
    for slot, mvs in ipairs(mon.moves or {}) do
        local id = mvs[1]
        if id and id ~= 0 then
            local e = eff_of(id)
            if D.hm and D.hm[id] then out[slot] = true end
            if (role == "catcher" or role == "trap") and e == "EFFECT_SLEEP" then out[slot] = true end
            if role == "trap" and e == "EFFECT_MEAN_LOOK" then out[slot] = true end
            if role == "headbutt" and name_of(id) == "HEADBUTT" then out[slot] = true end
            if role == "weak" then
                local v = M.attack_value(mon, id)
                if v > 0 and (not weakest or v < weakest) then weakest, weakSlot = v, slot end
            end
        end
    end
    if weakSlot then out[weakSlot] = true end
    -- (moves kept for a job outside battle: the team's Headbutt user's
    -- Headbutt, from the second section on - play sets M.keep_moves)
    local keep = M.keep_moves and M.keep_moves(mon) or nil
    if keep then
        for slot, mvs in ipairs(mon.moves or {}) do if mvs[1] and keep[mvs[1]] then out[slot] = true end end
    end
    return out
end
-- keep_moves(mon) -> {[move id] = true} it never forgets (play sets it), or nil.
M.keep_moves = nil

local function ids_of(mon)
    local ids = {}
    for i = 1, 4 do local mvs = mon.moves and mon.moves[i]; ids[i] = mvs and mvs[1] or 0 end
    return ids
end

-- The best swap of id into ids (not into a locked slot): slot, new ids,
-- score - or nil when every slot is locked.
local function best_swap(mon, ids, id, lock)
    local bestS, bestSlot, bestIds = nil, nil, nil
    for i = 1, 4 do
        if not lock[i] then
            local t = {ids[1], ids[2], ids[3], ids[4]}
            t[i] = id
            local s = M.score(mon, t)
            if not bestS or s > bestS then bestS, bestSlot, bestIds = s, i, t end
        end
    end
    return bestSlot, bestIds, bestS
end

-- The other moves it's offered at this level after id (its learnset, in
-- the game's order): judged together with id.
function M.later_offers(mon, id)
    local out, after = {}, false
    for _, e in ipairs(D.learn and D.learn[mon.species] or {}) do
        if e[1] == mon.level then
            if after and e[2] ~= id then out[#out + 1] = e[2] end
            if e[2] == id then after = true end
        end
    end
    return out
end

-- Why a swap scores as it does, in a few words.
local function reason(mon, old, new, id, out)
    local _, w0 = M.score(mon, old)
    local _, w1 = M.score(mon, new)
    local bits = {}
    local was = {}
    for _, w in ipairs(w0) do was[w] = true end
    local now = {}
    local bonus = {}
    for _, p in ipairs(M.PAIRS) do bonus[p[4]] = p[3] end
    for _, w in ipairs(w1) do now[w] = true; if not was[w] then bits[#bits + 1] = ((bonus[w] or 0) < 0 and "clashes: " or "pairs: ") .. w end end
    for _, w in ipairs(w0) do if not now[w] and (bonus[w] or 0) > 0 then bits[#bits + 1] = "loses the pair: " .. w end end
    local nv = M.attack_value(mon, id)
    local ov = out and out ~= 0 and M.attack_value(mon, out) or 0
    local top, topId = 0, nil
    for _, x in ipairs(old) do
        if x ~= 0 then local v = M.attack_value(mon, x); if v > top then top, topId = v, x end end
    end
    local tname = function(x) local t = D.types and D.types[mv(x)[4]] or "?"; return (t:gsub("_TYPE", ""):lower():gsub("^%l", string.upper)) end
    if nv > 0 and topId and nv > top and topId ~= out then
        bits[#bits + 1] = string.format("its best hit now (%.0f, was %s %.0f)", nv, nice(topId), top)
    elseif nv > 0 and ov > 0 and mv(id)[4] == mv(out)[4] then
        bits[#bits + 1] = string.format("a %s %s hit (%.0f vs %.0f)", nv > ov and "stronger" or "weaker", tname(id), nv, ov)
    elseif nv > 0 then
        local typesNow = {}
        for _, x in ipairs(old) do if x ~= 0 and x ~= out and M.attack_value(mon, x) > 0 then typesNow[mv(x)[4]] = true end end
        bits[#bits + 1] = string.format(typesNow[mv(id)[4]] and "another %s hit (%.0f)" or "adds a %s hit (%.0f)", tname(id), nv)
    elseif #bits == 0 then
        local role = M.status_role(mon, id)
        bits[#bits + 1] = ({never = "never useful to the bot", paironly = "only works with a partner it doesn't have",
            rest = "a full heal", heal = "a heal", asleep = "only works asleep", sleep = "puts the enemy to sleep",
            para = "paralyses", confuse = "confuses", setup_phys = "raises its Attack", setup_spec = "raises its Special",
            defense = "raises a defence", debuff = "lowers an enemy stat", trap = "traps",
            poison = mv(id)[2] == "EFFECT_LEECH_SEED" and "drains the enemy every turn" or "poisons"})[role] or (role .. " move")
    end
    return table.concat(bits, "; ")
end

-- Learn id (offered at a level-up, all four slots full)? role: the
-- Pokemon's job (nil, "catcher", "trap", "weak", "headbutt"). Returns the slot to
-- forget (1-4) or nil, and {before, after, out = forgotten id, why}.
function M.decide(mon, id, role)
    local ids = ids_of(mon)
    for _, x in ipairs(ids) do if x == id then return nil, {before = 0, after = 0, why = "knows it already"} end end
    local lock = M.locked(mon, role)
    local s0 = M.score(mon, ids)
    -- (the catcher's and the trapper's sleep move: a more accurate one
    -- takes its place, and one with none takes any sleep move)
    if (role == "catcher" or role == "trap") and eff_of(id) == "EFFECT_SLEEP" then
        local sleepSlot, acc = nil, -1
        for i, x in ipairs(ids) do
            if x ~= 0 and eff_of(x) == "EFFECT_SLEEP" and mv(x)[5] > acc then sleepSlot, acc = i, mv(x)[5] end
        end
        if sleepSlot then
            if mv(id)[5] > acc then
                local t = {ids[1], ids[2], ids[3], ids[4]}; t[sleepSlot] = id
                return sleepSlot, {before = s0, after = M.score(mon, t), out = ids[sleepSlot], why = "a more accurate sleep move - its job"}
            end
            return nil, {before = s0, after = s0, why = "its sleep move is as good - its job"}
        end
        local slot, t, s = best_swap(mon, ids, id, lock)
        if slot then return slot, {before = s0, after = s, out = ids[slot], why = "a sleep move - its job"} end
    end
    -- (the headbutter's Headbutt: always learned, into the best swap past
    -- the locks - no margin test. By Lv 34 a Slowpoke has Curse, Growl,
    -- Water Gun, Confusion, Disable to choose from, and the margin could
    -- turn Headbutt down: the job it was trained 26 levels for)
    if role == "headbutt" and name_of(id) == "HEADBUTT" then
        local slot, t, s = best_swap(mon, ids, id, lock)
        if slot then return slot, {before = s0, after = s, out = ids[slot], why = "Headbutt - its job, for the trees"} end
    end
    -- Every choice for id (keep all, or each open slot), each followed by
    -- the same level's later offers taken the best way: the best end wins.
    local later = M.later_offers(mon, id)
    local function finish(t)
        t = {t[1], t[2], t[3], t[4]}
        for _, o in ipairs(later) do
            local known = false
            for _, x in ipairs(t) do if x == o then known = true end end
            if not known then
                local s = M.score(mon, t)
                local slot, t2, s2 = best_swap(mon, t, o, lock)
                if slot and s2 > s * (1 + M.MARGIN) then t = t2 end
            end
        end
        return M.score(mon, t)
    end
    local keepEnd = finish(ids)
    local bestEnd, bestSlot, bestIds = nil, nil, nil
    for i = 1, 4 do
        if not lock[i] then
            local t = {ids[1], ids[2], ids[3], ids[4]}
            t[i] = id
            local e = finish(t)
            if not bestEnd or e > bestEnd then bestEnd, bestSlot, bestIds = e, i, t end
        end
    end
    if not bestSlot then return nil, {before = s0, after = s0, why = "every move it knows is kept for its job"} end
    local after = M.score(mon, bestIds)
    local why = reason(mon, ids, bestIds, id, ids[bestSlot])
    if #later > 0 then
        local ns = {}
        for _, o in ipairs(later) do ns[#ns + 1] = nice(o) end
        why = why .. " - judged with " .. table.concat(ns, ", ") .. ", offered at this level too"
    end
    local info = {before = s0, after = after, out = ids[bestSlot], why = why}
    if bestEnd > keepEnd * (1 + M.MARGIN) then return bestSlot, info end
    return nil, info
end

-- A move it could be taught (a TM): the slot it'd go in (a free one, else
-- the best swap past the locks), the set's score before and after, and why
-- - or nil when it knows it already or every slot is locked.
function M.consider(mon, id, role)
    local ids = ids_of(mon)
    for _, x in ipairs(ids) do if x == id then return nil end end
    local s0 = M.score(mon, ids)
    for i = 1, 4 do
        if ids[i] == 0 then
            local t = {ids[1], ids[2], ids[3], ids[4]}
            t[i] = id
            return i, s0, M.score(mon, t), "a free slot", true
        end
    end
    local slot, t, s1 = best_swap(mon, ids, id, M.locked(mon, role))
    if not slot then return nil end
    return slot, s0, s1, reason(mon, ids, t, id, ids[slot]), false
end

return M
