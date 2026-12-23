-- With
--     M.SHINY_ONLY (the stream) a shiny; for testing any Pokemon: the best sleep move by
--     accuracy (Spore, Sleep Powder, Lovely Kiss, Hypnosis, Sing...), plus
--     False Swipe, some bulk and speed (to sleep it before it sleeps us);
--   * a SECOND CATCHER or a HEALER - one slot: the
--     second catcher (a low-level one for the weak targets the catcher
--     can't weaken safely) while there are any, then a healer (Softboiled,
--     Milk Drink - Miltank) once the targets are past that;
--   * 2 SPECIALISTS - caught shinies only, the best two together: what
--     they'll be (strength of the form they reach by levelling), type
--     coverage with the starter (their own types' moves hitting others for
--     double), a physical and a special attacker among them, few shared
--     weaknesses, and rarity - a rare shiny (5% Teddiursa) beats a common one
--     about as strong;
--   * an HM SLAVE - carries the HMs so the fighters keep 4 battle moves: the
--     one able to learn the most of them, preferably no fighter. A shiny
--     with M.SHINY_ONLY, else any Pokemon;
--   * a TRAPPER (Mean Look, where a target runs away) and a HEADBUTTER (a
--     Slowpoke with Headbutt, for the trees) - each only while needed.
-- A better team replaces the current one only when it's clearly better
-- (M.REPLACE_MARGIN), so the bot doesn't swap over small differences.
--
-- All plain functions on tables (battle_data.lua + a list of owned mons),
-- tested offline. The PC trips and training that follow are elsewhere.

local M = {}
-- (long thinking lets frames pass - no stutter at 1x; data/frame_budget.lua)
local okBudget, Budget = pcall(require, "data.frame_budget")
if not okBudget then Budget = {check = function() end} end

local D
local names = {}

M.REPLACE_MARGIN = 0.08      -- a new team must score 8% more
M.PARTY = 6
M.SPECIALISTS = 2       -- (with the starter on the team)
M.STARTER_OPTIONAL = true
-- The catcher's risk (play sets M.catcher_risk(mon, accuracy) -> share of
-- its HP lost before it lands its sleep move): points per 1% of HP.
M.catcher_risk = nil
M.RISK_WEIGHT = 1
-- A future catcher: one that learns a sleep move
-- within this many levels and would then be clearly the better catcher -
-- trained to that level first. is_keeper(mon): the living dex's copy that
-- never evolves (set by play) - no Butterfree from that Caterpie.
M.PROSPECT_LEVELS = 10
M.is_keeper = nil
-- The stream's rule: every member a shiny - the catcher, the HM slave and
-- the healer too; the starter is one already. Off for testing (regular
-- Pokemon may fill those, so everything can be seen working).
M.SHINY_ONLY = false
-- The testing switch (play: Collection.ALL_SHINY): a regular Sentret/Furret/
-- Krabby/Kingler may be the HM slave until a real shiny one is owned.
M.HM_STANDIN = false
-- () -> true: the HM slave always has a party slot. nil: last, as
-- before (it waited in the box when there was no room).
M.hm_first = nil
-- When specialists may be picked at all. Before that, shinies wait in the box untrained.
-- nil: always.
M.specialists_open = nil

-- Sleep moves (accuracy %, from the move data at setup) and the catcher's helpers.
local SLEEP = {"SPORE", "SLEEP_POWDER", "LOVELY_KISS", "HYPNOSIS", "SING"}
local HEALS = {"SOFTBOILED", "MILK_DRINK"}
local HMS = {"CUT", "FLASH", "SURF", "STRENGTH", "WHIRLPOOL", "WATERFALL", "FLY"}

local MV, SPECIAL_TYPES = {}, {}
function M.setup(battleData, speciesNames)
    D = battleData
    names = speciesNames or {}
    MV = {}
    for id, m in pairs(D.moves) do MV[m[1]] = id end
    -- (Gen 2: types from FIRE up are special - battle_data's types table)
    for id, n in pairs(D.types) do if id >= 20 then SPECIAL_TYPES[id] = true end end
end

local function name(sp) return names[sp] or ("#" .. tostring(sp)) end
M.name = name

-- The type chart as multipliers.
local function eff(atk, t1, t2)
    Budget.check()
    local x = 1
    for _, c in ipairs(D.chart) do
        if c[1] == atk then   -- (Ghost's immunities too: they hold without Foresight)
            if c[2] == t1 then x = x * c[3] / 10 end
            if c[2] == t2 and t2 ~= t1 then x = x * c[3] / 10 end
        end
    end
    return x
end
M.eff = eff

local function types_of(sp) local s = D.species[sp]; return s[2], s[3] end
local function all_types()
    local out = {}
    for id, n in pairs(D.types) do if n ~= "CURSE_TYPE" and n ~= "TYPELESS" and id ~= 19 then out[#out + 1] = id end end
    table.sort(out)
    return out
end

-- What a species becomes by levelling (level evolutions, in a chain).
function M.final_form(sp)
    local seen = {}
    while D.evos[sp] and not seen[sp] do
        seen[sp] = true
        local nxt = nil
        for _, e in ipairs(D.evos[sp]) do
            if e[1] == "level" or e[1] == "happiness" then nxt = e[3]; break end
        end
        if not nxt then break end
        sp = nxt
    end
    return sp
end

local function bst(sp) local b = D.species[sp][1]; return b[1] + b[2] + b[3] + b[4] + b[5] + b[6] end

-- Moves a mon knows or will learn by levelling up (by level `upto`).
local function learns(mon, moveId, upto)
    for _, m in ipairs(mon.moves or {}) do if m == moveId then return 0 end end
    local sp = mon.species
    for _ = 1, 3 do
        for _, lm in ipairs(D.learn[sp] or {}) do
            if lm[2] == moveId and lm[1] <= (upto or 100) then return lm[1] end
        end
        local nxt = nil
        for _, e in ipairs(D.evos[sp] or {}) do if e[1] == "level" or e[1] == "happiness" then nxt = e[3] end end
        if not nxt then break end
        sp = nxt
    end
    return nil
end
M.learns = learns

-- Rarity bonus: 0 for the commonest (30%+ at its best spot) up to ~2.5 for
-- 1%; not found wild (gifts, statics, eggs): a middling 1. By the line's
-- first form - an evolved copy was caught as that (a Pidgeot counts as the
-- Pidgey it was; the evolution stage's trained copies).
local baseOf = nil
local function line_base(sp)
    if not baseOf then
        baseOf = {}
        for from, list in pairs(D.evos or {}) do
            for _, e in ipairs(list) do if e[3] and e[1] ~= "trade" then baseOf[e[3]] = baseOf[e[3]] or from end end
        end
    end
    local seen = 0
    while baseOf[sp] and seen < 4 do sp = baseOf[sp]; seen = seen + 1 end
    return sp
end
M.line_base = line_base
M.RARITY_CAP_PCT = 5
function M.rarity_bonus(sp)
    sp = line_base(sp)
    local r = D.rarity[sp]
    if not r then return 1 end
    local pct = math.max(1, M.RARITY_CAP_PCT or 1, r[1])
    return math.max(0, math.log(30 / pct, 2)) / 2
end

-- ------------------------------------------------------------ roles

-- Catcher: {score, move, why} or nil. Its sleep move now, or by level 20.
function M.catcher_score(mon)
    local best, bestMove = 0, nil
    for _, n in ipairs(SLEEP) do
        local id = MV[n]
        local at = id and learns(mon, id, math.max(mon.level or 1, 20))
        if at then
            local acc = D.moves[id][5]
            -- (only one it knows - or has reached the level for - counts:
            -- the catcher has to put things to sleep NOW; a Lv 5 Hoothoot
            -- (Hypnosis at 16) isn't one yet)
            local s = at <= (mon.level or 1) and acc or 0
            -- (its moves known and the move not among them, past its level:
            -- forgotten - Gen 2 has no move relearner, so it's gone for good.
            -- A Lv 60 Butterfree that lost Sleep Powder stayed the catcher
            -- and threw 24 balls at an awake Lugia - Gold run, 2026-12-18)
            if at > 0 and mon.moves and #mon.moves > 0 then s = 0 end
            if s > best then best, bestMove = s, id end
        end
    end
    if not bestMove or best <= 0 then return nil end
    local s = best
    if learns(mon, MV.FALSE_SWIPE, mon.level) then s = s + 30 end
    local b = D.species[mon.species][1]
    s = s + (b[1] + b[3] + b[6]) / 30          -- bulk: it stays in while the balls fly
    -- speed: moving first puts the target to sleep before it can do the
    -- same to us (a wild Gastly knows Hypnosis too) - species and level
    s = s + b[4] / 10 + (mon.level or 1) / 4
    -- what the section's wild ones do to it before it lands (M.catcher_risk,
    -- set by play: data/sweet_spot.lua) - 10% of its HP costs 10 points,
    -- about what Sleep Powder's 75% gains on Hypnosis' 60%
    if M.catcher_risk then
        local risk = M.catcher_risk(mon, best) or 0
        s = s - M.RISK_WEIGHT * 100 * risk
    end
    return s, bestMove
end

-- What species becomes by level L (level evolutions only).
function M.species_at(sp, L)
    for _ = 1, 3 do
        local nxt = nil
        for _, e in ipairs(D.evos[sp] or {}) do
            if e[1] == "level" and tonumber(e[2]) and tonumber(e[2]) <= L then nxt = e[3] end
        end
        if not nxt then break end
        sp = nxt
    end
    return sp
end

-- As a catcher once it has its best sleep move to come: {level, move, as =
-- the mon then, score} - or nil (none within M.PROSPECT_LEVELS, or it
-- knows its best one already).
function M.prospect(mon, up)
    local best = nil
    for _, n in ipairs(SLEEP) do
        local id = MV[n]
        local at = id and learns(mon, id, (mon.level or 1) + (up or M.PROSPECT_LEVELS))
        if at and at > (mon.level or 1) then
            local sp = M.species_at(mon.species, at)
            if sp ~= mon.species and M.is_keeper and M.is_keeper(mon) then at = nil end
            -- (what it is by then has to learn it then - not a later form)
            local ok = false
            for _, lm in ipairs(D.learn[sp] or {}) do if lm[2] == id and lm[1] == at then ok = true end end
            if not ok then at = nil end
            if at then
                local moves = {}
                for _, m in ipairs(mon.moves or {}) do moves[#moves + 1] = m end
                moves[#moves + 1] = id
                local as = {key = mon.key, species = sp, level = at, dvs = mon.dvs, moves = moves, shiny = mon.shiny}
                local s = M.catcher_score(as)
                if s and (not best or s > best.score) then best = {level = at, move = id, as = as, score = s} end
            end
        end
    end
    return best
end

-- Healer: score or nil.
function M.healer_score(mon)
    for _, n in ipairs(HEALS) do
        local id = MV[n]
        if id and learns(mon, id, 100) then return bst(M.final_form(mon.species)) / 100 end
    end
    return nil
end

-- HM slave: Cut a must - the first HM the story
-- needs (Ilex Forest); then the story's other HMs a point each, Fly half,
-- Flash a quarter (never needed in Crystal - Dark Cave works without it);
-- and a bit for being a weak fighter (no loss to give it HM moves). By its
-- final form: the copy that evolves does the job (Furret, Kingler) - the
-- one that stays a Sentret or Krabby waits in the box (team.pick leaves the
-- living dex's keepers out).
local HM_POINTS = {CUT = 1, SURF = 1, STRENGTH = 1, WHIRLPOOL = 1, WATERFALL = 1, FLY = 0.5, FLASH = 0.25}
function M.hm_score(mon)
    local f = M.final_form(mon.species)
    local can = {}
    for _, h in ipairs(D.hmcompat[f] or {}) do can[h] = true end
    if not can[MV.CUT] then return nil end
    local s = 0
    for _, n in ipairs(HMS) do if can[MV[n]] then s = s + (HM_POINTS[n] or 1) end end
    return s + (600 - bst(f)) / 300
end

-- A specialist on its own: strength of its final form, rarity, and how
-- well it hits with its own types. (Gen 2: a move's type decides physical
-- or special - Fire, Water, Grass, Electric, Psychic, Ice, Dragon and Dark
-- use Special Attack, the rest Attack. So Ledian's Bug and Flying moves
-- use its Attack of 35: a poor fighter, whatever its Special.)
function M.specialist_value(mon)
    local f = M.final_form(mon.species)
    local b = D.species[f][1]
    local t1, t2 = types_of(f)
    local physical = not SPECIAL_TYPES[t1]
    local hit = physical and b[2] or b[5]
    if t2 ~= t1 and (SPECIAL_TYPES[t2] ~= nil) ~= (not physical) then
        hit = math.max(hit, SPECIAL_TYPES[t2] and b[5] or b[2])   -- (its other type may use the better stat)
    end
    local strength = bst(f) / 100 + (hit - 80) / 40      -- ~2-6 overall, +-1 for the attack it uses
    return strength + M.rarity_bonus(mon.species), physical, t1, t2
end

-- A fighter's role: "physical" or "special" - the better of Attack and
-- Special of what it becomes by levelling (the moves it'll keep follow its
-- better stat: data/moveset.lua). Feraligatr (Attack 105, Special 79):
-- physical, whatever its Water type.
-- nil: no role - neither stat makes it an attacker (M.ROLE_MIN_STAT: Ledian,
-- Attack 35 and Special 55, isn't "special" just because 55 beats 35 - its
-- Bug and Flying moves use the 35).
M.ROLE_MIN_STAT = 70
function M.role(mon)
    local b = D.species[M.final_form(mon.species)][1]
    if math.max(b[2], b[5]) < M.ROLE_MIN_STAT then return nil end
    return b[2] >= b[5] and "physical" or "special"
end
-- Points for the fighters' roles: a physical and a special one +1, and
-- each beyond two of the same kind -0.75 - times M.ROLE_WEIGHT.
M.ROLE_WEIGHT = 3
function M.role_points(fighters)
    local n = {physical = 0, special = 0}
    for _, m in ipairs(fighters) do local r = M.role(m); if r then n[r] = n[r] + 1 end end
    local p = (n.physical > 0 and n.special > 0) and 1 or 0
    for _, k in ipairs({"physical", "special"}) do if n[k] > 2 then p = p - 0.75 * (n[k] - 2) end end
    return p * M.ROLE_WEIGHT, n
end

-- The specialists (+ the starter's types) together.
function M.team_value(specs, starter)
    local members = {}
    local value, phys, spec = 0, false, false
    for _, mon in ipairs(specs) do
        local v, physical, t1, t2 = M.specialist_value(mon)
        value = value + v
        if physical then phys = true else spec = true end
        members[#members + 1] = {t1, t2}
    end
    if starter then members[#members + 1] = {types_of(M.final_form(starter.species))} end
    -- Coverage: types something of ours hits for double with its own type.
    local covered = 0
    local types = all_types()
    for _, def in ipairs(types) do
        for _, m in ipairs(members) do
            if eff(m[1], def, def) > 1 or (m[2] ~= m[1] and eff(m[2], def, def) > 1) then covered = covered + 1; break end
        end
    end
    -- Shared weaknesses: attacking types that hit 2+ of ours for double.
    local shared = 0
    for _, atk in ipairs(types) do
        local n = 0
        for _, m in ipairs(members) do if eff(atk, m[1], m[2]) > 1 then n = n + 1 end end
        if n >= 2 then shared = shared + (n - 1) end
    end
    -- Two the same type: little point.
    local dup = 0
    for i = 1, #members do for j = i + 1, #members do
        if members[i][1] == members[j][1] then dup = dup + 1 end
    end end
    return value + covered * 0.35 - shared * 0.5 - dup * 1.5 + ((phys and spec) and 1 or 0)
end

-- The pair's three parts:
--   level    - their average level (an evolved, trained copy counts);
--   coverage - type coverage with the starter, shared weaknesses, the same
--              type twice, a physical and a special one, and how strong
--              their final forms are;
--   rarity   - M.rarity_bonus of each.
function M.team_parts(specs, starter)
    Budget.check()
    local members, lv, rar, strength = {}, 0, 0, 0
    local fighters = {}
    for _, mon in ipairs(specs) do
        local v, _, t1, t2 = M.specialist_value(mon)
        local r = M.rarity_bonus(mon.species)
        strength = strength + (v - r)
        rar = rar + r       -- (the starter: "not found wild" - one per game)
        lv = lv + (mon.level or 1)
        members[#members + 1] = {t1, t2}
        fighters[#fighters + 1] = mon
    end
    if starter then fighters[#fighters + 1] = starter end
    if #specs > 0 then lv = lv / #specs end
    if starter then members[#members + 1] = {types_of(M.final_form(starter.species))} end
    local covered, shared, dup = 0, 0, 0
    local types = all_types()
    for _, def in ipairs(types) do
        for _, m in ipairs(members) do
            if eff(m[1], def, def) > 1 or (m[2] ~= m[1] and eff(m[2], def, def) > 1) then covered = covered + 1; break end
        end
    end
    for _, atk in ipairs(types) do
        local n = 0
        for _, m in ipairs(members) do if eff(atk, m[1], m[2]) > 1 then n = n + 1 end end
        if n >= 2 then shared = shared + (n - 1) end
    end
    for i = 1, #members do for j = i + 1, #members do
        if members[i][1] == members[j][1] then dup = dup + 1 end
    end end
    -- (two of the same main type: -1.5 x M.ROLE_WEIGHT - raised with the
    -- roles, so a special attacker isn't taken at the price of a second
    -- Normal type: Ursaring + Noctowl)
    local cov = strength + covered * 0.35 - shared * 0.5 - dup * 1.5 * M.ROLE_WEIGHT + M.role_points(fighters)
    return {level = lv, coverage = cov, rarity = rar}
end
M.PART_WEIGHTS = {level = 1 / 3, coverage = 1 / 3, rarity = 1 / 3}
-- Each pair's parts as a share of the best among all the pairs looked at
-- (Lv 20 against the best Lv 36: 0.56), then weighted: values in 0-1.
function M.weigh_parts(list)
    local hi = {}
    for _, p in ipairs(list) do
        for k, v in pairs(p) do if hi[k] == nil or v > hi[k] then hi[k] = v end end
    end
    local out = {}
    for i, p in ipairs(list) do
        local v = 0
        for k, w in pairs(M.PART_WEIGHTS) do
            local top = hi[k] or 0
            v = v + w * (top > 1e-9 and math.max(0, p[k]) / top or 1)
        end
        out[i] = v
    end
    return out
end

-- ------------------------------------------------------------ the team

-- owned: {{key, species, level, moves = {ids}, shiny = bool, starter = bool}, ...}
-- current: a previous result (or nil). Returns {starter, catcher, hm,
-- healer, specialists = {...}, value, why = {lines}, changed = bool}.
-- Really shiny (the testing switch marks regular ones shiny for the team -
-- collection.lua keeps the truth in realShiny).
local function real(m)
    if not m then return false end
    if m.realShiny ~= nil then return m.realShiny == true end
    return m.shiny == true
end
-- The catcher's tier: 2 a shiny of the Butterfree line, 1 a regular
-- one, nil anything else. Any Caterpie or Metapod is a future catcher
-- (Sleep Powder at 15), however far off.
M.STYLE_CATCHERS = {"CATERPIE", "METAPOD", "BUTTERFREE"}
local styleSet, styleFor, styleList = nil, nil, nil
function M.style_line(sp)
    if not styleSet or styleFor ~= names or styleList ~= M.STYLE_CATCHERS then
        styleSet, styleFor, styleList = {}, names, M.STYLE_CATCHERS
        local want = {}
        for _, n in ipairs(M.STYLE_CATCHERS) do want[n] = true end
        for id, n in pairs(names) do if type(id) == "number" and want[tostring(n):upper()] then styleSet[id] = true end end
    end
    return styleSet[sp] == true
end
-- The second catcher's regular one: only a Zubat - its Leech Life is the one
-- regular weakening move that hurts Gastly too (all 45 target levels before
-- Falkner), trained to its best level (Lv 9, team.weakLevel). Only a shiny
-- Zubat replaces it - M.beats, shiny first.
M.STYLE_WEAK = {"ZUBAT"}
local weakSet, weakFor, weakList = nil, nil, nil
function M.weak_style(sp)
    if not weakSet or weakFor ~= names or weakList ~= M.STYLE_WEAK then
        weakSet, weakFor, weakList = {}, names, M.STYLE_WEAK
        local want = {}
        for _, n in ipairs(M.STYLE_WEAK) do want[n] = true end
        for id, n in pairs(names) do if type(id) == "number" and want[tostring(n):upper()] then weakSet[id] = true end end
    end
    return weakSet[sp] == true
end
function M.weak_ok(m) return M.weak_style(m.species) end
-- The HM slave's lines: the first shiny Sentret
-- becomes the HM slave and is evolved to Furret; only a shiny Krabby,
-- levelled to Kingler (Cut, Surf, Strength, Whirlpool), replaces it.
-- (data/goals.lua's RESERVED_LINES gives each line's first shiny to its
-- last form.)
M.STYLE_HM = {"SENTRET", "FURRET", "KRABBY", "KINGLER"}
local hmSet, hmFor, hmList = nil, nil, nil
function M.hm_style(sp)
    if not hmSet or hmFor ~= names or hmList ~= M.STYLE_HM then
        hmSet, hmFor, hmList = {}, names, M.STYLE_HM
        local want = {}
        for _, n in ipairs(M.STYLE_HM) do want[n] = true end
        for id, n in pairs(names) do if type(id) == "number" and want[tostring(n):upper()] then hmSet[id] = true end end
    end
    return hmSet[sp] == true
end
-- The TRAPPER: leads where a flee-prone target is
-- hunted - Teddiursa, Phanpy (the game's OftenFleeMons: 50% a turn while
-- awake and free), Unown (10%) - and catches it without switching: Mean
-- Look so it can't run, its own sleep move, then balls (a switch would end
-- Mean Look). A Gastly: Hypnosis from Lv 1, Mean Look at 13; trained to
-- that, or to the level where it outspeeds every flee-prone target still
-- needed (M.trap_speed_level - Mean Look must come before the wild one's
-- turn), whichever is higher. (No cap under Night Shade: the flee routine
-- never attacks, and weakening only ever uses a move that can't knock the
-- target out - Night Shade's fixed damage is checked exactly.)
-- Picked only while the section still needs a flee-prone one
-- (M.trap_needed, set by play). A regular one may do it, on the stream
-- too - the third such job, like the two catchers; a real shiny beats a regular one and
-- takes the job over, like every job.
M.STYLE_TRAP = {"GASTLY", "HAUNTER"}
M.trap_needed = nil      -- () -> true while a flee-prone target is still needed
M.trap_lead = false      -- the hunt's spot has one: the trapper leads (set by play)
local trapSet, trapFor, trapList = nil, nil, nil
function M.trap_style(sp)
    if not trapSet or trapFor ~= names or trapList ~= M.STYLE_TRAP then
        trapSet, trapFor, trapList = {}, names, M.STYLE_TRAP
        local want = {}
        for _, n in ipairs(M.STYLE_TRAP) do want[n] = true end
        for id, n in pairs(names) do if type(id) == "number" and want[tostring(n):upper()] then trapSet[id] = true end end
    end
    return trapSet[sp] == true
end
-- The level it has Mean Look at (0: knows it already).
function M.trap_level(mon) return MV.MEAN_LOOK and learns(mon, MV.MEAN_LOOK) or nil end
-- (mon) -> the level it outspeeds every flee-prone target still needed at
-- (set by play: sweet_spot.lua's outspeed_level); nil: Mean Look's level only.
M.trap_speed_level = nil
-- The HEADBUTTER: the team's Headbutt user for the Headbutt
-- trees of the second section - nothing else there can learn it before
-- TM02 (Ilex Forest, past the Cut tree). Headbutt works from any party
-- slot (the game checks the whole party), so it never leads: the catcher
-- does. Trained to Headbutt's level while hunting; it's also the plan's
-- Slowbro; a Slowbro does the job too. Picked only while
-- the section's trees need it (M.headbutt_needed, set by play). On the
-- stream a real shiny only; for testing a
-- regular one may do it, like the catchers. A real shiny beats a regular
-- one, like every job.
M.STYLE_HEADBUTT = {"SLOWPOKE", "SLOWBRO"}
M.headbutt_needed = nil  -- () -> true while the section's trees need a Headbutt user (set by play); nil: never
M.headbutting = false    -- the hunt's spot is a tree: the headbutter rides along (set by play)
-- () -> true when TM02 Headbutt is in the bag (set by play): then the
-- headbutter is taught it (data/tms.lua) instead of 26 levels of
-- training. nil: trained to the level only.
M.headbutt_tm = nil
local hbSet, hbFor, hbList = nil, nil, nil
function M.headbutt_style(sp)
    if not hbSet or hbFor ~= names or hbList ~= M.STYLE_HEADBUTT then
        hbSet, hbFor, hbList = {}, names, M.STYLE_HEADBUTT
        local want = {}
        for _, n in ipairs(M.STYLE_HEADBUTT) do want[n] = true end
        for id, n in pairs(names) do if type(id) == "number" and want[tostring(n):upper()] then hbSet[id] = true end end
    end
    return hbSet[sp] == true
end
-- The level it has Headbutt at (0: knows it already; nil: never by levelling).
function M.headbutt_level(mon) return MV.HEADBUTT and learns(mon, MV.HEADBUTT) or nil end

function M.catcher_tier(m)
    local line = M.style_line(m.species)
    if not line then return nil end
    return real(m) and 2 or 1
end
-- A tie: the one in the party over one in the box - no PC trip for the
-- same thing.
function M.in_party_first(m, best)
    return best ~= nil and m.where == "party" and best.where ~= "party"
end
local function beats(m, s, bm, bs)
    if not bm then return true end
    local rm, rb = real(m), real(bm)
    if rm ~= rb then return rm end
    return s > bs or (s == bs and M.in_party_first(m, bm))
end
M.beats = beats

function M.pick(owned, current)
    local starter = nil
    for _, m in ipairs(owned) do if m.starter then starter = m end end
    local used = {}
    if starter then used[starter.key] = true end
    local why = {}
    local out = {starter = starter, specialists = {}}

    -- The catcher, by M.catcher_tier first:
    -- a Butterfree - a shiny one over a regular one, nothing else. In a
    -- tier, the current catcher stays unless the other is clearly better
    -- (M.REPLACE_MARGIN).
    local bestC, bestCS, bestCM, bestCT
    local curKey = current and current.catcher and current.catcher.key
    local function c_better(m, tier, sc)
        if not bestC then return true end
        if tier ~= bestCT then return tier > bestCT end
        if bestC.key == curKey then return sc > bestCS * (1 + M.REPLACE_MARGIN) end
        if m.key == curKey then return sc * (1 + M.REPLACE_MARGIN) >= bestCS end
        return sc > bestCS or (sc == bestCS and M.in_party_first(m, bestC))
    end
    for _, m in ipairs(owned) do
        if not used[m.key] then
            local tier = M.catcher_tier(m)
            local sc, mv = nil, nil
            if tier then sc, mv = M.catcher_score(m) end
            if sc and c_better(m, tier, sc) then bestC, bestCS, bestCM, bestCT = m, sc, mv, tier end
        end
    end
    if bestC then
        used[bestC.key] = true; out.catcher = bestC
        why[#why + 1] = string.format("Catcher: %s (%s)", name(bestC.species), D.moves[bestCM][1]:gsub("_", " "):lower())
    end
    -- The future catcher: trained to its sleep move first, then it takes
    -- over at the next team pick. (Not marked used: it can be a specialist
    -- or anything else meanwhile.)
    local bestP, bestPT = nil, nil
    for _, m in ipairs(owned) do
        if m ~= bestC and not m.egg then
            -- (a higher tier than the catcher's - or the same tier and clearly
            -- better once it has its sleep move: a Caterpie trained to a
            -- Lv 15 Butterfree's Sleep Powder over a Gastly's Hypnosis)
            local tier = M.catcher_tier(m)
            local p = tier and (not bestCT or tier >= bestCT) and M.prospect(m, 100)
            if p and bestCT and tier == bestCT and p.score <= (bestCS or 0) * (1 + M.REPLACE_MARGIN) then p = nil end
            if p and (not bestP or tier > bestPT or (tier == bestPT and p.score > bestP.score)) then
                p.mon = m
                bestP, bestPT = p, tier
            end
        end
    end
    if bestP then
        out.prospect = bestP
        local m = bestP.mon
        why[#why + 1] = string.format("Future catcher: %s%s at Lv %d (%s) - trained there first", name(m.species),
            bestP.as.species ~= m.species and (" -> " .. name(bestP.as.species)) or "", bestP.level, D.moves[bestP.move][1]:gsub("_", " "):lower())
    end

    -- The trapper: while a flee-prone target is still needed - the highest
    -- level (the least training, the fastest), a real shiny first.
    -- (before the specialists: a shiny Gastly is the trapper first)
    if M.trap_needed and M.trap_needed() then
        local bestT, bestTS
        for _, m in ipairs(owned) do
            -- (one that knows Mean Look, or still below its level - past it
            -- without it, it turned it down and Gen 2 has no move reminder:
            -- a Lv 32 Haunter without it was the trapper and never led; the
            -- replay test, 2026-11-15 - as the headbutter's own check)
            local tl = M.trap_style(m.species) and M.trap_level(m)
            if not used[m.key] and tl and (tl == 0 or tl > (m.level or 0)) then
                local s = m.level or 0
                if beats(m, s, bestT, bestTS) then bestT, bestTS = m, s end
            end
        end
        if bestT then
            used[bestT.key] = true; out.trap = bestT
            -- (to Mean Look - or to outspeed every flee-prone target still
            -- needed, if that's higher)
            local speedL = M.trap_speed_level and M.trap_speed_level(bestT) or 0
            out.trapLevel = math.max(M.trap_level(bestT), speedL, bestT.level or 0)
            local tl = M.trap_level(bestT)
            why[#why + 1] = string.format("Trapper: %s Lv %d (%s%s - it leads where a target that runs away is hunted)",
                name(bestT.species), bestT.level or 0, tl == 0 and "knows Mean Look" or string.format("Mean Look at Lv %d", tl),
                out.trapLevel > (bestT.level or 0) and string.format(", trained to Lv %d", out.trapLevel) or "")
        end
    end

    -- The headbutter: while the section's trees need one - the highest
    -- level (the least training), a real shiny first; on the stream a real
    -- shiny only. (Before the specialists: a shiny Slowpoke is the
    -- headbutter first, not one of the fighters.)
    if M.headbutt_needed and M.headbutt_needed() then
        local tm = M.headbutt_tm ~= nil and M.headbutt_tm() == true
        -- (one past Headbutt's level that doesn't know it was offered it and
        -- turned it down - Gen 2 has no move reminder: only TM02 helps)
        local function can(m)
            local hl = M.headbutt_level(m)
            return hl ~= nil and (hl == 0 or hl > (m.level or 0) or tm)
        end
        local bestB, bestBS
        -- (the current headbutter keeps the job - not the copy being trained
        -- to Slowbro that passes its level; only a real shiny replacing a
        -- regular one takes it over - review, 2026-11-14)
        local curB = current and current.headbutt and current.headbutt.fp
        local curReal = false
        for _, m in ipairs(owned) do if curB and m.fp == curB and real(m) then curReal = true end end
        for _, m in ipairs(owned) do
            if not used[m.key] and not m.egg and M.headbutt_style(m.species) and can(m)
                and (real(m) or not M.SHINY_ONLY) then
                local s = m.level or 0
                if curB and bestB and (m.fp == curB) ~= (bestB.fp == curB) then
                    local other = m.fp == curB and bestB or m
                    local takeOver = real(other) and not curReal
                    if (m.fp == curB) ~= takeOver then bestB, bestBS = m, s end
                elseif beats(m, s, bestB, bestBS) then bestB, bestBS = m, s end
            end
        end
        if bestB then
            used[bestB.key] = true; out.headbutt = bestB
            local hl = M.headbutt_level(bestB)
            out.headbuttLevel = math.max(hl, bestB.level or 0)
            -- (TM02 in the bag: taught it - no training; data/tms.lua
            -- teaches the headbutter first)
            out.headbuttTeach = (hl > 0 and tm) or nil
            if out.headbuttTeach then out.headbuttLevel = bestB.level or 0 end
            why[#why + 1] = string.format("Headbutter: %s Lv %d (%s - it rides along for the Headbutt trees)",
                name(bestB.species), bestB.level or 0,
                hl == 0 and "knows Headbutt" or out.headbuttTeach and "TM Headbutt in the bag: taught it"
                    or string.format("Headbutt at Lv %d, trained there", hl))
        end
    end

    -- The specialists: the best combination of shinies left.
    local pool = {}
    local closed = M.specialists_open ~= nil and not M.specialists_open()
    if closed then why[#why + 1] = "Specialists: none yet - picked after the first badge" end
    for _, m in ipairs(owned) do if not closed and real(m) and not used[m.key] then pool[#pool + 1] = m end end
    -- (the starter: one candidate among them - M.FIGHTERS slots in all;
    -- the 16 strongest looked at, every set of them tried)
    local optional = M.STARTER_OPTIONAL and starter and not closed and #pool > 0 and M.SPECIALISTS > 0
    if optional then
        used[starter.key] = nil
        table.sort(pool, function(a, b)
            local va, vb = M.specialist_value(a) + (a.level or 0) / 10, M.specialist_value(b) + (b.level or 0) / 10
            if va ~= vb then return va > vb end
            return tostring(a.key) < tostring(b.key)
        end)
        -- (one copy of each final form - the best: four Golems and four
        -- Victreebels filled the field and Gengar never got into it, in a
        -- simulation on the run's own boxes, 2026-11-14)
        local seenForm, kept = {}, {}
        for _, m in ipairs(pool) do
            local f = M.final_form(m.species)
            if not seenForm[f] then seenForm[f] = true; kept[#kept + 1] = m end
        end
        pool = kept
        while #pool > 15 do table.remove(pool) end
        table.insert(pool, 1, starter)
    end
    local bestSet, bestV = {}, 0
    local n = #pool
    local k = math.min(optional and (M.SPECIALISTS + 1) or M.SPECIALISTS, n)
    -- (every pair looked at - and the current one - scaled together: level,
    -- coverage, rarity a third each, M.team_parts)
    local sets = {}
    local function try(set) sets[#sets + 1] = {table.unpack(set)} end
    if k == 1 then for a = 1, n do try({pool[a]}) end
    elseif k == 2 then for a = 1, n do for b = a + 1, n do try({pool[a], pool[b]}) end end
    elseif k >= 3 then for a = 1, n do for b = a + 1, n do for c = b + 1, n do try({pool[a], pool[b], pool[c]}) end end end end
    local still = nil
    if not closed and current and current.specialists and #current.specialists > 0 then
        local have = {}
        for _, m in ipairs(owned) do have[m.key] = m end
        still = {}
        for _, m in ipairs(current.specialists) do if have[m.key] and not used[m.key] and real(have[m.key]) then still[#still + 1] = have[m.key] end end
        local want = #current.specialists
        -- (the current fighters: its specialists and, if it had it, the starter)
        if optional and current.starter and have[current.starter.key] then
            still[#still + 1] = have[current.starter.key]
            want = want + 1
        end
        if not (#still == want and #still >= k and #still <= (optional and (M.SPECIALISTS + 1) or M.SPECIALISTS)) then still = nil end
    end
    local parts = {}
    -- (the starter in the set itself when it's a candidate, else alongside)
    local alongside = (not optional) and starter or nil
    for i, set in ipairs(sets) do parts[i] = M.team_parts(set, alongside) end
    if still then parts[#sets + 1] = M.team_parts(still, alongside) end
    local vals = M.weigh_parts(parts)
    for i, set in ipairs(sets) do
        if vals[i] > bestV or #bestSet == 0 then bestSet, bestV = set, vals[i] end
    end
    -- Keep the current ones unless the new ones are clearly better.
    if still then
        local v = vals[#sets + 1]
        if bestV < v * (1 + M.REPLACE_MARGIN) + 1e-9 then bestSet, bestV = still, v end
    end
    if optional then
        out.starter = nil
        for _, m in ipairs(bestSet) do if m == starter then out.starter = starter end end
        if out.starter then
            used[starter.key] = true
        else
            out.benched = starter
            why[#why + 1] = string.format("Starter: %s to the box - three specialists do better", name(starter.species))
        end
    end
    for _, m in ipairs(bestSet) do
        if m == starter then goto nextSpec end
        used[m.key] = true
        out.specialists[#out.specialists + 1] = m
        local f = M.final_form(m.species)
        local r = D.rarity[m.species]
        why[#why + 1] = string.format("Specialist: %s%s (%s%s)", name(m.species), f ~= m.species and (" -> " .. name(f)) or "",
            D.types[D.species[f][2]]:lower() .. (D.species[f][3] ~= D.species[f][2] and ("/" .. D.types[D.species[f][3]]:lower()) or ""),
            r and string.format(", %d%% at best", r[1]) or ", not found wild")
        ::nextSpec::
    end
    out.value = bestV

    -- The second catcher: a low-level one from the
    -- rest for the weak targets the main catcher can't weaken safely - its
    -- own slot, in the party all the time. Scored by M.weak_score(mon,
    -- catcher) (set by play: data/sweet_spot.lua) - nil once the catcher
    -- covers everything still wanted: then the slot is the healer's.
    local wc = out.catcher or (out.prospect and out.prospect.as)
    if M.weak_score and wc then
        -- (its score counts how fast it weakens them too, at its best level
        -- a few up - weakLevel: trained to it, then no more EXP)
        local bestW, bestWS, bestL, bestN
        local curW = current and current.weak and current.weak.fp
        local function better(m, s)
            if not bestW then return true end
            local rm, rb = real(m), real(bestW)
            if rm ~= rb then return rm end
            if math.abs(s - bestWS) > 1e-6 then return s > bestWS end
            if curW and (m.fp == curW) ~= (bestW.fp == curW) then return m.fp == curW end
            if (m.level or 0) ~= (bestW.level or 0) then return (m.level or 0) > (bestW.level or 0) end
            return M.in_party_first(m, bestW)
        end
        for _, m in ipairs(owned) do
            if not used[m.key] and M.weak_ok(m) then
                local s, L, n = M.weak_score(m, wc)
                if s and better(m, s) then bestW, bestWS, bestL, bestN = m, s, L, n end
            end
        end
        if bestW then
            used[bestW.key] = true; out.weak = bestW
            local keep = current and current.weak and current.weak.key == bestW.key and current.weakLevel
            out.weakLevel = keep or bestL or bestW.level
            local at = (out.weakLevel > (bestW.level or 0)) and string.format(", best at Lv %d - trained there", out.weakLevel) or ""
            why[#why + 1] = string.format("Second catcher: %s Lv %d (weakens %d of the weak ones the catcher can't, worth %.1f by how fast%s)", name(bestW.species),
                bestW.level or 0, bestN or math.floor(bestWS), bestWS, at)
        end
    end

    -- The healer: the same slot, when no second catcher is needed.
    if not out.weak then
        local bestL, bestLS
        for _, m in ipairs(owned) do
            if not used[m.key] and (m.shiny or not M.SHINY_ONLY) then
                local s = M.healer_score(m)
                if s and beats(m, s, bestL, bestLS) then bestL, bestLS = m, s end
            end
        end
        if bestL then used[bestL.key] = true; out.healer = bestL; why[#why + 1] = "Healer: " .. name(bestL.species) end
    end

    -- The HM slave: from the rest (after the healer - a Milk Drink Miltank
    -- can carry Surf and Strength, but healers are rare and HM carriers aren't).
    local bestH, bestHS
    for _, m in ipairs(owned) do
        if not used[m.key] and (real(m) or (M.HM_STANDIN and not M.SHINY_ONLY)) and M.hm_style(m.species) and not (M.is_keeper and M.is_keeper(m)) then
            local s = M.hm_score(m)
            -- (a regular stand-in keeps the job against another regular one -
            -- no swapping at every Center; a real shiny still takes it over:
            -- beats() puts real first. Review, 2026-11-15)
            if s and not real(m) and current and current.hm and current.hm.fp == m.fp then s = s + 1000 end
            if s and beats(m, s, bestH, bestHS) then bestH, bestHS = m, s end
        end
    end
    if bestH then
        used[bestH.key] = true; out.hm = bestH
        local hms = {}
        local f = M.final_form(bestH.species)
        for _, h in ipairs(D.hmcompat[f]) do hms[#hms + 1] = D.moves[h][1]:lower() end
        why[#why + 1] = string.format("HM slave: %s%s (%s)", name(bestH.species), f ~= bestH.species and (" -> " .. name(f)) or "", table.concat(hms, ", "))
    end

    -- Changed from the current team?
    local function keys(t)
        local ks = {}
        for _, r in ipairs({"starter", "catcher", "hm", "healer", "weak", "trap", "headbutt"}) do if t[r] then ks[#ks + 1] = r .. "=" .. t[r].key end end
        if t.prospect then ks[#ks + 1] = "prospect=" .. t.prospect.mon.key end
        local sk = {}
        for _, m in ipairs(t.specialists or {}) do sk[#sk + 1] = m.key end
        table.sort(sk)
        ks[#ks + 1] = table.concat(sk, ",")
        return table.concat(ks, ";")
    end
    out.changed = current == nil or keys(current) ~= keys(out)
    out.why = why
    return out
end

-- The party in order for hunting (catcher first) or for the story (the
-- strongest first): a list of keys. Six at most: starter, catcher, the
-- specialists, the second catcher or the healer, the future catcher (in
-- training - the HM slave waits in the box if there's no room), the HM slave.
function M.party_order(team, hunting)
    local out, seen = {}, {}
    local function add(m)
        if m and not seen[m.key] and #out < M.PARTY then seen[m.key] = true; out[#out + 1] = m.key end
    end
    if hunting and M.trap_lead then add(team.trap) end
    if hunting then add(team.catcher) end
    add(team.starter)
    for _, m in ipairs(team.specialists) do add(m) end
    if not hunting then add(team.catcher) end
    -- (the HM slave's slot from the second section on - M.hm_first: after
    -- the fighters, so it never leads a story fight - review, 2026-11-15)
    if M.hm_first and M.hm_first() then add(team.hm) end
    add(team.weak)
    add(team.healer)
    -- (the trapper: here when it's needed - a target that runs away, or
    -- still to be trained to Mean Look - else after the future catcher and
    -- the HM slave; teamer.plan_moves keeps it in the box then if there's no
    -- room - review, 2026-11-14)
    local trapNow = team.trap and (M.trap_lead or (team.trapLevel and (team.trap.level or 0) < team.trapLevel))
    if trapNow then add(team.trap) end
    -- (the headbutter the same way: here while the hunt's spot is a tree -
    -- M.headbutting - or it's still to be trained to Headbutt (or taught
    -- TM02), else last; it never leads - Headbutt works from any slot)
    if M.headbutt_now(team) then add(team.headbutt) end
    add(team.prospect and team.prospect.mon)
    add(team.hm)
    add(team.trap)
    add(team.headbutt)
    return out
end

-- Whether the headbutter needs its party slot now: the hunt's spot is a
-- tree (M.headbutting), or it's under Headbutt's level, or TM02 waits for
-- it (team.headbuttTeach). teamer.plan_moves asks the same (and the one
-- being trained, Teamer.front).
function M.headbutt_now(team)
    local hb = team and team.headbutt
    if not hb then return false end
    if M.headbutting then return true end
    if team.headbuttTeach then return true end
    return team.headbuttLevel ~= nil and (hb.level or 0) < team.headbuttLevel
end

-- (the same pick for the same inputs: kept, a copy handed out - the hunt asks
-- every round, and working it out again took 15+ frames: the player stood
-- still on the stream, 2026-12-19. The inputs: every owned mon and the
-- current team as they are, the game's badges/TMs/bag/event flags (one hash
-- of WRAM D857-DB71 - story, items), the hooks play sets, and the hour.)
do
    local plain = M.pick
    local kept = nil
    -- (a mon of the kept pick comes back as the caller's own table of that
    -- mon - same as a fresh pick, which hands out the owned list's tables)
    local function copy(v, seen, mons)
        if type(v) ~= "table" then return v end
        if seen[v] then return seen[v] end
        if mons and v.key ~= nil and mons[v.key] then seen[v] = mons[v.key]; return mons[v.key] end
        local c = {}
        seen[v] = c
        for k, x in pairs(v) do c[copy(k, seen, mons)] = copy(x, seen, mons) end
        return setmetatable(c, getmetatable(v))
    end
    local function mon_sig(m, parts)
        if type(m) ~= "table" then parts[#parts + 1] = tostring(m); return end
        local mv = {}
        for i, x in ipairs(m.moves or {}) do mv[i] = tostring(type(x) == "table" and (x.id or x[1]) or x) end
        parts[#parts + 1] = table.concat({tostring(m.key), tostring(m.species), tostring(m.level),
            tostring(m.dvs and m.dvs[1]), tostring(m.dvs and m.dvs[2]), table.concat(mv, ","), tostring(m.item),
            tostring(m.starter), tostring(m.shiny), tostring(m.egg), tostring(m.ot), tostring(m.id)}, ":")
    end
    local function current_sig(cur, parts)
        if type(cur) ~= "table" then parts[#parts + 1] = "cur:" .. tostring(cur); return end
        local ks = {}
        for k in pairs(cur) do ks[#ks + 1] = tostring(k) end
        table.sort(ks)
        for _, k in ipairs(ks) do
            local v = cur[k]
            if type(v) == "table" and v.key then parts[#parts + 1] = k .. "=" .. tostring(v.key)
            elseif type(v) == "table" then
                local sub = {}
                for i, x in ipairs(v) do sub[i] = type(x) == "table" and tostring(x.key) or tostring(x) end
                parts[#parts + 1] = k .. "=[" .. table.concat(sub, ",") .. "]"
            else parts[#parts + 1] = k .. "=" .. tostring(v) end
        end
    end
    M.pick = function(owned, current)
        local okH, h = false, nil
        if memory and memory.hash_region ~= nil then okH, h = pcall(memory.hash_region, 0xD857, 0xDB72 - 0xD857, "System Bus") end
        if not (okH and type(h) == "string") then return plain(owned, current) end
        local parts = {h, os.date("%H"), tostring(M.trap_needed and M.trap_needed()), tostring(M.headbutt_needed and M.headbutt_needed())}
        for _, m in ipairs(owned or {}) do mon_sig(m, parts) end
        current_sig(current, parts)
        local sig = table.concat(parts, "|")
        if kept and kept.sig == sig then
            local mons = {}
            for _, m in ipairs(owned or {}) do if type(m) == "table" and m.key ~= nil then mons[m.key] = m end end
            local out = copy(kept.out, {}, mons)
            return out
        end
        local out = plain(owned, current)
        kept = {sig = sig, out = copy(out, {})}
        return out
    end
end

return M
