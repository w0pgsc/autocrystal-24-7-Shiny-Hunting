-- fighter.lua (lives in modules/data/)
-- Fights a battle to the end in BizHawk: picks the move that does the most
-- (expected) damage, switches to the party member with the best type
-- matchup when that's clearly better, sends out the best one after a
-- faint, takes the trainer's "change POKéMON?" offer when it helps, lets
-- evolutions happen, and learns a new move only when it hits harder than
-- the weakest damaging move it would replace (never over an HM move or a
-- status move).
--
-- Which question a YES/NO box asks comes from the game's own routines
-- (ROM hooks): ForgetMove ("Delete an older move...?"), LearnMove.cancel
-- ("Stop learning...?") and OfferSwitch ("...change POKéMON?"). Anything
-- else is answered NO (B), and the screen's text goes in the log. Text is
-- moved on with A - never B, which would cancel an evolution.
--
-- The choices (M.expected, M.matchup, M.best_move, M.pick, M.learn) are
-- plain functions on tables, so they're tested offline.

local M = {}
local hasEvents, ClipEvents = pcall(require, "data.clip_events")
if not hasEvents then
    ClipEvents = {stamp = function() end, ball = function() end, confirm = function() end}
end

local Warmup = require("data.warmup")
local Screen = require("data.screen")
local Moveset = require("data.moveset")
local D, State, ButtonWait, Names
local log = print

local function rom(bank, addr) return bank == 0 and addr or bank * 0x4000 + (addr - 0x4000) end
-- (pokecrystal11.sym; English Crystal 1.0 and 1.1 share them)
local HOOKS = {
    battleMenu = rom(0x09, 0x4EF2),   -- LoadBattleMenu: FIGHT/PKMN/PACK/RUN opens
    moveSelect = rom(0x0F, 0x64BC),   -- MoveSelectionScreen
    partyMenu = rom(0x0F, 0x5313),    -- JumpToPartyMenuAndPrintText (in battle)
    monMenu = rom(0x09, 0x4E99),      -- BattleMonMenu: SWITCH/STATS/CANCEL
    yesNo = rom(0x00, 0x1DD2),        -- PlaceYesNoBox (YesNoBox falls into it)
    offer = rom(0x0F, 0x574B),        -- OfferSwitch
    forget = rom(0x01, 0x65D3),       -- ForgetMove: "Delete an older move...?"
    forgetList = rom(0x01, 0x65EE),   -- ForgetMove.loop: the list of moves
    stopLearning = rom(0x01, 0x65B5), -- LearnMove.cancel: "Stop learning...?"
    lost = rom(0x0F, 0x538E),         -- LostBattle
    evolve = rom(0x13, 0x65E1),       -- EvolutionAnimation: a party member evolves (B held: stops it)
    evolveStopped = rom(0x10, 0x6454),-- CancelEvolution: "Huh? X stopped evolving!"
}
-- The Bug-Catching Contest's own battle menu (ContestBattleMenu, 09:4F13:
-- FIGHT / PKMN / PARKBALL×nn / RUN - BattleMenu runs it instead of
-- LoadBattleMenu when wBattleType is BATTLETYPE_CONTEST). Its hook is in
-- the "Contest" group: on only while data/contest.lua runs a contest.
local CONTEST_MENU = rom(0x09, 0x4F13)
M.CONTEST_GROUP = "Contest"
-- The contest's Park Balls: a count of their own (wParkBallsRemaining), not
-- in the Pack; PARKBALL on the menu throws one at once (BattleMenu_Pack's
-- .contest: wCurItem = PARK_BALL, DoItemEffect - no Pack, so no potions).
local PARK_BALL, PARK_BALLS_LEFT = 177, 0xDC79
local A = {
    menuY = 0xCFA9, menuX = 0xCFAA,
    bmon = 0xC62C,            -- wBattleMon: the battle struct layout below
    emon = 0xD206,            -- wEnemyMon
    curBattleMon = 0xD0D4, curPartyMon = 0xD109, newMove = 0xD262,   -- wPutativeTMHMMove
    disabledMove = 0xC6F5,
    myLevels = 0xC6CC, enemyLevels = 0xC6D4,   -- wPlayer/EnemyStatLevels: atk def spd sat sdf acc eva, 7 = neutral
    numBalls = 0xD8D7, balls = 0xD8D8,  -- the Balls pocket: count, then {id, quantity}
    numItems = 0xD892,                  -- the Items pocket: count, then {id, quantity}
    curPocket = 0xCF65,                 -- wCurPocket: 0 Items, 1 Balls, 2 Key Items, 3 TM/HM
    curItem = 0xD106,                   -- wCurItem: the Pack's highlighted item
    joypadFilter = 0xCFA8,              -- wMenuJoypadFilter: the Pack's list takes Up/Down (& 0xC0)
    partyCount = 0xDCD7, partySpecies = 0xDCD8, party = 0xDCDF, partyLen = 0x30,
}
-- battle struct: species 0, moves 2-5, PP 8-11, level 13, status 14,
-- HP 16, max HP 18, atk 20, def 22, spd 24, sat 26, sdf 28, types 30/31.
-- party struct: species 0, moves 2-5, PP 23-26, level 31, status 32,
-- HP 34, max HP 36, atk 38, def 40, spd 42, sat 44, sdf 46.
local EGG = 0xFD

local name_of, move_name   -- (defined with the RAM readers below)
local H = {}        -- set by the hooks (to the frame they ran on), taken by the loop
-- The living dex's keepers (data/goals.lua: the copy of each form that
-- stays as it is): fingerprints (data/family.lua) - their evolution is
-- stopped with B. Set by whoever has the plan (play, hunt, evolve).
M.no_evolve = {}
-- copies(fp, species) -> how many of that fingerprint and species are
-- owned (play sets it; nil: 1) - data/goals.lua's stays.
M.copies = nil
-- Fingerprints never brought in for switch-training: the catcher once it's
-- at its sweet spot (data/sweet_spot.lua) - more EXP would take it past it.
M.no_partner = {}
-- The one to bring in first for switch-training when it can take the wild
-- one on.
M.partner_first = nil
-- Each one's job, for the moves it keeps (data/moveset.lua's locks):
-- {[fp] = "catcher" / "trap" / "weak"}. Set by play from the team.
M.roles = {}
-- Fingerprints never sent in to fight:
-- only as the last one standing, or to weaken a catch.
M.no_fight = {}
local ctx = nil     -- the question the next YES/NO asks: "forget" / "stop" / "offer"

function M.setup(battleData, state, buttonWait, mem, names, logger)
    D, State, ButtonWait, Names = battleData, state, buttonWait, names or {}
    log = logger or print
    M.build_chart()
    Moveset.setup(D, M, Names)
    M.mem = mem
    if mem then
        if hasEvents then ClipEvents.register(mem) end
        for name, addr in pairs(HOOKS) do
            mem.RegisterROMHook(addr, function()
                H[name] = emu.framecount()
                if name == "forget" then ctx = "forget"
                elseif name == "stopLearning" then ctx = "stop"
                elseif name == "offer" then ctx = "offer" end
            end, "Fighter " .. name, nil, "Fighter")
        end
        -- (the contest's menu counts as the battle menu: the same turn logic)
        mem.RegisterROMHook(CONTEST_MENU, function() H.battleMenu = emu.framecount() end, "Fighter contestMenu", nil, M.CONTEST_GROUP)
    end
end

-- ------------------------------------------------------------ the choices

local EFF = {}      -- EFF[attacking type][defending type] = multiplier
M.GHOST = 8         -- (the Ghost type's id; set from the data in build_chart)
function M.build_chart()
    for id, n in pairs(D.types or {}) do if n == "GHOST" then M.GHOST = id end end
    EFF = {}
    for _, c in ipairs(D.chart) do
        EFF[c[1]] = EFF[c[1]] or {}
        EFF[c[1]][c[2]] = c[3] / 10
    end
end
function M.effectiveness(atype, t1, t2)
    local row = EFF[atype] or {}
    local m = row[t1] or 1
    if t2 ~= t1 then m = m * (row[t2] or 1) end
    return m
end

-- Moves that don't hit (or hit oddly) on their own: no damage counted.
local NO_DAMAGE = {EFFECT_SELFDESTRUCT = true, EFFECT_OHKO = true, EFFECT_COUNTER = true,
    EFFECT_MIRROR_COAT = true, EFFECT_FUTURE_SIGHT = true, EFFECT_PRESENT = true, EFFECT_BEAT_UP = true}
local HITS = {EFFECT_MULTI_HIT = 3, EFFECT_DOUBLE_HIT = 2, EFFECT_POISON_MULTI_HIT = 2, EFFECT_TRIPLE_KICK = 2.3}
local SLOW = {EFFECT_HYPER_BEAM = 0.5, EFFECT_RAZOR_WIND = 0.5, EFFECT_SKY_ATTACK = 0.5,
    EFFECT_SOLARBEAM = 0.5, EFFECT_SKULL_BASH = 0.5, EFFECT_FLY = 0.6}
local VARIES = {EFFECT_MAGNITUDE = 70, EFFECT_RETURN = 70, EFFECT_FRUSTRATION = 30, EFFECT_HIDDEN_POWER = 50,
    EFFECT_REVERSAL = 40}
-- Return and Frustration by the player's own friendship when it's known
-- (mon.happiness - party_mons reads it): power = friendship x 10 / 25, 102
-- at 255 (Frustration the other way round). The fixed 70 made Return no
-- better than Stomp on a friendly Kingler.
local function varies_power(att, eff)
    local h = att and att.happiness
    if h and eff == "EFFECT_RETURN" then return math.max(1, math.floor(h * 10 / 25)) end
    if h and eff == "EFFECT_FRUSTRATION" then return math.max(1, math.floor((255 - h) * 10 / 25)) end
    return VARIES[eff]
end
M.varies_power = varies_power

-- Expected damage of move id from att on def (a mon: {level, hp, atk,
-- def, sat, sdf, t1, t2, status}). Gen 2's formula, no random roll or
-- crits, times accuracy.
function M.expected(att, def, moveId)
    local mv = D.moves[moveId]
    if not mv then return 0 end
    local _, eff, power, typ, acc = mv[1], mv[2], mv[3], mv[4], mv[5]
    if NO_DAMAGE[eff] then return 0 end
    local m = M.effectiveness(typ, def.t1, def.t2)
    if m == 0 then return 0 end
    local hit = acc / 100
    if eff == "EFFECT_LEVEL_DAMAGE" or eff == "EFFECT_PSYWAVE" then return att.level * hit end
    if eff == "EFFECT_STATIC_DAMAGE" then return power * hit end
    if eff == "EFFECT_SUPER_FANG" then return math.floor(def.hp / 2) * hit end
    if eff == "EFFECT_DREAM_EATER" and (def.status or 0) & 7 == 0 then return 0 end   -- only on a sleeper
    if eff == "EFFECT_SNORE" and (att.status or 0) & 7 == 0 then return 0 end
    power = varies_power(att, eff) or power
    if power <= 1 then return 0 end
    local special = typ >= 20
    local a = special and att.sat or att.atk
    local d = special and def.sdf or def.def
    if not a or not d or d == 0 then return 0 end
    local dmg = math.floor(math.floor(math.floor(2 * att.level / 5 + 2) * power * a / d) / 50) + 2
    if typ == att.t1 or typ == att.t2 then dmg = dmg * 1.5 end
    dmg = dmg * m * (HITS[eff] or 1) * (SLOW[eff] or 1) * hit
    if eff == "EFFECT_FALSE_SWIPE" then dmg = math.min(dmg, def.hp - 1) end   -- never the last HP
    return dmg
end

-- The best move a mon has against def: slot (1-4), id, damage as a share
-- of def's HP now. mon.moves = {{id, pp}, ...}; skips no-PP and disabled.
function M.best_move(mon, def, disabled)
    local best, bestSlot, bestId = -1, nil, nil
    for slot, mvs in ipairs(mon.moves) do
        if mvs[1] ~= 0 and mvs[2] > 0 and mvs[1] ~= disabled then
            local d = M.expected(mon, def, mvs[1])
            if d > best then best, bestSlot, bestId = d, slot, mvs[1] end
        end
    end
    if not bestSlot then return nil, nil, 0 end
    return bestSlot, bestId, best / math.max(1, def.hp)
end

-- The move to attack with (the fight's own pick - best_move stays the
-- strongest, for the safety checks). Only moves that knock def out as fast
-- as the fastest one does - its turns counted at the LOWEST damage roll,
-- without the accuracy, so "one hit" means one hit for sure, as one_shot's
-- poison/sleep rule needs (review, 2026-11-15) - and as accurate as 90% or
-- the strongest move's accuracy. Among those the cheapest in seconds: the
-- turns a miss adds (turns / accuracy, M.T_TURN each) plus the HP it costs us
-- as heal time (M.T_HEAL for 70% of our HP, as solo_ok counts it) - their
-- hits while it lasts and the recoil (a quarter of what it deals: the
-- target's HP, when it does all the work). A recoil move that would knock
-- ourselves out is never picked while another can do it. So Tackle where it
-- knocks it out as surely as Take Down: a Lv 28
-- Pineco used Take Down on Lv 5 Rattata it one-shot with Tackle anyway, and
-- "only can kill like 15 wild pokemon until it has to heal" - and Take Down
-- where it's faster. Same returns as best_move.
local RECOIL = {EFFECT_RECOIL_HIT = 0.25}
M.RECOIL = RECOIL
function M.attack_move(mon, def, disabled)
    local bSlot, bId, bShare = M.best_move(mon, def, disabled)
    if not bSlot or (def.hp or 0) <= 0 then return bSlot, bId, bShare end
    local bAcc = (D.moves[bId] and D.moves[bId][5]) or 100
    local _, _, shareIn = M.best_move(def, mon)
    local hpIn = (shareIn or 0) * (mon.hp or 0)                -- (their best hit on us, in HP)
    local faster = (mon.spd or 0) > (def.spd or 0)
    local maxhp = (mon.maxhp and mon.maxhp > 0) and mon.maxhp or nil
    local cands, minT = {}, math.huge
    for slot, mvs in ipairs(mon.moves) do
        if mvs[1] ~= 0 and mvs[2] > 0 and mvs[1] ~= disabled then
            local mv = D.moves[mvs[1]]
            local d = M.expected(mon, def, mvs[1])
            if mv and d > 0 then
                local acc = math.max(0.01, (mv[5] or 100) / 100)
                local t = math.ceil(def.hp / (d / acc * M.MIN_ROLL))
                cands[#cands + 1] = {slot = slot, id = mvs[1], d = d, acc = acc, t = t, recoil = (RECOIL[mv[2]] or 0) * def.hp}
                if t < minT then minT = t end
            end
        end
    end
    local function cost_of(c)
        local expT = c.t / c.acc
        local hits = math.max(0, expT - (faster and 1 or 0))
        if c.recoil > 0 and c.recoil + hits * hpIn >= (mon.hp or 0) then return nil end   -- (it would knock itself out)
        local cost = expT * M.T_TURN
        if maxhp then cost = cost + (c.recoil + hits * hpIn) / maxhp / 0.7 * M.T_HEAL end
        return cost
    end
    local function choose(ok)
        local pick, pickCost
        for _, c in ipairs(cands) do
            if ok(c) then
                local cost = cost_of(c)
                if cost and (not pick or cost < pickCost - 1e-9 or (math.abs(cost - pickCost) <= 1e-9 and c.d > pick.d)) then
                    pick, pickCost = c, cost
                end
            end
        end
        return pick
    end
    local accMin = math.min(90, bAcc) / 100 - 1e-9
    local pick = choose(function(c) return c.t == minT and c.acc >= accMin end)
        or choose(function(c) return c.t == minT end)
        or choose(function(c) return c.recoil == 0 end)       -- (the fastest would knock us out with its recoil)
    if not pick then return bSlot, bId, bShare end
    return pick.slot, pick.id, pick.d / math.max(1, def.hp)
end

-- PP:
-- an attack (a move that does damage) with PP left?
local FIXED_DAMAGE = {EFFECT_LEVEL_DAMAGE = true, EFFECT_STATIC_DAMAGE = true, EFFECT_PSYWAVE = true, EFFECT_SUPER_FANG = true}
local function is_attack(mv) return mv and not NO_DAMAGE[mv[2]] and (mv[3] > 1 or FIXED_DAMAGE[mv[2]]) end
function M.has_attack_pp(mon)
    for _, mvs in ipairs(mon.moves or {}) do
        local mv = D.moves[mvs[1]]
        if mvs[2] > 0 and is_attack(mv) then return true end
    end
    return false
end
-- Knows an attack at all (PP or not): one that knows none can't be helped by
-- a Center - no PP trip for it.
function M.knows_attack(mon)
    for _, mvs in ipairs(mon.moves or {}) do
        if mvs[1] ~= 0 and is_attack(D.moves[mvs[1]]) then return true end
    end
    return false
end
-- Knows a sleep move, but has no PP left in any: the move's name, else nil.
function M.sleep_pp_out(mon)
    local known = nil
    for _, mvs in ipairs(mon.moves or {}) do
        local mv = D.moves[mvs[1]]
        if mv and mv[2] == "EFFECT_SLEEP" then
            if mvs[2] > 0 then return nil end
            known = known or mvs[1]
        end
    end
    return known and move_name(known) or nil
end
-- Its PP left as a share of its full PP (all its moves; PP Ups count:
-- each adds a fifth of the move's base PP). nil if it can't be read.
function M.pp_share(mon)
    local now, full = 0, 0
    for k, mvs in ipairs(mon.moves or {}) do
        local mv = D.moves[mvs[1]]
        if mv and mvs[1] ~= 0 then
            local raw = mon.ppRaw and mon.ppRaw[k]
            local ups = raw and (raw >> 6) or 0
            local base = mv[6] or 0
            full = full + base + (base // 5) * ups
            now = now + (raw and (raw & 0x3F) or mvs[2])
        end
    end
    if full <= 0 then return nil end
    return now / full
end

-- Its sleep move's PP left as a share (the best-stocked one it knows; PP
-- Ups count) - nil if it knows none.
function M.sleep_pp_share(mon)
    local best = nil
    for k, mvs in ipairs(mon.moves or {}) do
        local mv = D.moves[mvs[1]]
        if mv and mv[2] == "EFFECT_SLEEP" then
            local raw = mon.ppRaw and mon.ppRaw[k]
            local full = (mv[6] or 0) + ((mv[6] or 0) // 5) * (raw and (raw >> 6) or 0)
            local now = raw and (raw & 0x3F) or mvs[2]
            if full > 0 and (not best or now / full > best) then best = now / full end
        end
    end
    return best
end

-- Why the party needs a Center for PP: reason, and whether only a NEAR Center is worth it -
-- or nil. However far (stuck without): the lead has no attack left, nobody
-- has, or one that puts to sleep (the catcher) has no PP for it. Near only:
-- M.PP_LOW_COUNT or more at M.PP_LOW or less of their PP.
M.PP_LOW, M.PP_LOW_COUNT = 0.5, 2
-- The PP left in its attacks, all of them together.
function M.attack_pp_left(mon)
    local n = 0
    for _, mvs in ipairs(mon.moves or {}) do
        if mvs[1] ~= 0 and is_attack(D.moves[mvs[1]]) then n = n + (mvs[2] or 0) end
    end
    return n
end
-- The lead down to this many PP in its attacks (not out yet): a Center
-- nearby refills it.
M.PP_LEAD_FEW = 3
-- Training fights skipped as "not worth it" in a row before it fights anyway.
M.WORTHLESS_MAX = 8
local worthless = {fp = nil, n = 0, pp = false}
M._worthless = worthless       -- (for the tests)
-- Training fights in a row where the trainee couldn't win alone and no
-- teammate could come in. With every teammate at half its HP or less (or
-- out of attack PP), a Center: the lead in training never gets hurt, so the
-- lead's HP never called for one: a Togepi
-- (no attacks of its own) ran from everything for 5 1/2 hours, Feraligatr
-- at 12% and Zubat at 9%.
M.STRANDED_MAX = 3
M.FIT_HP = 0.5
-- Running is a gamble for one slower than the wild one (Gen 2: a faster
-- player always escapes, a slower one only by chance, and each failed try
-- is a free hit): at RISKY_RUN_HP of its HP or less, not for "not worth it".
M.RISKY_RUN_HP = 0.5
function M.run_risky(mon, enemy)
    if not (mon and enemy) or (mon.maxhp or 0) <= 0 then return false end
    return (mon.spd or 0) < (enemy.spd or 0) and mon.hp <= M.RISKY_RUN_HP * mon.maxhp
end
local stranded = {fp = nil, n = 0}
M._stranded = stranded         -- (for the tests)
-- A teammate behind the lead who could still come in and fight: alive, over
-- FIT_HP of its HP, with attack PP, not kept out of fights (M.no_partner).
function M.fit_teammate(mons)
    local seenLead = false
    for _, m in ipairs(mons) do
        if not m.egg and m.hp > 0 then
            if not seenLead then seenLead = true
            elseif not M.no_partner[m.fp or ""] and m.maxhp > 0 and m.hp > M.FIT_HP * m.maxhp and M.has_attack_pp(m) then
                return m
            end
        end
    end
    return nil
end
-- A teammate behind the lead a Center would make fit: not an egg, not kept
-- out of fights, knows an attack. None (the trainee alone, the others eggs
-- or the catcher at its sweet spot): a Center can't help - no trip, again
-- and again (review, 2026-11-15).
function M.could_partner(mons)
    local seenLead = false
    for _, m in ipairs(mons) do
        if not m.egg and m.hp > 0 and not seenLead then seenLead = true
        elseif seenLead and not m.egg and not M.no_partner[m.fp or ""] and M.knows_attack(m) then return true end
    end
    return false
end
function M.pp_trouble(hunting)
    local strandedMons = stranded.n >= M.STRANDED_MAX and M.party_mons() or nil
    if strandedMons and not M.could_partner(strandedMons) then stranded.n = 0; strandedMons = nil end
    if strandedMons and not M.fit_teammate(strandedMons) then
        stranded.n = 0
        return "nobody is fit to come in for the one in training any more - the teammates are worn down", false
    end
    -- (the trainee couldn't win alone for lack of PP, fight after fight:
    -- a Center now - its full PP gets the spot's EXP again)
    if worthless.n >= M.WORTHLESS_MAX and worthless.pp then
        worthless.n, worthless.pp = 0, false
        return "the one in training can't win alone any more for lack of PP", false
    end
    local mons = M.party_mons()
    local anyAttack, alive, lowOnes = false, 0, {}
    local leadFew = nil
    for _, m in ipairs(mons) do
        if not m.egg and m.hp > 0 then
            if alive == 0 and M.knows_attack(m) and not M.has_attack_pp(m) then
                return string.format("%s, out in front, has no PP left in its attacks", name_of(m.species)), false
            end
            if alive == 0 and M.knows_attack(m) and M.attack_pp_left(m) <= M.PP_LEAD_FEW then leadFew = m end
            alive = alive + 1
            if M.has_attack_pp(m) then anyAttack = true end
            local sm = M.sleep_pp_out(m)
            if sm then return string.format("%s has no PP left for %s", name_of(m.species), sm), false end
        end
        local share = not m.egg and M.pp_share(m)
        if share and share <= M.PP_LOW then lowOnes[#lowOnes + 1] = string.format("%s %d%%", name_of(m.species), math.floor(share * 100 + 0.5)) end
    end
    if alive > 0 and not anyAttack then return "nobody in the party has PP left in an attack", false end
    if #lowOnes >= M.PP_LOW_COUNT then
        return string.format("%d are at half their PP or less (%s)", #lowOnes, table.concat(lowOnes, ", ")), true
    end
    if leadFew then
        return string.format("%s, out in front, is down to its last few PP in its attacks", name_of(leadFew.species)), true
    end
    for _, m in ipairs(mons) do
        local ss = not m.egg and m.hp > 0 and M.sleep_pp_share(m)
        if ss and ss < (hunting and 1 or M.PP_LOW) then
            return string.format("%s's sleep move is down to %d%% of its PP", name_of(m.species), math.floor(ss * 100 + 0.5)), true
        end
    end
    return nil
end

-- ------------------------------------------------------------ stat moves
-- Leer before Scratch: a stat move is worth a turn when the fight gets
-- shorter for it. The battle stats already hold the stages so far; one
-- more stage scales them by the game's table (StatLevelMultipliers: -1 66%,
-- +1 150%...). Turns are counted at the AVERAGE damage roll (~92.5% of the
-- top one), and only while we'd outlast the extra turn.
local STAGE = {[1] = 0.25, [2] = 0.28, [3] = 0.33, [4] = 0.40, [5] = 0.50, [6] = 0.66, [7] = 1, [8] = 1.5, [9] = 2,
    [10] = 2.5, [11] = 3, [12] = 3.5, [13] = 4}
-- effect -> {whose ("enemy"/"self"), stat field, stage index (1 atk 2 def 4 sat 5 sdf), change}
local SETUP = {
    EFFECT_DEFENSE_DOWN = {"enemy", "def", 2, -1},       -- Leer, Tail Whip
    EFFECT_DEFENSE_DOWN_2 = {"enemy", "def", 2, -2},     -- Screech
    EFFECT_SP_DEF_DOWN_2 = {"enemy", "sdf", 5, -2},      -- (Fake Tears isn't in Gen 2; kept for completeness)
    EFFECT_ATTACK_UP = {"self", "atk", 1, 1},            -- Meditate, Sharpen
    EFFECT_ATTACK_UP_2 = {"self", "atk", 1, 2},          -- Swords Dance
    EFFECT_SP_ATK_UP = {"self", "sat", 4, 1},            -- Growth
    -- (trainer battles only - the fifth field: a wild fight is EXP, quickly)
    EFFECT_CURSE = {"self", "atk", 1, 1, true},          -- Curse (not a Ghost's): Attack +1 (and Defense +1)
    EFFECT_BELLY_DRUM = {"self", "atk", 1, 12, true},    -- Belly Drum: Attack to the top, for half its HP
}
M.AVG_ROLL = 0.925

-- Turns for mon to knock enemy out with its best move (at the average roll).
function M.turns_to_ko(mon, enemy, disabled)
    local slot, id = M.best_move(mon, enemy, disabled)
    if not id then return math.huge end
    local dmg = M.expected(mon, enemy, id) * M.AVG_ROLL
    if dmg <= 0 then return math.huge end
    return math.ceil(enemy.hp / dmg)
end

-- A stat move to use now, or nil: {slot, id, turns = with, without}.
-- levels: {mine = {7 bytes}, theirs = {7 bytes}} (stat stages, 7 neutral).
function M.setup_move(mon, enemy, disabled, levels, trainer)
    local without = M.turns_to_ko(mon, enemy, disabled)
    if without <= 2 or without == math.huge then return nil end      -- (it's over soon anyway)
    local _, _, dmgIn = M.best_move(enemy, mon)                       -- (their best hit on us: share of our HP)
    local best = nil
    for slot, mvs in ipairs(mon.moves) do
        local mv = D.moves[mvs[1]]
        local s = mv and SETUP[mv[2]]
        if s and s[5] and not trainer then s = nil end
        if s and mv[2] == "EFFECT_CURSE" and (mon.t1 == M.GHOST or mon.t2 == M.GHOST) then s = nil end   -- (a Ghost's Curse costs half its HP)
        local dIn = dmgIn
        if s and mv[2] == "EFFECT_BELLY_DRUM" then
            local after = (mon.hp or 0) - math.floor((mon.maxhp or 0) / 2)
            if after <= 0 then s = nil else dIn = dmgIn * mon.hp / after end
        end
        if s and mvs[2] > 0 and mvs[1] ~= disabled then
            local who, field, idx, change = s[1], s[2], s[3], s[4]
            local stages = levels and (who == "enemy" and levels.theirs or levels.mine) or nil
            local cur = stages and stages[idx] or 7
            if not STAGE[cur] then cur = 7 end      -- (a misread: take it as neutral)
            local new = math.max(1, math.min(13, cur + change))
            if new ~= cur then
                local function scaled(m)
                    local c = {}
                    for k, v in pairs(m) do c[k] = v end
                    c[field] = math.floor(m[field] * STAGE[new] / STAGE[cur])
                    return c
                end
                local me2, en2 = mon, enemy
                if who == "enemy" then en2 = scaled(enemy) else me2 = scaled(mon) end
                local after = M.turns_to_ko(me2, en2, disabled)
                local acc = mv[5] / 100
                local with = 1 / math.max(0.3, acc) + after             -- (a miss costs another turn)
                -- worth it: a turn shorter at least, and we last that long
                if with <= without - 1 and dIn * math.ceil(with) < 1 and (not best or with < best.turns) then
                    best = {slot = slot, id = mvs[1], turns = with, without = without}
                end
            end
        end
    end
    return best
end

-- ------------------------------------------------------------ moves by role
local function find_move(mon, disabled, test)
    for slot, mvs in ipairs(mon.moves or {}) do
        local mv = D.moves[mvs[1]]
        if mv and mvs[2] > 0 and mvs[1] ~= disabled and test(mv) then return slot, mvs[1], mv end
    end
end
-- Asleep: Sleep Talk (a random other move of its own), else Snore - any
-- battle. slot, id or nil.
function M.asleep_move(mon, disabled)
    if (mon.status or 0) & 7 == 0 then return nil end
    local slot, id = find_move(mon, disabled, function(mv) return mv[2] == "EFFECT_SLEEP_TALK" end)
    if slot then return slot, id end
    return find_move(mon, disabled, function(mv) return mv[2] == "EFFECT_SNORE" end)
end
-- A healing move to use now (trainer battles): {slot, id, gives, hit} or
-- nil, and why not. Rest at M.REST_AT of its HP or less, when a full one
-- outlasts three of their hits (two asleep, one more); the others (Recover,
-- Softboiled, Milk Drink: half its HP; Moonlight, Morning Sun, Synthesis:
-- a quarter, to be safe) at M.HEAL_MOVE_AT or less, when they give back
-- more than a hit takes. Not when it finishes them first anyway.
M.REST_AT, M.HEAL_MOVE_AT = 0.4, 0.5
function M.heal_move(me, enemy, disabled)
    if me.maxhp <= 0 or me.hp <= 0 or (me.status or 0) & 7 ~= 0 then return nil, "asleep or down" end
    local _, _, shareIn = M.best_move(enemy, me)
    local hit = shareIn * me.hp
    if M.turns_to_ko(me, enemy, disabled) <= 1 and (me.spd or 0) > (enemy.spd or 0) then return nil, "we finish it first" end
    if (enemy.spd or 0) > (me.spd or 0) and hit >= me.hp then return nil, "it would knock us out first" end
    local slot, id, mv = find_move(me, disabled, function(m)
        return m[2] == "EFFECT_HEAL" or m[2] == "EFFECT_MOONLIGHT" or m[2] == "EFFECT_MORNING_SUN" or m[2] == "EFFECT_SYNTHESIS"
    end)
    if not slot then return nil, "no healing move" end
    if mv[1] == "REST" then
        if me.hp > M.REST_AT * me.maxhp then return nil, "not low enough for Rest" end
        if 3 * hit >= me.maxhp then return nil, "it hits too hard to sleep through" end
        return {slot = slot, id = id, gives = me.maxhp - me.hp, hit = hit}
    end
    if me.hp > M.HEAL_MOVE_AT * me.maxhp then return nil, "not low" end
    local gives = math.min(me.maxhp - me.hp, math.floor(me.maxhp / (mv[2] == "EFFECT_HEAL" and 2 or 4)))
    if gives <= hit * 1.2 or hit >= me.maxhp / 2 then return nil, "it gives back less than their hits take" end
    return {slot = slot, id = id, gives = gives, hit = hit}
end
-- Put to sleep or paralyse an enemy that would win (trainer battles; once
-- an enemy): slot, id, why - or nil. Would win: knocks us out in fewer
-- turns than we need, or as many and it moves first. Paralysis only on a
-- faster one (Thunder Wave never on a Ground type); we must outlast the turn.
function M.status_play(me, enemy, disabled)
    if (enemy.status or 0) ~= 0 then return nil end
    local ours, theirs = M.turns_to_ko(me, enemy, disabled), M.turns_to_ko(enemy, me)
    local faster = (enemy.spd or 0) >= (me.spd or 0)
    if not (theirs < ours or (theirs == ours and faster)) then return nil end
    if theirs <= 1 then return nil end            -- (it knocks us out before it matters)
    local best, bestSlot, bestId = -1, nil, nil
    for slot, mvs in ipairs(me.moves or {}) do
        local mv = D.moves[mvs[1]]
        if mv and mvs[2] > 0 and mvs[1] ~= disabled and mv[2] == "EFFECT_SLEEP" and mv[5] > best then best, bestSlot, bestId = mv[5], slot, mvs[1] end
    end
    if bestSlot then return bestSlot, bestId, "sleep" end
    if not faster then return nil end
    for slot, mvs in ipairs(me.moves or {}) do
        local mv = D.moves[mvs[1]]
        if mv and mvs[2] > 0 and mvs[1] ~= disabled and mv[2] == "EFFECT_PARALYZE" and M.effectiveness(mv[4], enemy.t1, enemy.t2) > 0 then
            return slot, mvs[1], "paralysis"
        end
    end
    return nil
end

-- How mon fares against enemy: what it deals per turn as a share of the
-- enemy's HP (capped at 1) minus what it takes as a share of its own,
-- plus a bit for striking first when it can knock them out.
function M.matchup(mon, enemy)
    local _, _, off = M.best_move(mon, enemy)
    local _, _, dmgIn = M.best_move(enemy, mon)
    local score = math.min(off, 1) - math.min(dmgIn, 1)
    if off >= 1 and (mon.spd or 0) > (enemy.spd or 0) then score = score + 0.5 end
    return score, off, dmgIn
end

-- Which party member to send out: the best matchup of those who can
-- fight (hp > 0, not an egg), except `exclude`. Returns index (0-based), score.
function M.pick(party, enemy, exclude)
    for pass = 1, 2 do
        local bestI, best
        for i, mon in ipairs(party) do
            if mon.hp > 0 and not mon.egg and (i - 1) ~= exclude and (pass == 2 or not M.no_fight[mon.fp or ""]) then
                local s = M.matchup(mon, enemy)
                if not best or s > best then bestI, best = i - 1, s end
            end
        end
        if bestI then return bestI, best end
    end
    return nil
end

-- Switch out now? (Switching costs a free hit, so only for a clear gain:
-- the active one can't knock them out this turn, the other one is a good
-- deal better, and takes the incoming hit comfortably.)
function M.should_switch(party, active, activeIndex, enemy)
    local cur, curOff = M.matchup(active, enemy)
    if curOff >= 1 then return nil end
    local i, s = M.pick(party, enemy, activeIndex)
    if not i then return nil end
    local _, _, dmgIn = M.matchup(party[i + 1], enemy)
    if s - cur > 0.5 and dmgIn < 0.5 then return i, s, cur end
    return nil
end

-- ------------------------------------------------------------ wild battles
-- The old Kill mode's rules, for fighting wild ones:
--   * "risky": it knows a move, with PP left, that's super effective against
--     ours (Vine Whip against Totodile) - fixed-damage moves (Seismic Toss,
--     SonicBoom, Super Fang, Psywave) don't count, type doesn't change them;
--   * nothing we have can hurt it;
--   * ours at 25% HP or less, or out of PP for every damaging move.
-- Any of those: run. Checked when it appears and again every turn.
M.WILD_LOW_HP = 0.25
local FIXED = {EFFECT_LEVEL_DAMAGE = true, EFFECT_STATIC_DAMAGE = true, EFFECT_SUPER_FANG = true, EFFECT_PSYWAVE = true}

-- The enemy's first move (PP left) that's super effective against mon and
-- really hurts (a hit expected to take M.THREAT_SHARE of its HP or more),
-- or nil.
M.THREAT_SHARE = 0.25
function M.threat(enemy, mon)
    for _, mvs in ipairs(enemy.moves) do
        local mv = D.moves[mvs[1]]
        if mv and mvs[2] > 0 and mv[3] > 1 and not FIXED[mv[2]] and M.effectiveness(mv[4], mon.t1, mon.t2) > 1 then
            local hp = math.max(1, mon.hp or 1)
            if not (enemy.atk and enemy.level) or M.expected(enemy, mon, mvs[1]) >= M.THREAT_SHARE * hp then return mvs[1] end
        end
    end
    return nil
end

-- Moves that poison, put to sleep or paralyze (a sure one or a chance on
-- a hit). Burn isn't here - rare enough to risk.
local STATUS_EFFECTS = {EFFECT_POISON = "poison", EFFECT_TOXIC = "poison", EFFECT_POISON_HIT = "poison",
    EFFECT_POISON_MULTI_HIT = "poison", EFFECT_SLEEP = "put to sleep", EFFECT_PARALYZE = "paralyze",
    EFFECT_PARALYZE_HIT = "paralyze", EFFECT_THUNDER = "paralyze", EFFECT_TRI_ATTACK = "paralyze"}
-- The enemy's move that could do that (PP left): id, what - or nil.
function M.status_move(enemy)
    for _, mvs in ipairs(enemy.moves or {}) do
        local mv = D.moves[mvs[1]]
        if mv and mvs[2] > 0 and STATUS_EFFECTS[mv[2]] then return mvs[1], STATUS_EFFECTS[mv[2]] end
    end
    return nil
end
-- Does mon knock it out before it moves: faster, and its best move does
-- it even at the lowest roll (no critical hit), with 90%+ accuracy?
function M.one_shot(mon, enemy, disabled)
    if (mon.spd or 0) <= (enemy.spd or 0) then return false end
    local _, id = M.best_move(mon, enemy, disabled)
    local mv = id and D.moves[id]
    if not mv or mv[5] < 90 then return false end
    local dmg = M.expected(mon, enemy, id) / (mv[5] / 100) * 0.85
    return dmg >= enemy.hp
end
-- Can the one out win this wild one alone, safely? It fights it
-- (wild_verdict) and knocks it out before losing M.SOLO_MAX_TAKEN of its HP
-- (the enemy's best hit, expected, once per turn it gets). Alone, it gets
-- all the EXP - switch-training halves it, and the switch gives a free hit.
M.SOLO_MAX_TAKEN = 0.5
M.SOLO_MIN_HIT = 0.25
M.T_FIND, M.T_TURN, M.T_END, M.T_SWITCH, M.T_HEAL = 6, 5, 4, 7, 40
M.RUN_SECS = 4          -- running from a wild one (the "worth it" check)
M.MIN_ROLL = 217 / 255
function M.solo_ok(mon, enemy, disabled, partner)
    if not M.wild_verdict(mon, enemy, disabled) then return false end
    local turns = M.turns_to_ko(mon, enemy, disabled)
    if turns == math.huge then return false end
    local slot, id = M.best_move(mon, enemy, disabled)
    local mv = id and D.moves[id]
    if not mv then return false end
    local full = (enemy.maxhp and enemy.maxhp > 0) and enemy.maxhp or enemy.hp
    local minHit = M.expected(mon, enemy, id) / math.max(0.01, mv[5] / 100) * M.MIN_ROLL
    if minHit < M.SOLO_MIN_HIT * full and minHit < enemy.hp then return false, turns, "weak" end
    if mon.moves[slot] and mon.moves[slot][2] < turns then return false, turns, "pp" end
    local _, _, shareIn = M.best_move(enemy, mon)
    local hits = turns - (((mon.spd or 0) > (enemy.spd or 0)) and 1 or 0)
    local taken = (shareIn or 0) * hits
    if taken >= M.SOLO_MAX_TAKEN then return false, turns, "hurt" end
    -- (EXP per second: alone, all of it; switch-training, half)
    local ofMax = (mon.maxhp and mon.maxhp > 0) and taken * mon.hp / mon.maxhp or taken
    local alone = M.T_FIND + turns * M.T_TURN + M.T_END + ofMax / 0.7 * M.T_HEAL
    local pTurns = partner and M.turns_to_ko(partner, enemy) or 1
    if pTurns == math.huge then return true, turns end
    local shared = M.T_FIND + M.T_SWITCH + pTurns * M.T_TURN + M.T_END
    if alone >= 2 * shared then return false, turns, "slow" end
    return true, turns
end

-- Fight this wild one? true, or false and why (for the log), and the kind
-- ("status": it could poison / sleep / paralyze - run even when training).
function M.wild_verdict(mon, enemy, disabled)
    if mon.maxhp > 0 and mon.hp <= M.WILD_LOW_HP * mon.maxhp then
        return false, string.format("%s is at %d%% HP", name_of(mon.species), math.floor(100 * mon.hp / mon.maxhp))
    end
    local t = M.threat(enemy, mon)
    if t then
        return false, string.format("it knows %s, super effective against %s", move_name(t), name_of(mon.species))
    end
    local sid, what = M.status_move(enemy)
    if sid and not M.one_shot(mon, enemy, disabled) then
        return false, string.format("it can %s us (%s) and %s can't knock it out first", what, move_name(sid), name_of(mon.species)), "status"
    end
    local slot, _, share = M.best_move(mon, enemy, disabled)
    if not slot or share <= 0 then
        if not M.has_attack_pp(mon) then return false, string.format("%s has no PP left in its attacks", name_of(mon.species)) end
        return false, string.format("nothing %s has hurts it", name_of(mon.species))
    end
    return true
end

-- ------------------------------------------------------------ healing in battle
-- The one fighting is critically low (HEAL_HP of its HP or less - a
-- setting) in a battle we can't run from (a trainer) or don't want to (a
-- shiny being caught): a potion from the Pack instead of a move, when
--   * the enemy's next hit could knock it out (its best move, expected,
--     takes half of what's left or more) - not when it barely scratches;
--   * we can't end it first (one hit from us does it, and we're faster);
--   * the potion gives back more than that hit takes (else it's a turn
--     lost for nothing, again and again);
--   * at most MAX_HEALS a battle, and not again after the Pack didn't work.
-- The potion: the smallest that fills it up, else the biggest there is;
-- never ENERGYPOWDER / ENERGY ROOT (friendship); a FULL RESTORE only when
-- it's all there is. (Wild battles that aren't a catch: we run at 25%.)
M.HEAL_HP = 0.25
M.MAX_HEALS = 3
-- spare(mon) -> true: this one may faint rather than get a potion.
M.spare = nil
local BITTER = {ENERGYPOWDER = true, ENERGY_ROOT = true}

-- The potion for `missing` HP from bag {[id] = count}: id, HP it gives.
function M.potion(missing, bag)
    local fill, big, restore = nil, nil, nil
    for _, h in ipairs(D.heals or {}) do
        local id, amount = h[1], h[2]
        local n = D.items[id]
        if (bag[id] or 0) > 0 and not BITTER[n] then
            if n == "FULL_RESTORE" then restore = {id, amount}
            else
                if amount >= missing and (not fill or amount < fill[2]) then fill = {id, amount} end
                if not big or amount > big[2] then big = {id, amount} end
            end
        end
    end
    local pick = fill or big or restore
    if pick then return pick[1], math.min(pick[2], missing) end
    return nil
end

-- Heal now? {id = item, gives = HP} or nil, and why not (for tests/log).
function M.heal_action(me, enemy, bag, st, disabled)
    st = st or {}
    if M.HEAL_HP <= 0 or me.maxhp <= 0 or me.hp <= 0 or me.hp > M.HEAL_HP * me.maxhp then return nil, "not low" end
    if (st.heals or 0) >= M.MAX_HEALS or (st.healFails or 0) >= 2 then return nil, "no more heals this battle" end
    if M.spare and M.spare(me) then return nil, "it can be spared - a Pokemon Center is near" end
    local _, _, shareIn = M.best_move(enemy, me)
    local hit = shareIn * me.hp                      -- (their best hit, expected, in HP)
    if hit < 0.5 * me.hp then return nil, "its hits barely hurt" end
    -- (not while catching: a catch never knocks it out - the catcher at
    -- 3 HP that "finishes it first" took the hit and fainted; the action
    -- tests, 2026-12-14)
    if not st.catching and M.turns_to_ko(me, enemy, disabled) <= 1 and (me.spd or 0) > (enemy.spd or 0) then return nil, "we finish it first" end
    local id, gives = M.potion(me.maxhp - me.hp, bag)
    if not id then return nil, "no potions" end
    if gives <= hit then return nil, "the potion gives back less than one hit takes" end
    return {id = id, gives = gives, hit = hit}
end

-- ------------------------------------------------------------ catching
-- A shiny to catch. Each turn, M.catch_action:
--   1. not asleep (or frozen), and ours has a sleep move with PP: use it;
--   2. above CATCH_HP of its HP: weaken - only with a move whose WORST case
--      (top damage roll, a critical hit, every hit of a multi-hit move)
--      can't knock it out, and that can't poison, burn, confuse or trap it
--      (damage after the turn) or lock ours in; at most 15 weakening turns,
--      and 3 in a row that don't take it lower end it;
--   3. else the best ball there is (never a Master Ball): Ultra 2x, Great
--      1.5x, Poke 1x (x lower HP), Level Ball by levels.
-- The live bot's auto-catch (autocrystal/modules/wild.lua) is the model:
-- its 40% target, its stall limits, its ball choice and Pack driving.
M.CATCH_HP = 0.40
-- A rare one (5% or less at its best spot anywhere - battle_data's rarity):
-- never weakened with a move a critical hit could knock it out with - the
-- balls go at it asleep, whatever its HP.
M.RARE_PCT = 5
-- Nobody can weaken it any more without risking a critical hit, and it's
-- down to this share of its HP or less: balls, not the risk.
M.BALLS_AT = 0.65
-- What to do when no move of anyone's is crit-safe: "rare" (balls - a 1-5%
-- one), "low" (balls - at M.BALLS_AT or less), else "risky" (a move only a
-- crit could knock it out with).
-- canSleep: it's asleep, or someone still has PP for a sleep move. Without: a common one is weakened the regular way, risking
-- a crit, down to CATCH_HP - a rare one (Phanpy, Dunsparce, Teddiursa)
-- never.
function M.no_safe_choice(enemy, canSleep)
    if M.is_rare(enemy.species) then return "rare" end
    if canSleep ~= false then
        if enemy.maxhp and enemy.maxhp > 0 and enemy.hp <= M.BALLS_AT * enemy.maxhp then return "low" end
        return "asleep"
    end
    return "risky"
end
-- (switching in the one with the sleep move, or the weakener, as often as
-- it takes - a cap only against a loop)
M.SWITCH_CAP = 40
function M.is_rare(sp)
    local r = D.rarity and D.rarity[sp]
    return r ~= nil and r[1] <= M.RARE_PCT
end
local SAFE_WEAKEN = {EFFECT_NORMAL_HIT = true, EFFECT_FLINCH_HIT = true, EFFECT_STOMP = true, EFFECT_PRIORITY_HIT = true,
    EFFECT_ALWAYS_HIT = true, EFFECT_PARALYZE_HIT = true, EFFECT_THUNDER = true, EFFECT_FREEZE_HIT = true,
    EFFECT_ATTACK_DOWN_HIT = true, EFFECT_DEFENSE_DOWN_HIT = true, EFFECT_SPEED_DOWN_HIT = true, EFFECT_SP_ATK_DOWN_HIT = true,
    EFFECT_SP_DEF_DOWN_HIT = true, EFFECT_ACCURACY_DOWN_HIT = true, EFFECT_EVASION_DOWN_HIT = true, EFFECT_RECOIL_HIT = true,
    EFFECT_LEECH_HIT = true, EFFECT_TWISTER = true, EFFECT_FALSE_SWIPE = true, EFFECT_MULTI_HIT = true, EFFECT_DOUBLE_HIT = true,
    EFFECT_TRIPLE_KICK = true, EFFECT_LEVEL_DAMAGE = true, EFFECT_STATIC_DAMAGE = true, EFFECT_SUPER_FANG = true,
    EFFECT_PAY_DAY = true, EFFECT_JUMP_KICK = true, EFFECT_GUST = true, EFFECT_EARTHQUAKE = true}
local MAX_HITS = {EFFECT_MULTI_HIT = 5, EFFECT_DOUBLE_HIT = 2, EFFECT_POISON_MULTI_HIT = 2, EFFECT_TRIPLE_KICK = 6}
-- (Park: x1.5 like the Great Ball - ParkBallMultiplier is GreatBallMultiplier;
-- only ever "in the bag" in the contest, M.contest_bag)
local BALLS = {[2] = 2, [4] = 1.5, [5] = 1, [PARK_BALL] = 1.5}  -- Ultra, Great, Poke, Park: x the HP factor
local LEVEL_BALL, LURE_BALL, MASTER_BALL = 159, 160, 1

-- The most a move could do to def in one turn: top roll, a critical hit
-- (Gen 2: x2), every hit, +25%. For fixed damage, exactly that. noCrit:
-- without the critical hit (the risk taken when nobody can do it safely).
function M.max_damage(att, def, moveId, noCrit)
    local mv = D.moves[moveId]
    if not mv then return 0 end
    local eff, power, typ = mv[2], mv[3], mv[4]
    if NO_DAMAGE[eff] then return 1e9 end
    local m = M.effectiveness(typ, def.t1, def.t2)
    if m == 0 then return 0 end
    if eff == "EFFECT_LEVEL_DAMAGE" then return att.level end
    if eff == "EFFECT_PSYWAVE" then return math.floor(att.level * 1.5) end
    if eff == "EFFECT_STATIC_DAMAGE" then return power end
    if eff == "EFFECT_SUPER_FANG" then return math.max(1, math.floor(def.hp / 2)) end
    if eff == "EFFECT_FALSE_SWIPE" then return 0 end      -- (always leaves it 1 HP: never knocks it out)
    -- (the worst case: Magnitude 10, Hidden Power's top - 150; Return and
    -- Frustration exactly, when the friendship is known)
    local known = att.happiness and (eff == "EFFECT_RETURN" or eff == "EFFECT_FRUSTRATION")
    power = known and varies_power(att, eff) or (VARIES[eff] and 150 or power)
    if power <= 1 then return 0 end
    local special = typ >= 20
    local a = special and att.sat or att.atk
    local d = special and def.sdf or def.def
    if not a or not d or d == 0 then return 1e9 end
    -- The game's order (BattleCommand_DamageCalc, then _Stab): the base /
    -- 50, a held type item's +10%, a critical hit x2, +2, STAB x1.5, the
    -- type, a badge's +1/8 for its type (ours only); the random roll can
    -- only lower it. Worst case: the critical hit, the item's boost if it
    -- holds anything at all, the badge's if we have it (or don't know).
    local dmg = math.floor(math.floor(math.floor(2 * att.level / 5 + 2) * power * a / d) / 50)
    if att.item and att.item ~= 0 then dmg = math.floor(dmg * 110 / 100) end
    dmg = dmg * (noCrit and 1 or 2) + 2
    if typ == att.t1 or typ == att.t2 then dmg = dmg * 1.5 end
    dmg = dmg * m
    if M.badgeTypes == nil or M.badgeTypes[typ] then dmg = dmg * 1.125 end
    return dmg * (MAX_HITS[eff] or 1)
end

-- The types our badges boost (BadgeTypeBoosts, in wJohtoBadges /
-- wKantoBadges bit order); set from RAM at each battle's start. nil = not
-- known: every type counts as boosted.
local JOHTO_BOOSTS = {2, 7, 0, 8, 9, 1, 25, 26}      -- Flying Bug Normal Ghost Steel Fighting Ice Dragon
local KANTO_BOOSTS = {5, 21, 23, 22, 3, 24, 20, 4}   -- Rock Water Electric Grass Poison Psychic Fire Ground
M.badgeTypes = nil
function M.badge_types(johto, kanto)
    local t = {}
    for i = 0, 7 do
        if (johto >> i) & 1 == 1 then t[JOHTO_BOOSTS[i + 1]] = true end
        if (kanto >> i) & 1 == 1 then t[KANTO_BOOSTS[i + 1]] = true end
    end
    return t
end

-- The weakening move: the most expected damage among moves that can't
-- knock it out (and are safe in kind). slot, id - or nil. riskCrit: only
-- a critical hit could knock it out (nobody can do it safely).
function M.weaken_move(mon, def, disabled, riskCrit)
    local best, bestSlot, bestId = 0, nil, nil
    for slot, mvs in ipairs(mon.moves) do
        local mv = D.moves[mvs[1]]
        if mv and mvs[2] > 0 and mvs[1] ~= disabled and SAFE_WEAKEN[mv[2]] and M.max_damage(mon, def, mvs[1], riskCrit) < def.hp then
            local e = M.expected(mon, def, mvs[1])
            if mv[2] == "EFFECT_FALSE_SWIPE" then e = math.min(M.expected(mon, {hp = 1e9, def = def.def, sdf = def.sdf, t1 = def.t1, t2 = def.t2}, mvs[1]), def.hp - 1) end
            if e > best then best, bestSlot, bestId = e, slot, mvs[1] end
        end
    end
    return bestSlot, bestId
end

-- A sleep move ours has with PP: slot, id - the most accurate.
function M.sleep_move(mon, disabled)
    local best, bestSlot, bestId = -1, nil, nil
    for slot, mvs in ipairs(mon.moves) do
        local mv = D.moves[mvs[1]]
        if mv and mv[2] == "EFFECT_SLEEP" and mvs[2] > 0 and mvs[1] ~= disabled and mv[5] > best then
            best, bestSlot, bestId = mv[5], slot, mvs[1]
        end
    end
    return bestSlot, bestId
end

-- Catch rates by species (modules/data/catch_rates.lua - the disassembly's
-- base stats; tools/build_catch_rates.py). nil: 255, as an easy one.
local okCR, CATCH = pcall(require, "data.catch_rates")
if not okCR then CATCH = {} end
M.CATCH_RATE = CATCH
-- A ball's chance to catch it now, the game's way (engine/items/
-- item_effects.asm PokeBallEffect): the catch rate times the ball's
-- multiplier (255 at most), times (3 max HP - 2 HP) / (3 max HP), +10
-- asleep or frozen (255 at most); caught when a random byte is under it.
function M.catch_odds(enemy, mult)
    -- (the wild one's own species - wTempWildMonSpecies: a Ditto that used
    -- Transform reads as what it copied, but the game catches it at its own
    -- rate - the replay test, 2026-11-15: a Ditto as a Zubat got Poke Balls
    -- at "255")
    local sp = enemy.species
    if State and State.read8 then
        local okW, tw = pcall(State.read8, 0xD22E)
        if okW and tw and tw > 0 and tw <= 251 then sp = tw end
    end
    local rate = CATCH[sp] or 255
    local a = math.min(255, math.floor(rate * (mult or 1)))
    local m3 = 3 * math.max(1, enemy.maxhp or 1)
    local b = math.max(1, math.floor((m3 - 2 * math.min(enemy.hp or 0, enemy.maxhp or 0)) * a / m3))
    local st = enemy.status or 0
    if st & 0x07 ~= 0 or st & 0x20 ~= 0 then b = b + 10 end
    b = math.min(255, b)
    return b >= 255 and 1 or (b + 1) / 256
end
-- The balls a shiny of this species can need: Poke Balls that catch a
-- sleeping, full-HP one all but M.RESERVE_RISK of the time. Its own rate (no
-- wTempWildMonSpecies here: no battle).
M.RESERVE_RISK = 1e-3
function M.balls_for(species, risk)
    local rate = CATCH[species] or 255
    local a = math.min(255, rate)
    local b = math.min(255, math.max(1, a // 3) + 10)
    if b >= 255 then return 1 end
    local p = (b + 1) / 256
    return math.ceil(math.log(risk or M.RESERVE_RISK) / math.log(1 - p))
end
-- A dearer ball only where it saves at least this many throws on average
-- over the cheapest that does nearly as well.
M.BALL_SAVE = 1.0
-- Asleep and this easy already (average throws with the ball it'd throw):
-- balls at once, no weakening first.
M.THROW_NOW = 2.0
-- Weakening before the balls: off. Asleep: balls at
-- once, whatever the odds - Gen 2's +10 for sleep makes weakening worth only
-- a ball or two even for a legendary. true: the old way (weaken first unless
-- M.THROW_NOW throws or fewer).
M.WEAKEN_FIRST = false
-- The ball to throw ({[id] = count}): the cheapest one whose average
-- throws to a catch are within M.BALL_SAVE of the best one's - id or nil.
-- Never a Master Ball.
function M.best_ball(bag, me, enemy)
    local mult = {}
    for id, x in pairs(BALLS) do mult[id] = x end
    mult[LEVEL_BALL] = (enemy.level >= me.level and 1) or (enemy.level >= me.level // 2 and 2) or (enemy.level >= me.level // 4 and 4) or 8
    -- (a fishing battle - wBattleType D230 = BATTLETYPE_FISH, 4: the Lure
    -- Ball's x3, as the game's LureBallMultiplier; 2026-11-14, fishing)
    local okT, btype = pcall(function() return State and State.read8(0xD230) end)
    mult[LURE_BALL] = (okT and btype == 4) and 3 or 1
    local cands, bestThrows = {}, nil
    for id, x in pairs(mult) do
        if (bag[id] or 0) > 0 and id ~= MASTER_BALL then
            local throws = 1 / math.max(0.001, M.catch_odds(enemy, x))
            local price = (D.prices and D.prices[id] and D.prices[id][1]) or 0
            cands[#cands + 1] = {id = id, throws = throws, price = price}
            if not bestThrows or throws < bestThrows then bestThrows = throws end
        end
    end
    local pick = nil
    for _, c in ipairs(cands) do
        -- (the best one always qualifies - whatever M.BALL_SAVE is)
        if c.throws - bestThrows <= 1e-9 or c.throws - bestThrows < M.BALL_SAVE - 1e-9 then
            if not pick or c.price < pick.price or (c.price == pick.price and c.throws < pick.throws) then pick = c end
        end
    end
    return pick and pick.id or nil
end

-- This turn: {kind = "sleep" | "weaken", slot, id} or {kind = "ball", id}
-- (id nil: no balls left). st: the catch's state across turns.
function M.catch_action(me, enemy, bag, st, disabled)
    st = st or {}
    if (me.status or 0) & 0x07 ~= 0 or (me.status or 0) & 0x20 ~= 0 then
        if enemy.hp > M.CATCH_HP * enemy.maxhp and (st.waitTurns or 0) < 10 then
            st.waitTurns = (st.waitTurns or 0) + 1
            local slot = M.weaken_move(me, enemy, disabled)
            if not slot then
                for i, mvs in ipairs(me.moves) do if mvs[1] ~= 0 and mvs[2] > 0 and mvs[1] ~= disabled then slot = slot or i end end
            end
            if slot then return {kind = "wait", slot = slot, oursAsleep = true} end
        end
        return {kind = "ball", id = M.best_ball(bag, me, enemy), oursAsleep = true}
    end
    local asleep = (enemy.status or 0) & 0x07 ~= 0 or (enemy.status or 0) & 0x20 ~= 0
    if not asleep then
        local slot, id = M.sleep_move(me, disabled)
        if slot then
            st.sleepTries = (st.sleepTries or 0) + 1
            return {kind = "sleep", slot = slot, id = id}
        end
    end
    if asleep and enemy.hp > M.CATCH_HP * enemy.maxhp then
        local id = M.best_ball(bag, me, enemy)
        local mult = id and (BALLS[id] or 1) or nil
        if id and mult and (not M.WEAKEN_FIRST or 1 / math.max(0.001, M.catch_odds(enemy, mult)) <= M.THROW_NOW) then
            return {kind = "ball", id = id, easy = true}
        end
    end
    -- (it healed itself - Recover, Rest, a Berry: HP back up by a fifth of
    -- its max or more since the last look. Not "no progress": weaken again,
    -- a few more turns each time, capped - Recover's PP run out. The Gold
    -- run, 2026-12-13: Lv 70 Lugia Recovered to full and the bot threw 26+
    -- Ultra Balls at 249/249 HP, its stall count used up)
    if st.lastHp and enemy.hp >= st.lastHp + 0.2 * enemy.maxhp then
        st.heals = (st.heals or 0) + 1
        st.lowest, st.stall = nil, 0
    end
    st.lastHp = enemy.hp
    local weakenCap = 15 + 10 * math.min(st.heals or 0, 6)
    if enemy.hp > M.CATCH_HP * enemy.maxhp and (st.weakenTurns or 0) < weakenCap and (st.stall or 0) < 3 then
        if st.lowest == nil or enemy.hp < st.lowest then st.lowest, st.stall = enemy.hp, 0 else st.stall = (st.stall or 0) + 1 end
        -- (a regular one: a move only a crit could knock it out with is fine)
        local slot, id = M.weaken_move(me, enemy, disabled, st.regular)
        if slot then
            st.weakenTurns = (st.weakenTurns or 0) + 1
            return {kind = "weaken", slot = slot, id = id}
        end
        -- (still high, but every move ours has could knock it out at worst:
        -- the caller may bring in a teammate that can weaken it safely)
        return {kind = "ball", id = M.best_ball(bag, me, enemy), noSafeMove = true}
    end
    return {kind = "ball", id = M.best_ball(bag, me, enemy)}
end

-- Wild ones that can run away (the game's data/wild/flee_mons.asm, checked
-- by TryEnemyFlee each turn before it moves): never while asleep or
-- frozen, wrapped, or trapped by Mean Look / Spider Web - else always (the
-- roaming beasts), half the time ("often") or 1 in 10 ("sometimes").
-- Species id -> that share.
M.FLEE = {
    [243] = 1, [244] = 1,                                          -- Raikou, Entei
    [104] = 0.5, [144] = 0.5, [145] = 0.5, [146] = 0.5, [195] = 0.5, -- Cubone, Articuno, Zapdos, Moltres, Quagsire
    [225] = 0.5, [231] = 0.5, [216] = 0.5,                         -- Delibird, Phanpy, Teddiursa
    [81] = 0.1, [88] = 0.1, [114] = 0.1, [122] = 0.1, [133] = 0.1, -- Magnemite, Grimer, Tangela, Mr. Mime, Eevee
    [137] = 0.1, [147] = 0.1, [148] = 0.1, [176] = 0.1, [197] = 0.1, -- Porygon, Dratini, Dragonair, Togetic, Umbreon
    [201] = 0.1, [209] = 0.1, [214] = 0.1,                         -- Unown, Snubbull, Heracross
}
-- Moves a wild one ends the battle with itself: Roar and Whirlwind
-- (BattleCommand_ForceSwitch - Mean Look doesn't stop them; against a
-- higher-level one of ours they still work most of the time: a Lv 5
-- Growlithe on our Lv 29 Butterfree, 80%) and Teleport. Only sleep stops
-- them.
local ENDS_BATTLE = {EFFECT_FORCE_SWITCH = true, EFFECT_TELEPORT = true}
function M.ends_battle_move(mon)
    for _, mvs in ipairs(mon.moves or {}) do
        local mv = D.moves[mvs[1]]
        if mv and ENDS_BATTLE[mv[2]] and (mvs[2] or 1) > 0 then return mvs[1] end
    end
    return nil
end
-- A species met wild at level L can end the battle by itself: it runs away
-- (M.FLEE), or one of the four moves a wild one has at L (its newest
-- level-up moves) is Teleport, Roar or Whirlwind - Abra at Lv 1. Before
-- the battle, for the trapper's lead (the replay test, 2026-11-15: the
-- flee list alone missed Abra - "The Abra got away"). L nil: Lv 100.
-- The four moves a wild one has at level L (nil: Lv 100) - ids.
local function wild_moves(sp, L)
    local list = {}
    for _, lm in ipairs(D.learn and D.learn[sp] or {}) do
        if lm[1] <= (L or 100) then
            for i = #list, 1, -1 do if list[i] == lm[2] then table.remove(list, i) end end
            list[#list + 1] = lm[2]
        end
    end
    while #list > 4 do table.remove(list, 1) end
    return list
end
-- Mean Look stops it ending the battle: it runs away (TryEnemyFlee checks
-- the trap) or it knows Teleport (BattleCommand_Teleport fails when trapped).
-- Roar and Whirlwind are NOT stopped (BattleCommand_ForceSwitch never looks
-- at the trap) - against those only sleep helps, so the catcher leads.
function M.species_trappable(sp, L)
    if M.FLEE[sp] then return true end
    for _, id in ipairs(wild_moves(sp, L)) do
        local mv = D.moves[id]
        if mv and mv[2] == "EFFECT_TELEPORT" then return true end
    end
    return false
end
-- In battle: this one can end it by itself and Mean Look would stop that.
function M.trappable(enemy)
    if M.FLEE[enemy.species] then return true end
    for _, mvs in ipairs(enemy.moves or {}) do
        local mv = D.moves[mvs[1]]
        if mv and mv[2] == "EFFECT_TELEPORT" and (mvs[2] or 1) > 0 then return true end
    end
    return false
end
function M.species_can_escape(sp, L)
    if M.FLEE[sp] then return true end
    local list = {}
    for _, lm in ipairs(D.learn and D.learn[sp] or {}) do
        if lm[1] <= (L or 100) then
            for i = #list, 1, -1 do if list[i] == lm[2] then table.remove(list, i) end end
            list[#list + 1] = lm[2]
        end
    end
    while #list > 4 do table.remove(list, 1) end
    for _, id in ipairs(list) do
        local mv = D.moves[id]
        if mv and ENDS_BATTLE[mv[2]] then return true end
    end
    return false
end
-- It can end the battle by itself: it runs away (M.FLEE) or knows such a move.
function M.can_escape(enemy)
    return M.FLEE[enemy.species] ~= nil or M.ends_battle_move(enemy) ~= nil
end
-- Mean Look's trap: wPlayerSubStatus5's SUBSTATUS_CANT_RUN (bit 7) - set
-- on the one that used it, gone when it switches out.
M.PLAYER_SUBSTATUS5 = 0xC66C
M.CANT_RUN = 0x80
-- Ours can't be switched out (BattleMenu_PKMN .TryPlayerSwitch): bound by
-- Wrap, Bind, Fire Spin, Whirlpool, Clamp (wPlayerWrapCount, turns left) or
-- trapped by the enemy's Mean Look / Spider Web (wEnemySubStatus5's
-- SUBSTATUS_CANT_RUN). The game then says "can't be recalled!" and opens the
-- party list again - no turn passes, so the bind never runs out (the
-- stock-take run, 2026-12-05: a wild Ekans's Wrap, "Sending out Zubat"
-- 500 times in 11 minutes).
M.PLAYER_WRAP_COUNT, M.ENEMY_SUBSTATUS5 = 0xC730, 0xC671
-- (also a scripted battle the game won't let us run from: BATTLETYPE_TRAP
-- (9, wBattleType D230) - the Rocket Hideout B1F floor traps (Voltorb,
-- Geodude, Koffing). The stock-take run, 2026-12-13: the hidden Revive's
-- walk stepped on one and RUN said "Can't escape!" until it stopped. The
-- other no-run types - red Gyarados, Celebi, Suicune - are catches, not here.)
M.BATTLE_TYPE, M.BATTLETYPE_TRAP = 0xD230, 9
function M.trapped()
    return State.read8(M.PLAYER_WRAP_COUNT) > 0 or (State.read8(M.ENEMY_SUBSTATUS5) & M.CANT_RUN) ~= 0
        or State.read8(M.BATTLE_TYPE) == M.BATTLETYPE_TRAP
        or (M.cant_run ~= nil and M.cant_run == M.battle_key())   -- (walker: RUN failed CANT_RUN_LIMIT times)
end
-- This battle's mark (the wild one's species, DVs, level): the walker's
-- "can't run" flag counts for the battle it was set in only - also when
-- a battle ends outside Walker.interruptions and nothing clears the flag.
-- (The Gold evolve test, 2026-12-14: a left-over flag fought 182 wild
-- battles in a row instead of running.)
M.ENEMY_SPECIES, M.ENEMY_DVS, M.ENEMY_LEVEL = 0xD206, 0xD20C, 0xD213
function M.battle_key()
    if not State.in_battle() then return nil end
    return string.format("%d:%d:%d:%d", State.read8(M.ENEMY_SPECIES), State.read8(M.ENEMY_DVS),
        State.read8(M.ENEMY_DVS + 1), State.read8(M.ENEMY_LEVEL))
end
-- A trapping move ours has (Mean Look, Spider Web) - with PP: slot, id.
function M.trap_move(mon, disabled)
    for slot, mvs in ipairs(mon.moves or {}) do
        local mv = D.moves[mvs[1]]
        if mv and mv[2] == "EFFECT_MEAN_LOOK" and mvs[2] > 0 and mvs[1] ~= disabled then return slot, mvs[1] end
    end
    return nil
end
function M.knows_trap(mon)
    for _, mvs in ipairs(mon.moves or {}) do
        local mv = D.moves[mvs[1]]
        if mv and mv[2] == "EFFECT_MEAN_LOOK" then return true end
    end
    return false
end
-- One that can run away, with the trapper out:
-- Mean Look until it's trapped (st.trapped, read from RAM), its sleep move
-- while it's awake, then balls - at full HP (asleep, a Teddiursa or Phanpy
-- takes a Poke Ball 1 time in 5). No weakening: that's a switch, and a
-- switch ends the trap. {kind = "trap" | "sleep", slot, id} or {kind = "ball", id}.
function M.flee_action(me, enemy, bag, st, disabled)
    local meOut = (me.status or 0) & 0x07 ~= 0 or (me.status or 0) & 0x20 ~= 0
    if not st.trapped and not meOut then
        local slot, id = M.trap_move(me, disabled)
        if slot then return {kind = "trap", slot = slot, id = id} end
    end
    local asleep = (enemy.status or 0) & 0x07 ~= 0 or (enemy.status or 0) & 0x20 ~= 0
    if not asleep and not meOut then
        local slot, id = M.sleep_move(me, disabled)
        if slot then
            st.sleepTries = (st.sleepTries or 0) + 1
            return {kind = "sleep", slot = slot, id = id}
        end
    end
    return {kind = "ball", id = M.best_ball(bag, me, enemy)}
end

-- The party member (0-based index) with that job (M.roles - "catcher",
-- "weak"...), not the one out, awake, not fainted, and can(mon) - or nil.
-- (M.jobs = {catcher = fp, weak = fp}, set by play: the team's own - a
-- fresh Zubat riding along to the PC is no weakener. Without it, M.roles.)
M.jobs = nil
function M.role_member(party, active, role, can)
    local fpWanted = M.jobs and M.jobs[role]
    for i, mon in ipairs(party or {}) do
        local is = mon.fp and (fpWanted and mon.fp == fpWanted or (not M.jobs and M.roles[mon.fp] == role))
        if (i - 1) ~= active and is and mon.hp > 0 and not mon.egg
            and (mon.status or 0) & 0x27 == 0 and (not can or can(mon)) then
            return i - 1
        end
    end
    return nil
end

-- A teammate to weaken it with, when the one out can't do it safely:
-- one that has a move that can't knock it out even at worst (weaken_move),
-- and takes the enemy's hits easily (its best expected hit under a third
-- of the teammate's HP - switching in costs a free hit). The one with the
-- strongest safe move (fewest turns). party index (0-based) or nil.
function M.weakener(party, active, enemy)
    local best, bestDmg = nil, 0
    for i, mon in ipairs(party) do
        if (i - 1) ~= active and mon.hp > 0 and not mon.egg and (mon.status or 0) & 0x27 == 0 then
            local slot, id = M.weaken_move(mon, enemy)
            if slot then
                local _, _, shareIn = M.best_move(enemy, mon)
                local dmg = M.expected(mon, enemy, id)
                if shareIn < 1 / 3 and dmg > bestDmg then best, bestDmg = i - 1, dmg end
            end
        end
    end
    return best
end

-- How good a move is for this mon in general (for learning): power x
-- STAB x accuracy x hits x the attack stat it uses (Gen 2: by type -
-- Fire, Water, Grass, Electric, Psychic, Ice, Dragon, Dark special); 0
-- for status moves.
function M.rating(mon, moveId)
    local mv = D.moves[moveId]
    if not mv then return 0 end
    local _, eff, power, typ, acc = mv[1], mv[2], mv[3], mv[4], mv[5]
    if NO_DAMAGE[eff] then return 0 end
    if eff == "EFFECT_LEVEL_DAMAGE" or eff == "EFFECT_PSYWAVE" then power = math.max(40, mon.level) end
    if eff == "EFFECT_STATIC_DAMAGE" or eff == "EFFECT_SUPER_FANG" then power = 40 end
    if eff == "EFFECT_DREAM_EATER" or eff == "EFFECT_SNORE" then power = 0 end
    power = varies_power(mon, eff) or power
    if power <= 1 then return 0 end
    local stab = (typ == mon.t1 or typ == mon.t2) and 1.5 or 1
    local stat = (typ >= 20 and mon.sat or mon.atk) or 1
    return power * stab * (acc / 100) * (HITS[eff] or 1) * (SLOW[eff] or 1) * stat
end

-- Learn newMove (a level-up, four moves known)? Returns the slot (1-4)
-- to forget or nil, and data/moveset.lua's {before, after, out, why}: the
-- move index and the set's score - a move is learned when it makes the
-- four better (pairs like Rest + Sleep Talk count), never over an HM move
-- or what its job needs (M.roles: the catcher's sleep move, the trapper's
-- Mean Look, the second catcher's weakening hit).
function M.learn(mon, newMove)
    return Moveset.decide(mon, newMove, mon.fp and M.roles[mon.fp] or nil)
end

-- ------------------------------------------------------------ reading RAM

local function r(a) return State.read8(a) end
local function r16(a) return r(a) * 256 + r(a + 1) end

local function species_types(sp)
    local s = D.species[sp]
    if s then return s[2], s[3] end
    return 0, 0
end

-- A mon from a battle struct (wBattleMon / wEnemyMon): with in-battle stats.
function M.battle_mon(base)
    local m = {species = r(base), item = r(base + 1), level = r(base + 13), status = r(base + 14),
        hp = r16(base + 16), maxhp = r16(base + 18), atk = r16(base + 20), def = r16(base + 22),
        spd = r16(base + 24), sat = r16(base + 26), sdf = r16(base + 28), t1 = r(base + 30), t2 = r(base + 31),
        moves = {}}
    for i = 0, 3 do m.moves[i + 1] = {r(base + 2 + i), r(base + 8 + i) & 0x3F} end
    return m
end

-- The party, each from its party struct (the active one from the battle struct).
function M.party_mons()
    local n, out = math.min(r(A.partyCount), 6), {}
    local active = r(A.curBattleMon)
    for i = 0, n - 1 do
        local base = A.party + i * A.partyLen
        local m
        if i == active and State.in_battle() then
            m = M.battle_mon(A.bmon)
        else
            m = {species = r(base), item = r(base + 1), level = r(base + 31), status = r(base + 32),
                hp = r16(base + 34), maxhp = r16(base + 36), atk = r16(base + 38), def = r16(base + 40),
                spd = r16(base + 42), sat = r16(base + 44), sdf = r16(base + 46), moves = {}}
            m.t1, m.t2 = species_types(m.species)
            for k = 0, 3 do m.moves[k + 1] = {r(base + 2 + k), r(base + 23 + k) & 0x3F} end
        end
        m.egg = r(A.partySpecies + i) == EGG
        -- (its friendship - Return's and Frustration's power: the party struct's byte 27)
        m.happiness = r(base + 27)
        -- (the PP bytes as the party struct has them: PP Ups in the top 2 bits)
        m.ppRaw = {}
        for k = 0, 3 do m.ppRaw[k + 1] = r(base + 23 + k) end
        -- (who it is: species:DVs:OT, as data/pc.lua's fingerprint - from the party struct)
        m.fp = require("data.family").fp(r(base), r(base + 21), r(base + 22), r(base + 6) * 256 + r(base + 7))
        out[#out + 1] = m
    end
    return out, active
end

-- The screen's text (all 18 rows of 20 tiles), for the log.
function M.screen_text() return Screen.text() end

name_of = function(sp) return Names[sp] or ("#" .. tostring(sp)) end
move_name = function(id)
    local mv = D.moves[id]
    if not mv then return "#" .. tostring(id) end
    return (mv[1]:gsub("_M$", ""):gsub("_", " "):lower():gsub("(%a)([%w]*)", function(a, b) return a:upper() .. b end))
end
M.move_name = move_name
M.species_name = function(sp) return name_of(sp) end

-- ------------------------------------------------------------ driving it

local function frames(n) for _ = 1, n do emu.frameadvance() end end
local function press(btn, hold)
    for _ = 1, hold or 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end

-- Walk a menu cursor to (y, x): reads wMenuCursorY/X between presses.
local function cursor_to(y, x)
    for _ = 1, 12 do
        local cy, cx = r(A.menuY), r(A.menuX)
        if cy == y and (x == nil or cx == x) then return true end
        press(cy < y and "Down" or cy > y and "Up" or (x and cx < x) and "Right" or "Left")
        frames(4)
    end
    return r(A.menuY) == y and (x == nil or r(A.menuX) == x)
end

-- The Balls pocket: {[id] = count} and the order {id, ...}.
function M.balls_bag()
    local bag, order = {}, {}
    local bytes, base
    if State.read_array then bytes, base = State.read_array(A.numBalls, 25) end
    local n = math.min(bytes and bytes[base] or r(A.numBalls), 12)
    for i = 0, n - 1 do
        local id = bytes and bytes[base + 1 + i * 2] or r(A.balls + i * 2)
        if id == 0xFF then break end
        bag[id] = (bag[id] or 0) + (bytes and bytes[base + 2 + i * 2] or r(A.balls + i * 2 + 1))
        order[#order + 1] = id
    end
    return bag, order
end

local function is_ball(id) return id == 1 or id == 2 or id == 4 or id == 5 or (id >= 157 and id <= 164) end

-- From the battle menu with the cursor on PACK: open it, go to the Balls
-- pocket, to ballId, and use it. (The live bot's way: A until the list takes
-- input; Right only while the highlighted item isn't a ball - the Pack
-- remembers its pocket; Up/Down by the highlighted item, each press waiting
-- for it to change; A only on that exact ball; USE is already highlighted
-- in the submenu - no Up, it wraps to QUIT.) true, or false (backed out).
-- The Pack's item under the cursor: USE. A until the USE / QUIT box is up
-- (the cursor on QUIT: Up), then A until it's gone - each A checked by what
-- the screen shows, not sent once and trusted: an A right after the cursor
-- got to the item is lost while the list isn't taking input yet, and the
-- pocket list itself passed for "the USE box waiting" over and over, the Ball pocket open,
-- nothing thrown (as the HM's USE box in bag.lua the same day). true: USE
-- taken (the box gone); false: it never came up or wouldn't go.
-- box_full() -> true when the party and the current PC box are both full
-- (set by play): no ball is thrown then - the game would refuse it.
M.box_full = nil
local function use_box()
    local function word() local c = Screen.cursor(); return c and c.word:upper() or "" end
    frames(8)
    local up = false
    for _ = 1, 4 do
        press("A")
        for _ = 1, 45 do
            local w = word()
            if w == "USE" then up = true; break end
            if w == "QUIT" then press("Up"); frames(6) end
            if not State.in_battle() then return true end
            emu.frameadvance()
        end
        if up then break end
    end
    if not up then return false end
    frames(6)
    for _ = 1, 4 do
        press("A")
        for _ = 1, 45 do
            if word() ~= "USE" then return true end
            emu.frameadvance()
        end
    end
    return false
end
M._use_box = use_box

-- A on the option the ▶ is on, checked by the screen (as use_box and
-- Screen.choose): first the menu taking input (its loop running, the ▶
-- drawn), then A until the ▶ has left that option - gone, moved, or on
-- another word - or done() says the next screen came. Each wait bounded.
-- (the audit, 2026-11-15: an A sent once and trusted on the battle menu,
-- the party list or the move list was lost while the menu wasn't taking
-- input yet; the watchdog then decided the turn again with its one-time
-- plans used up - a switch-training switch, a matchup switch, a sleep
-- move skipped.) No ▶ on screen to check by: one A, as before. true, or
-- false after 4 A's (the menu still up).
local function confirm_a(done, wait)
    for _ = 1, 30 do if Screen.menu_waiting() and Screen.cursor() then break end; emu.frameadvance() end
    local cur = Screen.cursor()
    if not cur then press("A"); return true end
    for _ = 1, 4 do
        press("A")
        for _ = 1, wait or 40 do
            if not State.in_battle() or (done and done()) then return true end
            local c = Screen.cursor()
            if not c or c.x ~= cur.x or c.y ~= cur.y or c.word ~= cur.word then return true end
            emu.frameadvance()
        end
    end
    return false
end
M._confirm_a = confirm_a

-- The Pack's highlighted item once its list has settled: while the list
-- redraws (the Pack opening, a pocket change, a press), wCurItem takes the
-- id of each item drawn in turn - a read straight after a press can be any
-- of them. Wait for the ▶ back on screen and wCurItem the same 3 frames in
-- a row (40 at most). (The action tests, 2026-12-14: "Throwing a level
-- ball" read mid-redraw, USE on the Ultra Ball under the cursor - 2 of 3
-- Level Ball throws were Ultra Balls; the first try of a potion backed out
-- the same way - the stock-take run's "Couldn't use it from the Pack".)
local function settled_item()
    local last, same = r(A.curItem), 0
    for _ = 1, 40 do
        emu.frameadvance()
        local cur = r(A.curItem)
        if cur == last and Screen.cursor() then same = same + 1 else same = 0 end
        last = cur
        if same >= 3 then break end
    end
    return last
end
M._settled_item = settled_item

local function throw_ball(ballId)
    local function open() return (r(A.joypadFilter) & 0xC0) == 0xC0 end
    for _ = 1, 4 do
        press("A")
        for _ = 1, 40 do if open() or not State.in_battle() then break end; emu.frameadvance() end
        if open() then break end
    end
    if not open() then return false end
    frames(10)
    -- (the Balls pocket by wCurPocket (1), as use_potion finds Items (0) -
    -- not by the highlighted item being a ball: with the cursor on CANCEL
    -- under the list (the last ball of a kind at the bottom used up) it
    -- isn't one, Right took it out of the Balls pocket and the Up's below
    -- ran in another list - the audit, 2026-11-15. On CANCEL, the Up's
    -- below bring it onto the balls.)
    for _ = 1, 4 do
        local p = r(A.curPocket)
        if p == 1 then break end
        local before = r(A.curItem)
        press(p == 0 and "Right" or "Left")                 -- (Balls is the second pocket)
        for _ = 1, 20 do if r(A.curPocket) ~= p or r(A.curItem) ~= before then break end; emu.frameadvance() end
        frames(6)
    end
    if r(A.curPocket) ~= 1 then press("B"); return false end
    for _ = 1, 16 do
        local cur = settled_item()
        if cur == ballId then
            local before = M.balls_bag()[ballId] or 0
            if use_box() then
                local usedAt = ClipEvents.stamp()
                -- (the ball really thrown: one fewer in the bag - or the game
                -- refused it: "The POKeMON BOX is full. That can't be used
                -- now." with the party full too; then back to the battle menu
                -- and "boxfull" - the replay test, 2026-11-15: a Snubbull met
                -- on an errand got "a ball" 100 times, none ever thrown)
                -- (the Pack's list back under the cursor - a ball's name or
                -- CANCEL - is the sure sign it wasn't thrown, whatever the
                -- game said; the replay test, 2026-11-15: the refusal's text
                -- wasn't read, the list came back every time)
                for _ = 1, 240, 4 do
                    if not State.in_battle() or (M.balls_bag()[ballId] or 0) < before then return true, nil, usedAt end
                    local t = (Screen.text() or ""):lower()
                    local c = Screen.cursor()
                    local w = c and c.word:upper() or ""
                    local listBack = w:find("BALL") ~= nil or w == "CANCEL"
                    if t:find("box is full") or t:find("can't be used") or listBack then
                        for _ = 1, 4 do press("B"); frames(20) end
                        return false, "boxfull"
                    end
                    frames(4)
                end
                return true, nil, usedAt
            end
            press("B"); frames(10); press("B")
            return false
        end
        local _, order = M.balls_bag()
        local target, here = nil, nil
        for i, id in ipairs(order) do if id == ballId then target = i end; if id == cur then here = i end end
        if not target then break end
        press((here == nil or here > target) and "Up" or "Down")
        for _ = 1, 15 do if r(A.curItem) ~= cur then break end; emu.frameadvance() end
    end
    press("B")
    return false
end

-- The contest's "bag": the Park Balls left (the Pack's own balls can't be
-- thrown there).
function M.contest_bag()
    return {[PARK_BALL] = r(PARK_BALLS_LEFT)}
end

-- The contest's menu, cursor on PARKBALL (row 2, column 1 - where PACK is
-- in the usual menu): A throws one straight away. true once the menu has
-- gone (the ball is on its way), false if the A didn't take.
local function throw_park_ball()
    if not cursor_to(2, 1) then return false end
    for _ = 1, 30 do if Screen.menu_waiting() then break end; emu.frameadvance() end
    press("A")
    for _ = 1, 60 do
        if not Screen.menu_waiting() or not State.in_battle() then return true end
        emu.frameadvance()
    end
    return false
end

-- The Items pocket: {[id] = count} and the order {id, ...}.
function M.items_bag()
    local bag, order = {}, {}
    local n = r(A.numItems)
    if n > 20 then n = 0 end
    for i = 0, n - 1 do
        local id = r(A.numItems + 1 + i * 2)
        if id == 0xFF then break end
        bag[id] = (bag[id] or 0) + r(A.numItems + 2 + i * 2)
        order[#order + 1] = id
    end
    return bag, order
end

-- From the battle menu with the cursor on PACK: open it, round to the
-- Items pocket, the potion, USE, then the one fighting (party slot,
-- 0-based) on "Use on which PKMN?". As throw_ball: each step waits for
-- what it pressed to show (the pocket, the highlighted item, the menus).
-- true once it's given; false after backing out (the battle menu again).
local function use_potion(itemId, slot0)
    local function open() return (r(A.joypadFilter) & 0xC0) == 0xC0 end
    local function back_out()
        for _ = 1, 3 do press("B"); frames(15) end
        return false
    end
    for _ = 1, 4 do
        press("A")
        for _ = 1, 40 do if open() or not State.in_battle() then break end; emu.frameadvance() end
        if open() then break end
    end
    if not open() then return false, "notopen" end
    frames(10)
    for _ = 1, 4 do
        local p = r(A.curPocket)
        if p == 0 then break end
        press(p == 3 and "Right" or "Left")                 -- (Items is the first pocket)
        for _ = 1, 20 do if r(A.curPocket) ~= p then break end; emu.frameadvance() end
        frames(6)
    end
    if r(A.curPocket) ~= 0 then return back_out() end
    for _ = 1, 24 do
        local cur = settled_item()
        if cur == itemId then
            if not use_box() then return back_out() end
            -- "Use on which PKMN?": the party list (give it time to draw).
            frames(30)
            for _ = 1, 120 do if Screen.menu_waiting() then break end; emu.frameadvance() end
            frames(8)
            cursor_to(slot0 + 1)
            if r(A.menuY) ~= slot0 + 1 then return back_out() end
            press("A")
            -- (this list is the item's, not a switch: the hook fired for it,
            -- and left set it read as "send someone out" next - a cursor
            -- that found no list, each potion while catching; Gold run, 2026-12-16)
            frames(2)
            H.partyMenu = nil
            return true
        end
        local _, order = M.items_bag()
        local target, here = nil, nil
        for i, id in ipairs(order) do if id == itemId then target = i end; if id == cur then here = i end end
        if not target then break end
        press((here == nil or here > target) and "Up" or "Down")
        for _ = 1, 15 do if r(A.curItem) ~= cur then break end; emu.frameadvance() end
    end
    return back_out()
end

-- A party member started evolving (the hook): a keeper? Then hold B until
-- the game says it stopped. Returns the frames it took (0 if nothing to do).
local function check_evolve(say)
    if not H.evolve then return 0 end
    H.evolve = nil
    local slot = r(A.curPartyMon)
    local base = A.party + slot * A.partyLen
    local fp = require("data.family").fp(r(base), r(base + 21), r(base + 22), r(base + 6) * 256 + r(base + 7))
    -- (how many copies stay: of twins - every DV the same - one may evolve)
    local have = M.copies and M.copies(fp, r(base)) or 1
    if not require("data.goals").stays(M.no_evolve, fp, r(base), have) then return 0 end
    say(string.format("%s is the one that stays a %s in the living dex - stopping its evolution (B).", name_of(r(base)), name_of(r(base))))
    H.evolveStopped = nil
    local n = 0
    while n < 900 and not H.evolveStopped do
        joypad.set({B = true}); emu.frameadvance(); n = n + 1
    end
    H.evolveStopped = nil
    emu.frameadvance()
    return n
end

-- Fight the battle out. opts.say(text) for the log. Returns "won", "lost"
-- or "stuck"; with opts.wild, "flee" when M.wild_verdict says run (the
-- battle menu is up: the caller runs), and no switching (the old Kill mode
-- never did). opts.catch: catch it instead (M.catch_action each turn) -
-- "noballs" when there are none left (the battle menu is up).
-- opts.contest: the Bug-Catching Contest (data/contest.lua) - Park Balls
-- from the contest's menu, no potions (its third option throws a ball).
-- opts.yes_no(text) -> true / false: the answer to a YES/NO none of the
-- rules here know (the contest's "Switch #MON?"); nil: NO as always.
-- Only at confirmed text waits, before the entire press/release sequence.
local function warm_text(cst)
    if cst.catching and cst.throws and not cst.nicknamed then
        local text = M.screen_text():lower():gsub(" / ", " ")
        if text:find("was caught") then ClipEvents.confirm() end
    end
    if not Warmup.pending(cst.catching) then return end
    if cst.catching and not cst.nicknamed and not cst.confirmed then
        -- A throw or the end of battle alone can also mean failure or flight.
        -- The hash may have been current at "was caught", with only the
        -- transfer message still waiting once the box actually changes.
        local count = cst.boxBefore and require("data.collection").box_count()
        if not (count and count > cst.boxBefore) then
            local text = M.screen_text():lower():gsub(" / ", " ")
            if not (text:find("was caught") or text:find("nickname") or text:find("sent to .*pc")) then return end
        end
        ClipEvents.confirm()
        cst.confirmed = true
    end
    if not Screen.menu_waiting() and not Screen.cursor() then Warmup.step(cst.catching) end
end

local fight
-- (the fighter's 12 hooks only while it fights: BizHawk checks every
-- instruction the game runs against each hook that's on - 13 ms a frame at
-- the start and end of every battle on the stream's VPS, the frame rate's
-- dips, 2026-12-22. The hunt runs from nearly all of them. A menu that was
-- open before: read off the screen, below.)
function M.fight(opts)
    local mem = M.mem
    if mem and mem.WithHookGroup then return mem.WithHookGroup("Fighter", fight, opts) end
    return fight(opts)
end
fight = function(opts)
    opts = opts or {}
    local say = opts.say or log
    local function catch_bag() if opts.contest then return M.contest_bag() end return M.balls_bag() end
    -- (keep what the game did in the last second - the battle menu may
    -- have opened just before we were called - and drop anything older,
    -- from earlier battles)
    local now = emu.framecount()
    -- (a time ahead of now: a savestate was loaded since - drop it too)
    for k, f in pairs(H) do if now - f > 60 or f > now then H[k] = nil end end
    if not H.forget and not H.stopLearning and not H.offer then ctx = nil end
    -- (the caller's word that the battle menu is up - unless the screen
    -- shows another menu waiting: a run started inside a battle, a restart,
    -- at a YES/NO, the move list, the forced pick - that one is answered
    -- first, by its own branch or the watchdog. No word from the caller,
    -- but the battle menu waiting on screen: decided at once - its hook
    -- fired before this run began. The action tests, 2026-12-15: started
    -- at the move list, the "switch" pressed into it and Totodile knocked
    -- the wanted Pidgey out.)
    do
        local c = Screen.menu_waiting() and Screen.cursor()
        local w = c and (c.word:upper():match("^%S+") or "") or ""
        local up = c and (w == "FIGHT" or w == "PKMN" or w == "PACK" or w == "RUN" or w:find("^PARKBALL") ~= nil)
        if (opts.menuOpen and not c) or up then H.battleMenu = now end    -- (the caller waited for it)
    end
    M.badgeTypes = M.badge_types(r(0xD857), r(0xD858))   -- (wJohtoBadges, wKantoBadges)
    local want = {}            -- what we chose and are steering the menus to
    local switchedFor = {}     -- enemy species we've already switched for (once each)
    local cst = {regular = opts.regular, catching = opts.catch}   -- the catch's state across turns (regular: not a shiny - crits risked; catching: M.heal_action)
    -- (the Discord message's "Caught with 3 Poke Balls" / "Fainted after...":
    -- cst.balls = {[ball id] = thrown}, cst.endHp = the wild one's HP at the end)
    if opts.catch and Warmup.has_jobs() and r(A.partyCount) == 6 then
        cst.boxBefore = require("data.collection").box_count()
    end
    cst.balls = {}
    M.lastCatch = cst
    local lastEnemy = nil
    local n = 0
    local idle, wasIdle = 0, false
    -- FIGHT / PKMN on the battle menu (the cursor already on it): A checked
    -- by confirm_a - the move list's or party list's hook, or the ▶ gone
    -- from the option - not sent once and trusted (the audit, 2026-11-15).
    -- Given up: the watchdog finds the menu still up and decides again.
    local function menu_a()
        if confirm_a(function() return H.moveSelect ~= nil or H.partyMenu ~= nil end, 60) then return true end
        say("(The battle menu didn't take A - left to the watchdog.)")
        return false
    end
    while State.in_battle() and n < 60 * 60 * 20 do
        if not wasIdle then idle = 0 end
        wasIdle = false
        if H.lost then break end
        if H.evolve then
            n = n + check_evolve(say) + 1
        elseif H.forget then
            -- "Delete an older move to make room for X?" - decide (the YES/NO follows)
            H.forget = nil
            local party = M.party_mons()
            local who = r(A.curPartyMon)
            local mon, new = party[who + 1], r(A.newMove)
            local slot, info = M.learn(mon, new)
            want.forgetSlot = slot
            info = info or {}
            if slot then
                say(string.format("%s learns %s in place of %s (moves %d -> %d: %s).", name_of(mon.species), move_name(new),
                    move_name(mon.moves[slot][1]), math.floor((info.before or 0) + 0.5), math.floor((info.after or 0) + 0.5), info.why or "?"))
            else
                local best = info.out and info.out ~= 0 and (" - best swap: for " .. move_name(info.out) .. string.format(", moves %d -> %d", math.floor((info.before or 0) + 0.5), math.floor((info.after or 0) + 0.5))) or ""
                say(string.format("%s doesn't learn %s (keeps its moves%s: %s).", name_of(mon.species), move_name(new), best, info.why or "?"))
            end
        elseif H.forgetList then
            H.forgetList = nil
            local slot = want.forgetSlot
            want.forgetSlot = nil
            -- (first the list itself, taking input: the hook fires as "Which
            -- move should be forgotten?" starts printing. Slot 1 - the cursor
            -- already on row 1 from the YES box - got its A at once, the A
            -- only sped up the text, and the half-printed line had no
            -- "forgotten" yet: taken as done, the list came up after, and the
            -- watchdog's B cancelled the move - Pidgeotto's Tackle, Hoppip's
            -- Splash, 2026-11-14. Slot 2 worked: Down waited for the menu.)
            for _ = 1, 300 do
                local c = Screen.cursor()
                local w = c and c.word:upper() or ""
                if w ~= "" and w ~= "YES" and w ~= "NO" and M.screen_text():lower():find("forgotten") then break end
                emu.frameadvance()
            end
            frames(4)
            for _ = 1, 4 do
                frames(10)
                if slot and not cursor_to(slot) then frames(10) end
                press(slot and "A" or "B")
                local gone = false
                for _ = 1, 60 do
                    if not M.screen_text():lower():find("forgotten") then gone = true; break end
                    emu.frameadvance()
                end
                if gone then break end
            end
            n = n + 60
        elseif H.offer then
            -- The trainer's next mon is loaded: would another of ours do better?
            H.offer = nil
            local party, active = M.party_mons()
            local enemy = M.battle_mon(A.emon)
            local cur = M.matchup(party[active + 1], enemy)
            local i, s = M.pick(party, enemy, active)
            want.offerTo = (i and s - cur > 0.3) and i or nil
            if want.offerTo then
                say(string.format("%s is coming - switching to %s.", name_of(enemy.species), name_of(party[i + 1].species)))
                want.switchTo = i
            end
        elseif H.yesNo or Screen.yes_no_waiting() then
            -- (the box's hook, or one seen on screen waiting for input)
            H.yesNo = nil
            Screen.wait_yes_no(300)        -- (answer once it takes input)
            local q = ctx; ctx = nil
            local yes = false
            if q == "forget" then yes = want.forgetSlot ~= nil
            elseif q == "stop" then yes = true
            elseif q == "offer" then yes = want.offerTo ~= nil
            else
                local text = M.screen_text()
                local asked = nil
                if opts.yes_no then asked = opts.yes_no(text) end
                if asked ~= nil then
                    yes = asked == true
                elseif not opts.contest and text:lower():match("nickname") then
                    ClipEvents.confirm()
                    cst.nicknamed = true     -- (asked only after a catch: the walker's "caught", a run started mid-throw too)
                    local okN, nm = pcall(function() return require("data.nickname").for_catch() end)
                    want.nickname = okN and nm or nil
                    yes = want.nickname ~= nil
                elseif text:match("Use next") then      -- (a wild battle, after a faint)
                    yes = true
                    -- (only one that mustn't fight is left - the Zubat: run instead)
                    if not opts.catch then
                        local party, active = M.party_mons()
                        local other = false
                        for i, mon in ipairs(party) do
                            if (i - 1) ~= active and mon.hp > 0 and not mon.egg and not M.no_fight[mon.fp or ""] then other = true end
                        end
                        if not other then
                            yes = false
                            say("Only the second catcher is left - it doesn't fight: running.")
                        end
                    end
                else say("(A YES/NO I didn't expect - answering NO: " .. text .. ")") end
            end
            Screen.answer(yes, press)
            n = n + 13
            if want.nickname then
                local nm = want.nickname
                want.nickname = nil
                local Nick = require("data.nickname")
                local _, species = Nick.caught_shiny()
                local okT, typed, why = pcall(Nick.type_name, nm, press, frames, say)
                if okT and typed then
                    local credit, display, entries = Nick.credit(nm, name_of(species))
                    cst.nickname, cst.namer, cst.entries = nm, display or "", entries
                    Nick.used(nm, species)
                    if credit then
                        say(credit)
                    else
                        say(string.format("The shiny %s is named %s - the stream's pick.", name_of(species), nm))
                    end
                else
                    say(string.format("Couldn't type the name %s (%s) - the shiny keeps its own name; the name waits for the next one.",
                        nm, tostring(okT and why or typed)))
                end
                n = n + 600
            end
        elseif H.partyMenu and (function()
                -- (a switch ours can't make - see M.trapped: back to the
                -- battle menu, and that turn is decided again without it)
                local party, active = M.party_mons()
                local me = party[active + 1]
                return me ~= nil and me.hp > 0 and M.trapped()
            end)() then
            H.partyMenu = nil
            want.switchTo, want.switching = nil, nil
            if not want.trapSaid then
                want.trapSaid = true
                local party, active = M.party_mons()
                say(string.format("%s is bound or trapped - it can't be switched out; going on with it.", name_of(party[active + 1].species)))
            end
            frames(15)
            for _ = 1, 4 do
                press("B"); frames(20)
                if H.battleMenu or not State.in_battle() then break end
            end
            n = n + 60
        elseif H.partyMenu then
            H.partyMenu = nil
            frames(15)
            local party, active = M.party_mons()
            local enemy = M.battle_mon(A.emon)
            local target = want.switchTo
            if (not target or party[target + 1].hp == 0) and opts.catch then
                target = nil
                local enemyAsleep = (enemy.status or 0) & 0x07 ~= 0
                local runner = M.can_escape(enemy)
                if not runner and enemyAsleep and enemy.hp > M.CATCH_HP * enemy.maxhp then target = M.weakener(party, active, enemy) end
                if target then
                    say(string.format("Sending out %s to go on weakening %s.", name_of(party[target + 1].species), name_of(enemy.species)))
                else
                    local bestHp = -1
                    local trapOk = runner and M.trappable(enemy)
                    for i, mon in ipairs(party) do
                        if mon.hp > 0 and not mon.egg and (i - 1) ~= active then
                            -- (its sleep move and Mean Look count only awake: asleep
                            -- or frozen it can't use them - the action tests,
                            -- 2026-12-14: a sleeping Gastly sent in for its Hypnosis)
                            local awake = (mon.status or 0) & 0x27 == 0
                            local s = mon.hp + ((awake and M.sleep_move(mon)) and 10000 or 0) + ((awake and trapOk and M.knows_trap(mon)) and 20000 or 0)
                            if s > bestHp then target, bestHp = i - 1, s end
                        end
                    end
                    if target then say(string.format("Sending out %s to go on catching.", name_of(party[target + 1].species))) end
                end
            elseif not target or party[target + 1].hp == 0 then
                target = M.pick(party, enemy, active)
                if target then say(string.format("Sending out %s against %s.", name_of(party[target + 1].species), name_of(enemy.species))) end
            end
            want.switchTo = nil
            -- (the list taking input before the cursor is walked - wMenuCursorY
            -- may still be the battle menu's - then the cursor checked, and
            -- A checked by the screen, not sent once and trusted: a lost A
            -- left the ▶ on the mon, the watchdog's B cancelled the switch
            -- and the plan was gone - the audit, 2026-11-15)
            local ok = true
            if target then
                for _ = 1, 60 do if Screen.menu_waiting() and Screen.cursor() then break end; emu.frameadvance() end
                ok = cursor_to(target + 1)
            end
            if not ok then
                say("(Couldn't get the cursor onto " .. name_of(party[target + 1].species) .. " in the party list - left to the watchdog.)")
            elseif confirm_a(function() return H.monMenu ~= nil end, 60) then
                -- (kept for the SWITCH box: if SWITCH fails, the list comes
                -- back and the same one is picked again, once)
                want.switching = target
            else
                say("(The party list didn't take A - left to the watchdog.)")
            end
            n = n + 60
        elseif H.monMenu then
            -- SWITCH / STATS / CANCEL: SWITCH - picked by what's on screen
            -- (the ▶ read off the tile map, A until it's gone from there: an
            -- A while the box was drawing was lost - seen in the game,
            -- 2026-11-08, stuck on this box)
            H.monMenu = nil
            local ok, why = Screen.choose("SWITCH", press)
            if not ok then
                say("(The SWITCH box: " .. tostring(why) .. " - backing out.)"); press("B")
                -- (the party list comes back: the one chosen, not M.pick's -
                -- the audit, 2026-11-15)
                if want.switching then want.switchTo = want.switching end
            end
            want.switching = nil
            n = n + 30
        elseif H.moveSelect then
            H.moveSelect = nil
            frames(10)
            -- (the list taking input before the cursor is walked, the cursor
            -- checked, then A until the ▶ has left the move: an A straight
            -- after the last Down fell into the TYPE/PP redraw and was lost,
            -- and a cursor that didn't get there used whatever move it was
            -- on - the audit, 2026-11-15. Not there, or A not taken: B, back
            -- to the battle menu, and the turn is decided again.)
            for _ = 1, 60 do if Screen.menu_waiting() and Screen.cursor() then break end; emu.frameadvance() end
            local ok = true
            local slotTried = want.move
            if want.move then ok = cursor_to(want.move) end
            want.move = nil
            if not ok then
                -- (the same move missed 3 times in one battle: the list
                -- doesn't hold it where the party data says - running
                -- instead of trying forever; a move written past a gap
                -- looped 490 times, stress test, 2026-12-11)
                cst.moveMiss = cst.moveMiss or {}
                local k = slotTried or 0
                cst.moveMiss[k] = (cst.moveMiss[k] or 0) + 1
                press("B")
                if cst.moveMiss[k] == 3 then
                    say("(Couldn't get the cursor onto that move 3 times - doing without it for the rest of this battle.)")
                else
                    say("(Couldn't get the cursor onto the move - back to the battle menu.)")
                end
            elseif not confirm_a(nil, 40) then
                say("(The move list didn't take A - back to the battle menu.)")
                press("B")
            end
            n = n + 30
        elseif H.battleMenu then
            H.battleMenu = nil
            frames(10)
            local party, active = M.party_mons()
            local me, enemy = party[active + 1], M.battle_mon(A.emon)
            -- (a move the menu can't reach counts as out of PP, so every
            -- plan works around it instead of trying it forever: one past
            -- an empty slot - the list stops there - or one the cursor
            -- missed 3 times this battle. Never a run from a wanted one:
            -- without Mean Look it's sleep and balls - stress test,
            -- 2026-12-11)
            if me and me.moves then
                local gap = false
                for k = 1, 4 do
                    local mv = me.moves[k]
                    if mv[1] == 0 then gap = true
                    elseif gap or (cst.moveMiss and (cst.moveMiss[k] or 0) >= 3) then mv[2] = 0 end
                end
            end
            if enemy.species ~= lastEnemy then
                lastEnemy = enemy.species
                say(string.format("%s (Lv %d) vs %s (Lv %d).", name_of(me.species), me.level, name_of(enemy.species), enemy.level))
            end
            -- (did the last potion go through? the count in the Pack says)
            if cst.healPending then
                local bag = M.items_bag()
                if (bag[cst.healPending.id] or 0) >= cst.healPending.count then cst.healFails = (cst.healFails or 0) + 1 end
                cst.healPending = nil
            end
            -- (a trainer battle: its own healing move before a potion - free,
            -- and Rest + Sleep Talk is what the set was built for)
            if not opts.wild then
                local hm = M.heal_move(me, enemy, r(A.disabledMove))
                if hm then
                    want.move = hm.slot
                    say(string.format("%s uses %s - at %d/%d HP, %s hits for about %d.", name_of(me.species), move_name(hm.id),
                        me.hp, me.maxhp, name_of(enemy.species), math.floor(hm.hit + 0.5)))
                    cursor_to(1, 1)                 -- FIGHT
                    menu_a()
                    n = n + 40
                    goto continue
                end
            end
            -- Critically low against a trainer, or while catching: a potion?
            -- (not in the contest: no Pack there)
            if (not opts.wild or opts.catch) and not opts.contest then
                local bag = M.items_bag()
                local heal = M.heal_action(me, enemy, bag, cst, r(A.disabledMove))
                if heal then
                    cst.heals = (cst.heals or 0) + 1
                    cst.healPending = {id = heal.id, count = bag[heal.id] or 0}
                    say(string.format("%s is at %d/%d HP and %s could knock it out - using a %s.", name_of(me.species), me.hp, me.maxhp,
                        name_of(enemy.species), D.items[heal.id] and D.items[heal.id]:gsub("_", " "):lower() or "potion"))
                    cursor_to(2, 1)                            -- PACK
                    local used, why = use_potion(heal.id, active)
                    if not used then
                        cst.healFails = (cst.healFails or 0) + 1
                        cst.healPending = nil
                        say("(Couldn't use it from the Pack - fighting on.)")
                        -- (the Pack never opened: the battle menu is still up - decide again)
                        if why == "notopen" then H.battleMenu = emu.framecount() end
                    end
                    n = n + 40
                    goto continue
                end
            end
            if opts.catch then
                -- (no ball it would throw - the pocket empty, or a Master
                -- Ball alone: no more sleep, trap or weakening turns for a
                -- catch that can't happen - out now; the caller runs and
                -- buys. The stock-take's "a few more weakening turns after
                -- the last ball"; the action tests, 2026-12-14)
                if not M.best_ball(catch_bag(), me, enemy) then
                    say("No balls left - leaving the battle to the caller (it runs, and balls are bought).")
                    return "noballs"
                end
                local asleep = enemy.status & 0x07 ~= 0
                local meAsleep = (me.status or 0) & 0x07 ~= 0
                local sl = M.sleep_move(me, r(A.disabledMove))
                local sleeper = nil
                -- (one that can end the battle itself - it runs away, or knows
                -- Roar, Whirlwind, Teleport - with one out that can trap it or
                -- put it to sleep: that one does it all - Mean Look if it has
                -- it (only against running away), sleep, balls - and no
                -- switching: a switch is a free turn for it, and ends Mean Look)
                -- (Mean Look against runners and Teleport, not Roar/Whirlwind -
                -- M.trappable)
                local canTrap = M.trappable(enemy) and M.knows_trap(me)
                local fleeMode = M.can_escape(enemy) and (canTrap or M.sleep_move(me, r(A.disabledMove)) ~= nil)
                if fleeMode then
                    cst.trapped = canTrap and (r(M.PLAYER_SUBSTATUS5) & M.CANT_RUN) ~= 0 or (not canTrap)
                    if not cst.fleeSaid then
                        cst.fleeSaid = true
                        local how = M.FLEE[enemy.species] and "can run away" or
                            string.format("can end the battle with %s", move_name(M.ends_battle_move(enemy)))
                        say(string.format("%s %s - %s %sputs it to sleep and the balls go at it, no switching (a switch is a free turn for it).",
                            name_of(enemy.species), how, name_of(me.species), canTrap and "traps it with Mean Look, " or ""))
                    end
                end
                -- (no sleep move out - or ours was put to sleep itself (a wild
                -- Gastly's Hypnosis): an awake one that has one, twice at most)
                local catcherIdx = (not fleeMode) and M.role_member(party, active, "catcher", function(mon) return M.sleep_move(mon) ~= nil end)
                local meRole = me.fp and M.roles[me.fp]
                local wantCatcher = catcherIdx ~= nil and meRole ~= "catcher"
                -- (one that can run away, and the one out can't trap it - a
                -- trainee leading: the trapper comes in, not the catcher; the
                -- catcher's sleep alone let a Snubbull run twice - the stress
                -- test, 2026-12-12. A switch is a free turn for it, but sleep
                -- without the trap loses it anyway.)
                local trapIdx = nil
                if not fleeMode and not asleep and M.trappable(enemy) and (cst.switches or 0) < M.SWITCH_CAP then
                    for i, mon in ipairs(party) do
                        if (i - 1) ~= active and mon.hp > 0 and not mon.egg and (mon.status or 0) & 0x27 == 0 and M.trap_move(mon) then
                            trapIdx = i - 1
                            break
                        end
                    end
                end
                if trapIdx then
                    sleeper = trapIdx
                elseif not fleeMode and not asleep and (not sl or meAsleep or wantCatcher) and (cst.switches or 0) < M.SWITCH_CAP then
                    if catcherIdx then
                        sleeper = catcherIdx
                    else
                        local bestAcc = -1
                        for i, mon in ipairs(party) do
                            if (i - 1) ~= active and mon.hp > 0 and not mon.egg and (mon.status or 0) & 0x07 == 0 then
                                local _, sid = M.sleep_move(mon)
                                local acc = sid and D.moves[sid] and D.moves[sid][5] or nil
                                if acc and acc > bestAcc then sleeper, bestAcc = i - 1, acc end
                            end
                        end
                    end
                end
                if sleeper and M.trapped() then sleeper = nil end      -- (it can't come in now)
                if sleeper then
                    cst.switches = (cst.switches or 0) + 1
                    want.switchTo = sleeper
                    if sleeper == trapIdx then
                        say(string.format("Switching to %s to trap %s with Mean Look - it can run away.", name_of(party[sleeper + 1].species), name_of(enemy.species)))
                    else
                        say(string.format("Switching to %s to put %s to sleep%s.", name_of(party[sleeper + 1].species), name_of(enemy.species),
                            meAsleep and (" - " .. name_of(me.species) .. " is asleep") or ""))
                    end
                    cursor_to(1, 2); menu_a()                 -- PKMN
                else
                    local act = (fleeMode or M.can_escape(enemy)) and M.flee_action(me, enemy, catch_bag(), cst, r(A.disabledMove))
                        or M.catch_action(me, enemy, catch_bag(), cst, r(A.disabledMove))
                    -- (a regular one with nothing that can't knock it out outright: balls, no switching)
                    local weakIdx = (not fleeMode) and M.role_member(party, active, "weak", function(mon)
                        if not M.weaken_move(mon, enemy) then return false end
                        -- (and it takes the hits easily, as M.weakener asks)
                        local _, _, shareIn = M.best_move(enemy, mon)
                        return shareIn < 1 / 3
                    end)
                    local helper = act.noSafeMove and not cst.regular and (cst.weakSwitches or 0) < M.SWITCH_CAP and (weakIdx or M.weakener(party, active, enemy))
                    if not helper and act.kind == "weaken" and weakIdx and asleep and meRole ~= "weak" and (cst.weakSwitches or 0) < M.SWITCH_CAP then
                        helper = weakIdx
                    end
                    if helper and M.trapped() then helper = nil end    -- (bound or trapped: no switch - the risk or the balls below)
                    -- (nobody can weaken it safely: risk a critical hit - a move
                    -- only a crit could knock it out with - unless it's a rare
                    -- one: then the balls go at it asleep, whatever its HP)
                    if act.noSafeMove and not helper and not cst.regular then
                        local canSleep = asleep
                        if not canSleep then
                            for _, mon in ipairs(party) do
                                if mon.hp > 0 and not mon.egg and M.sleep_move(mon) then canSleep = true end
                            end
                        end
                        local choice = M.no_safe_choice(enemy, canSleep)
                        if choice == "rare" then
                            if not cst.rareSaid then
                                cst.rareSaid = true
                                say(string.format("Nobody here can weaken %s without risking a critical hit - it's a rare one (%d%% at best): balls only.",
                                    name_of(enemy.species), D.rarity[enemy.species][1]))
                            end
                        elseif choice == "low" or choice == "asleep" then
                            if not cst.lowSaid then
                                cst.lowSaid = true
                                say(string.format("%s is at %d%% HP and the next hit could knock it out with a critical hit - balls from here%s.",
                                    name_of(enemy.species), math.floor(enemy.hp * 100 / enemy.maxhp + 0.5),
                                    choice == "asleep" and " (it can be put to sleep: no risk taken)" or ""))
                            end
                        else
                            local slot, id = M.weaken_move(me, enemy, r(A.disabledMove), true)
                            if slot then
                                cst.weakenTurns = (cst.weakenTurns or 0) + 1
                                act = {kind = "weaken", slot = slot, id = id, risky = true}
                            end
                        end
                    end
                    if helper then
                        -- (ours could knock it out with a critical hit: a weaker teammate does the weakening)
                        cst.weakSwitches = (cst.weakSwitches or 0) + 1
                        want.switchTo = helper
                        if act.noSafeMove then
                            say(string.format("Switching to %s to weaken %s - every move %s has could knock it out with a critical hit.",
                                name_of(party[helper + 1].species), name_of(enemy.species), name_of(me.species)))
                        else
                            say(string.format("Switching to %s, the weakener, to weaken %s (asleep - no free hit for it).",
                                name_of(party[helper + 1].species), name_of(enemy.species)))
                        end
                        cursor_to(1, 2); menu_a()                 -- PKMN
                    elseif act.kind == "ball" then
                        if not act.id then
                            say("No balls left - leaving the battle to the caller (it runs, and balls are bought).")
                            return "noballs"
                        end
                        -- (the party and the PC box full: the game refuses every
                        -- ball - not even tried; M.box_full set by play)
                        if not opts.contest and M.box_full then
                            local okB, full = pcall(M.box_full)
                            if okB and full then
                                say("(The party and the PC box are full - the game won't take a ball. Running from it.)")
                                return "flee", "the party and the PC box are full - no ball can be thrown"
                            end
                        end
                        local bag = catch_bag()
                        say(string.format("Throwing a %s (%d left) - %s at %d/%d HP%s.", D.items[act.id] and D.items[act.id]:gsub("_", " "):lower() or "ball",
                            (bag[act.id] or 1) - 1, name_of(enemy.species), enemy.hp, enemy.maxhp, asleep and ", asleep" or ""))
                        cursor_to(2, 1)                        -- PACK (the contest: PARKBALL)
                        cst.throws = (cst.throws or 0) + 1
                        local thrown, whyT, usedAt
                        local selectedAt = ClipEvents.stamp()
                        if opts.contest then thrown = throw_park_ball() else thrown, whyT, usedAt = throw_ball(act.id) end
                        if whyT == "boxfull" then
                            say("(The game won't take a ball: the party and the PC box are full - running from it.)")
                            return "flee", "the party and the PC box are full - no ball can be thrown"
                        end
                        if thrown then
                            ClipEvents.ball(usedAt or selectedAt)
                            cst.balls[act.id] = (cst.balls[act.id] or 0) + 1
                        else
                            say("(Couldn't get to the ball in the Pack - trying again next turn.)")
                        end
                    else
                        want.move = act.slot
                        if act.kind == "wait" then
                            say(string.format("%s is asleep and %s is at %d/%d HP - waiting it out (a ball now would be wasted).",
                                name_of(me.species), name_of(enemy.species), enemy.hp, enemy.maxhp))
                        else
                            say(string.format("%s uses %s (%s).", name_of(me.species), move_name(act.id),
                                act.kind == "trap" and "so it can't run away"
                                    or act.kind == "sleep" and "to put it to sleep"
                                    or act.risky and "to weaken it - nobody can do it safely, only a critical hit would knock it out"
                                    or "to weaken it - it can't knock it out"))
                        end
                        cursor_to(1, 1); menu_a()            -- FIGHT
                    end
                end
                n = n + 40
                goto continue
            end
            -- A teammate who can take this one on (passes the Kill rules), the
            -- best matchup - never the catcher at its sweet spot (EXP would
            -- take it past it - M.no_partner). 0-based index or nil.
            local function train_partner()
                local partner, best = nil, nil
                for i, mon in ipairs(party) do
                    if i > 1 and mon.hp > 0 and not mon.egg and not M.no_partner[mon.fp or ""] and M.wild_verdict(mon, enemy, nil) then
                        if M.partner_first and mon.fp == M.partner_first then return i - 1 end
                        local sc = M.matchup(mon, enemy)
                        if not best or sc > best then partner, best = i - 1, sc end
                    end
                end
                return partner
            end
            -- (opts.trainee: true, or the fingerprint of the one in training -
            -- then only it counts as the trainee)
            local isTrainee = opts.trainee == true or (opts.trainee ~= nil and opts.trainee ~= false and me.fp == opts.trainee)
            if (opts.wild or opts.trainTrainer) and isTrainee and active == 0 and not cst.trainSwitched then
                -- Switch-training: the one being trained leads (it's in the
                -- battle, so it shares the EXP), and on the first turn a
                -- teammate who can take this one on comes in and wins -
                -- unless it can win alone, safely: then all the EXP is its.
                cst.trainSwitched = true
                local partner = train_partner()
                local solo, turns, whyNot = M.solo_ok(me, enemy, r(A.disabledMove), partner and party[partner + 1] or nil)
                if solo then partner = nil end
                -- (stranded: it can't win alone and nobody can come in -
                -- counted for pp_trouble's Center trip)
                if stranded.fp ~= me.fp then stranded.fp, stranded.n = me.fp, 0 end
                if solo or partner then stranded.n = 0 end
                if opts.wild and opts.minRate and opts.minRate > 0 and D.exp and (solo or partner) then
                    local base = math.floor((D.exp[enemy.species] or 0) * (enemy.level or 1) / 7)
                    local gain, secs
                    if solo then
                        gain, secs = base, turns * M.T_TURN + M.T_END
                    else
                        local pTurns = M.turns_to_ko(party[partner + 1], enemy)
                        gain, secs = math.floor(base / 2), M.T_SWITCH + (pTurns < math.huge and pTurns or 3) * M.T_TURN + M.T_END
                    end
                    if worthless.fp ~= me.fp then worthless.fp, worthless.n, worthless.pp = me.fp, 0, false end
                    local runRisky = M.run_risky(me, enemy)
                    if gain < opts.minRate * (secs - M.RUN_SECS) and not runRisky and not M.trapped() then
                        if worthless.n < M.WORTHLESS_MAX then
                            worthless.n = worthless.n + 1
                            worthless.pp = (whyNot == "pp")
                            return "flee", string.format("not worth it - about %d EXP in about %d seconds, this spot gives about %d a minute", gain, secs,
                                math.floor(opts.minRate * 60 + 0.5))
                        end
                        if worthless.n == M.WORTHLESS_MAX then
                            worthless.n = worthless.n + 1
                            say(string.format("(%d fights in a row looked not worth it - %s can't get this spot's EXP now%s: fighting them anyway.)",
                                M.WORTHLESS_MAX, name_of(me.species), worthless.pp and " (its PP)" or ""))
                        end
                    elseif gain >= opts.minRate * (secs - M.RUN_SECS) then
                        worthless.n, worthless.pp = 0, false
                    end
                end
                if solo then
                    say(string.format("%s takes %s on alone (about %d turn%s) - all the EXP.", name_of(me.species), name_of(enemy.species),
                        turns, turns == 1 and "" or "s"))
                end
                local because = ({weak = "its best hit does under a quarter", pp = "not enough PP to win alone",
                    hurt = "it would get hurt too much", slow = "faster for the EXP"})[whyNot or ""]
                if not because and not solo and not M.knows_attack(me) then because = "it knows no attack"
                elseif not because and not solo and not M.has_attack_pp(me) then because = "no PP left in its attacks"
                elseif not because and not solo and me.maxhp > 0 and me.hp <= M.WILD_LOW_HP * me.maxhp then
                    because = string.format("it's at %d%% HP", math.floor(100 * me.hp / me.maxhp))
                end
                -- (nobody to switch to, and it can't win alone properly: run -
                -- no PP spent on a fight it can't finish)
                if partner and M.trapped() then partner = nil end      -- (no switch-training while bound or trapped)
                if opts.wild and not solo and not partner and not M.trapped() and (whyNot == "weak" or whyNot == "pp" or not M.has_attack_pp(me)) then
                    stranded.n = stranded.n + 1     -- (counted only for a real run - not a "slow" fight it wins alone)
                    return "flee", string.format("%s can't take %s on alone (%s) and nobody can come in", name_of(me.species), name_of(enemy.species), because)
                end
                if partner then
                    want.switchTo = partner
                    say(string.format("Switch-training: %s out, %s in - they share the EXP%s.", name_of(me.species), name_of(party[partner + 1].species),
                        because and (" (" .. because .. ")") or ""))
                    cursor_to(1, 2); menu_a()            -- PKMN
                    n = n + 40
                    goto continue
                end
            end
            if opts.wild then
                local ok, why, kind = M.wild_verdict(me, enemy, r(A.disabledMove))
                if not ok and kind ~= "status" and isTrainee and active == 0 and not cst.lowSwitched then
                    cst.lowSwitched = true
                    local partner = (not M.trapped()) and train_partner() or nil
                    if partner then
                        want.switchTo = partner
                        say(string.format("%s is low (%s) - %s takes over; they share the EXP.", name_of(me.species), why,
                            name_of(party[partner + 1].species)))
                        cursor_to(1, 2); menu_a()            -- PKMN
                        n = n + 40
                        goto continue
                    end
                end
                -- (bound or trapped - Mean Look, Spider Web, Wrap: RUN only
                -- says "Can't escape!" forever; fighting on is the way out.
                -- The stock-take run, 2026-12-08: a wild Golbat's Mean Look,
                -- Gyarados at 13%, "Can't escape!" until the run stopped)
                if not ok and M.trapped() then
                    if not cst.trapSaid then
                        cst.trapSaid = true
                        say(string.format("%s can't run (%s) - it's trapped, so fighting on.", name_of(me.species), why))
                    end
                    ok = true
                end
                if not ok then return "flee", why end
            end
            local to = not opts.wild and not switchedFor[enemy.species] and not M.trapped() and M.should_switch(party, me, active, enemy)
            if to then
                switchedFor[enemy.species] = true
                want.switchTo = to
                say(string.format("Switching to %s - a better matchup against %s.", name_of(party[to + 1].species), name_of(enemy.species)))
                cursor_to(1, 2)                 -- PKMN
            else
                local levels = {mine = {}, theirs = {}}
                for i = 1, 7 do levels.mine[i] = r(A.myLevels + i - 1); levels.theirs[i] = r(A.enemyLevels + i - 1) end
                -- (asleep: Sleep Talk or Snore; a trainer's Pokemon that would
                -- win: put to sleep or paralysed, once; then setup moves)
                local aSlot, aId = M.asleep_move(me, r(A.disabledMove))
                local sSlot, sId, sKind = nil, nil, nil
                local ekey = enemy.species .. ":" .. enemy.level
                cst.statusTried = cst.statusTried or {}
                if not aSlot and not opts.wild and not cst.statusTried[ekey] then sSlot, sId, sKind = M.status_play(me, enemy, r(A.disabledMove)) end
                local setup = not aSlot and not sSlot and M.setup_move(me, enemy, r(A.disabledMove), levels, not opts.wild)
                if aSlot then
                    want.move = aSlot
                    say(string.format("%s is asleep - %s.", name_of(me.species), move_name(aId)))
                elseif sSlot then
                    cst.statusTried[ekey] = true
                    want.move = sSlot
                    say(string.format("%s uses %s - %s would win the straight fight (%s first).", name_of(me.species), move_name(sId),
                        name_of(enemy.species), sKind))
                elseif setup then
                    want.move = setup.slot
                    say(string.format("%s uses %s first (about %d turns to win instead of %d).", name_of(me.species), move_name(setup.id),
                        math.ceil(setup.turns), setup.without))
                else
                    local slot, id, share = M.attack_move(me, enemy, r(A.disabledMove))
                    want.move = slot
                    if id then
                        say(string.format("%s uses %s (%s).", name_of(me.species), move_name(id),
                            share >= 1 and "knocks it out" or string.format("~%d%% of its HP", math.floor(share * 100))))
                    end
                end
                cursor_to(1, 1)                 -- FIGHT
            end
            menu_a()
            n = n + 40
        elseif ButtonWait.waiting() then
            warm_text(cst)
            n = n + ButtonWait.advance(press, "A")
        else
            emu.frameadvance()
            n = n + 1
            -- Watchdog: nothing for 1.5 s but a ▶ on screen - a menu whose
            -- hook was missed or whose press was lost. Act on what it shows.
            -- (half a second when a menu is waiting for input: nothing else
            -- will answer it - a run started at the move list or the Pack;
            -- the action tests, 2026-12-15)
            wasIdle = true
            idle = idle + 1
            if idle >= (Screen.menu_waiting() and 30 or 90) then
                idle = 0
                local c = Screen.cursor()
                -- (the first word: the ▶ on FIGHT reads "FIGHT PKMN" - one
                -- space between them on the battle menu; review, 2026-11-15)
                local w = c and (c.word:upper():match("^%S+") or "") or ""
                if w == "SWITCH" or w == "STATS" then
                    say("(The SWITCH box was left waiting - picking SWITCH from the screen.)")
                    local ok = Screen.choose("SWITCH", press)
                    if not ok then press("B") end
                elseif w == "FIGHT" or w == "PKMN" or w == "PACK" or w == "RUN" or w:find("^PARKBALL") then
                    say("(The battle menu was left waiting - deciding again.)")
                    H.battleMenu = emu.framecount()
                elseif c then
                    say("(A menu was left waiting in battle: " .. Screen.text() .. " - pressing B.)")
                    press("B")
                end
            end
        end
        ::continue::
    end
    -- (out of the battle: let the screen come back - an evolution may come now)
    local lost = H.lost
    cst.endHp = r16(A.emon + 16)     -- (wEnemyMon's HP: 0 = it fainted)
    for _ = 1, 600 do
        if H.evolve then check_evolve(say) end
        if not State.in_battle() and not ButtonWait.waiting() then break end
        if ButtonWait.waiting() then
            warm_text(cst)
            ButtonWait.advance(press, "A")
        else emu.frameadvance() end
    end
    for _ = 1, 30 do
        if not State.in_battle() and State.overworld and State.overworld() and not (State.real_script and State.real_script())
            and not ButtonWait.waiting() then break end
        emu.frameadvance()
    end
    if lost then return "lost" end
    if State.in_battle() then return "stuck" end
    return "won"
end

return M
