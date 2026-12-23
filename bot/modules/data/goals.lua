-- goals.lua (lives in modules/data/)
-- What a section still needs, as a LIVING DEX:
-- one shiny of every form - every species met in the section, and every
-- form it evolves into. A form not met in the section is made by evolving
-- an extra shiny (3 shiny Zubat: one stays, one becomes Golbat, one Crobat).
-- Trade evolutions (Gengar, Golem, Politoed...) are left out, and anything
-- after one. Level and friendship evolutions are done before the gym
-- (blocking); stone evolutions when the stone's there (not blocking).
--
-- M.plan(section, owned, opts) -> the forms with what each has / needs,
-- the catch list ({species, need, blocking}), the evolve list, done - and
-- the section's one-time Pokemon (gifts, Game Corner prizes: M.add_gifts),
-- plan.prizes (the Game Corner's list) and plan.gifts, never hunted.
-- opts.allShiny: treat every owned Pokemon as shiny (the testing switch).
-- Plain functions on tables (battle_data.lua, sections.lua, owned from
-- data/collection.lua), tested offline.

local M = {}
-- (long thinking lets frames pass - no stutter at 1x; data/frame_budget.lua)
local okBudget, Budget = pcall(require, "data.frame_budget")
if not okBudget then Budget = {check = function() end} end

local D
local Names = {}
local SLOTS = {30, 30, 20, 10, 5, 4, 1}
local WATER = {60, 30, 10}

function M.setup(battleData, names)
    D = battleData
    Names = names or {}
end

local function name(sp) return Names[sp] or ("#" .. tostring(sp)) end
M.name = name

-- How fast a copy trains, as a level. A stat is
-- (base + DV) x 2 x level / 100, so a DV point is worth a point of base
-- stat: level x (base + DV) / (base + 8) - 8 the average DV - on the better
-- of Attack and Special of what it becomes by levelling. Two Lv 5 Pidgey
-- (Pidgeot's Attack 80), DV 15 and 2: 5.4 and 4.7 - the strong one trains
-- faster; a Lv 20 one with DV 2: 18.6 - the level wins.
local function levelled_form(sp)
    local seen = {}
    while D.evos and D.evos[sp] and not seen[sp] do
        seen[sp] = true
        local nxt = nil
        for _, e in ipairs(D.evos[sp]) do if e[1] == "level" or e[1] == "happiness" then nxt = e[3]; break end end
        if not nxt then break end
        sp = nxt
    end
    return sp
end
function M.train_level(m)
    local L = m.level or 0
    local s = D and D.species and D.species[levelled_form(m.species)]
    if not (s and m.dvs) then return L end
    local b = s[1]
    local useAtk = b[2] >= b[5]
    local base = useAtk and b[2] or b[5]
    local dv = useAtk and ((m.dvs[1] or 0) >> 4) or ((m.dvs[2] or 0) & 15)
    return L * (base + dv) / (base + 8)
end
-- EXP a species has at level n (the game's CalcExpAtLevel: a*n^3/b + c*n^2
-- + d*n - e, by its growth rate - data/growth_rates.asm).
function M.exp_at(sp, n)
    local g = D and D.growth and D.growth[sp]
    local r = g and D.growth_rates and D.growth_rates[g]
    if not r or n <= 1 then return 0 end
    return math.max(0, (r[1] * n * n * n) // r[2] + r[3] * n * n + r[4] * n - r[5])
end
-- The level a line trains up to: the highest level step (by level or by
-- stats) going up from sp (friendship steps passed through, stones and
-- trades not). nil: nothing to train for.
function M.line_target(sp)
    local seen, best = {}, nil
    local function up(cur)
        if seen[cur] then return end
        seen[cur] = true
        for _, e in ipairs(D and D.evos and D.evos[cur] or {}) do
            if e[1] == "level" or e[1] == "stat" then
                local L = tonumber(e[2])
                if L and (not best or L > best) then best = L end
                up(e[3])
            elseif e[1] == "happiness" then up(e[3]) end
        end
    end
    up(sp)
    return best
end
-- Whether a friendship evolution lies ahead of sp (going up its line).
M.FRIENDSHIP = 220
function M.happiness_ahead(sp)
    local seen = {}
    local function up(cur)
        if seen[cur] then return false end
        seen[cur] = true
        for _, e in ipairs(D and D.evos and D.evos[cur] or {}) do
            if e[1] == "happiness" or up(e[3]) then return true end
        end
        return false
    end
    return up(sp)
end
-- How long a copy takes to train to its line's target: the
-- EXP still to get there, over its attacking stat (base + DV, the better of
-- Attack and Special of what it becomes by levelling - its damage, so how
-- fast it wins). Lower: faster. Past the target, or no level to train: 0.
-- A Lv 5 Poliwag with DV 15 against a Lv 9 one with DV 2 (to Lv 25):
-- 11600/80 = 145 against 11316/67 = 169 (Poliwhirl's Attack 65) - the
-- strong one is faster.
function M.train_cost(m, target)
    target = target or M.line_target(m.species)
    if not target then return 0 end
    local s = D and D.species and D.species[levelled_form(m.species)]
    local need = M.exp_at(m.species, target) - (m.exp or M.exp_at(m.species, m.level or 1))
    if need <= 0 then return 0 end
    if not (s and m.dvs) then return need / 58 end    -- (an average base 50 + DV 8)
    local b = s[1]
    local useAtk = b[2] >= b[5]
    local base = useAtk and b[2] or b[5]
    local dv = useAtk and ((m.dvs[1] or 0) >> 4) or ((m.dvs[2] or 0) & 15)
    return need / (base + dv)
end
-- How many levels a path trains through: its highest level step (a stone,
-- a trade or friendship: 0).
function M.path_levels(path)
    local best = 0
    for _, e in ipairs(path or {}) do
        if e[1] == "level" or e[1] == "stat" then
            local L = tonumber(e[2]) or 0
            if L > best then best = L end
        end
    end
    return best
end
-- The lines whose first shiny goes to the last form (a team job): the
-- catcher's (data/team.lua's STYLE_CATCHERS) and the HM slave's.
M.RESERVED_LINES = {
    {"CATERPIE", "METAPOD", "BUTTERFREE"},
    {"SENTRET", "FURRET"},
    {"KRABBY", "KINGLER"},
    {"SLOWPOKE", "SLOWBRO"},
}
-- prefer_evolve() -> {[fp] = true}: the copy that's the line's last form
-- before any other of its species - the headbutter (play sets it). nil: none.
M.prefer_evolve = nil
-- reserved() -> {[fp] = true}: team members whose job needs the form they
-- have - the second catcher (a Zubat at Lv 8-10; play sets it). Each is the copy of its species that stays as it is: never given an
-- evolution. nil: none.
M.reserved = nil
-- flag(name) -> whether that event flag is set (play sets it): a section's
-- locked maps (sections.lua) count only once theirs is. nil: all open.
M.flag = nil

-- Fishing and Headbutt. play sets these:
--   rod()          -> "old" / "good" / "super": the best rod owned, nil: none
--   has_water(map) -> a fishing spot there can be walked to
--   trees(map)     -> {rare = n, good = n, weak = n}: Headbutt trees there by
--                     kind (the trainer ID's: data/world.lua tree_kinds)
--   can_headbutt() -> someone in the party knows Headbutt (the headbutter)
--   swarm(map)     -> that map's swarm is on today: fishing (Ralph's
--                     Qwilfish, Route 32) or grass (Arnie's Yanma, Route 35;
--                     Anthony's Dunsparce, Dark Cave - D.wild_grass_swarm)
-- nil: that method's off.
M.rod, M.has_water, M.trees, M.can_headbutt, M.swarm = nil, nil, nil, nil, nil
-- swarm_possible(map) -> the swarm there can come at all (its caller's
-- number in the phone - his calls start it): only then are its own species
-- a form of the section - else Qwilfish would hold up Bugsy for good
-- (review, 2026-11-14). nil: never.
M.swarm_possible = nil
-- "Swarms take priority": the hunt goes to a swarm
-- on today first while it makes a needed species at least this many times
-- as common as its best spot without it - Qwilfish (only in the swarm),
-- Yanma (Route 35's 1% slot, 30% in the swarm: 30x). Not Magikarp or
-- Ditto, which the swarm barely changes.
M.SWARM_PRIORITY = 5
local function grass_pct(rows, sp)
    local p = 0
    for i, r in ipairs(rows or {}) do if r[2] == sp then p = p + (SLOTS[i] or 0) end end
    return p
end
local function fish_pct(rows, sp)
    local p = 0
    for _, r in ipairs(rows or {}) do if r[2] == sp then p = p + r[1] end end
    return p
end
-- How much commoner a swarm on map mp makes species sp: its % in the swarm's
-- table over its best % without the swarm - that map's own table and (o.spots,
-- a M.spots result) every other spot of the section not in a swarm. o.method
-- "walk" (grass) or "fish", o.rod (fishing), o.time (nil or "any": the best
-- of each). 0: not in the swarm; math.huge: met only in the swarm.
function M.swarm_factor(sp, mp, o)
    o = o or {}
    local method, rod = o.method or "walk", o.rod or "old"
    local sw, nm, pct
    if method == "fish" then
        local grp = D.fish_maps and D.fish_maps[mp]
        sw = grp and D.wild_fish_swarm and D.wild_fish_swarm[grp]
        sw = sw and sw[rod]
        nm = grp and D.wild_fish and D.wild_fish[grp]
        nm = nm and nm[rod]
        pct = fish_pct
    else
        sw = D.wild_grass_swarm and D.wild_grass_swarm[mp]
        nm = D.wild_grass and D.wild_grass[mp]
        pct = grass_pct
    end
    if not sw then return 0 end
    local times = (o.time and o.time ~= "any") and {o.time} or {"morn", "day", "nite"}
    local s, n = 0, 0
    for _, t in ipairs(times) do
        s = math.max(s, pct(sw[t], sp))
        n = math.max(n, nm and pct(nm[t], sp) or 0)
        for _, e in ipairs(o.spots and o.spots[sp] or {}) do
            local here = e.map == mp and (e.method or "walk") == method
            if e.kind ~= "swarm" and not here and (e.time == t or e.time == "any") then n = math.max(n, e.pct or 0) end
        end
    end
    if s <= 0 then return 0 end
    if n <= 0 then return math.huge end
    return s / n
end
-- Whether the hunt goes to a swarm spot first for species sp (spot: a
-- scored spot - map, method, rod; time; spots: M.spots(section)).
function M.swarm_priority(sp, spot, time, spots)
    return M.swarm_factor(sp, spot.map, {method = spot.method, rod = spot.rod, time = time, spots = spots}) >= M.SWARM_PRIORITY
end

-- One-time gifts, by data/soft_reset.lua's GIFTS key (a story step's
-- {gift = key}): the species it can be - the Odd Egg any of seven babies
-- (data/events/odd_eggs.asm). Got in the story (soft-reset until shiny),
-- never hunted. A section's gifts = {key, ...} (data/sections.lua).
M.GIFTS = {
    togepi = {175}, oddEgg = {172, 173, 174, 238, 240, 239, 236},
    eevee = {133}, shuckle = {213}, tyrogue = {236}, spearow = {21}, dratini = {147},
    sudowoodo = {185},       -- (a static battle - soft_reset.lua STATICS - one copy as a gift is)
    redGyarados = {130}, electrode1 = {101},   -- (section 7: the Red Gyarados; one of the Hideout's three Electrodes counts)
    -- (the starter: the one shiny copy, Totodile unless the owned one says
    -- otherwise - M.GIFT_FINAL)
    starter = {158, 152, 155},
}
-- Gifts shown only as their line's last form: never holding up
-- the gym - the story gets the starter before anything else.
M.GIFT_FINAL = {starter = true}
M.GIFT_LABEL = {togepi = "Togepi egg", oddEgg = "Odd Egg baby", eevee = "Eevee", shuckle = "Shuckle",
    tyrogue = "Tyrogue", spearow = "Spearow", dratini = "Dratini", sudowoodo = "Sudowoodo",
    redGyarados = "Red Gyarados", electrode1 = "Electrode", starter = "Starter"}
-- The Game Corners' prize Pokemon, by key (soft_reset.lua's PRIZES): a
-- section's prizes = {key, ...}. Bought and soft-reset for a shiny each - plan.prizes is the Game Corner's list, never the hunt's.
M.PRIZES = {abra = 63, cubone = 104, wobbuffet = 202, pikachu = 25, porygon = 137, larvitar = 246}
-- Gen 2's babies: egg groups EGG_NONE (data/pokemon/base_stats/*.asm) -
-- they never breed. A gift baby's one copy goes on to its first evolution,
-- which does: the baby itself comes later by breeding that one.
M.BABIES = {[172] = true, [173] = true, [174] = true, [175] = true, [236] = true, [238] = true, [239] = true, [240] = true}
local function line_has(base, sp)
    local seen = {}
    local function down(cur)
        if cur == sp then return true end
        if seen[cur] then return false end
        seen[cur] = true
        for _, e in ipairs(D.evos and D.evos[cur] or {}) do
            if e[1] ~= "trade" and down(e[3]) then return true end
        end
        return false
    end
    return down(base)
end
-- The DVs a gift always comes with: every shiny Odd Egg is `dn 2, 10, 10,
-- 10` (data/events/odd_eggs.asm, all 7) - bytes 0x2A, 0xAA.
M.GIFT_DVS = {oddEgg = {0x2A, 0xAA}}
-- A gift's copy among the owned: a shiny one - an egg too - of one of its
-- species' lines, not of a form the section's wild ones give (a wild shiny
-- Jigglypuff isn't the Odd Egg's Igglybuff). wild: {[species] = true};
-- dvs (optional, M.GIFT_DVS[key]): a copy with exactly these DVs first (a
-- wild shiny Pikachu or Magmar in the party isn't the Odd Egg's baby -
-- review, 2026-11-15; still 1 in 8 of wild shinies share them: then the
-- first such one, party first), else any copy as before.
-- Returns the gift's species it came as and the copy, or nil.
function M.gift_copy(list, owned, opts, wild, dvs)
    local function find(byDvs)
        for _, m in ipairs(owned or {}) do
            local shiny = m.realShiny
            if shiny == nil then shiny = m.shiny end
            local dvOk = not byDvs or (m.dvs and m.dvs[1] == byDvs[1] and m.dvs[2] == byDvs[2])
            if dvOk and (shiny or (opts and opts.allShiny)) and not (wild and wild[m.species]) then
                for _, base in ipairs(list) do
                    if line_has(base, m.species) then return base, m end
                end
            end
        end
        return nil
    end
    if dvs then
        local base, m = find(dvs)
        if base then return base, m end
    end
    return find(nil)
end
-- Whether a species is met only in a swarm with this rod (Qwilfish on the
-- Old Rod): the hunt goes for a swarm day only while one of these is needed.
function M.swarm_only(sp, rod)
    if not (D.wild_fish_swarm and D.wild_fish) then return false end
    for grp, sw in pairs(D.wild_fish_swarm) do
        local inSwarm, inNormal = false, false
        for _, t in ipairs({"morn", "day", "nite"}) do
            for _, r in ipairs(sw[rod] and sw[rod][t] or {}) do if r[2] == sp then inSwarm = true end end
            local n = D.wild_fish[grp] and D.wild_fish[grp][rod]
            for _, r in ipairs(n and n[t] or {}) do if r[2] == sp then inNormal = true end end
        end
        if inSwarm and not inNormal then return true end
    end
    return false
end
-- A tree's encounter chance by kind (GetTreeMon: rare 80%, good 50%, weak
-- 10%); the % of bites a cast gets (fish.asm: 50 percent + 1 = 128/256).
M.TREE_RATE = {rare = 80, good = 50, weak = 10}
M.FISH_RATE = 50
-- (Rock Smash: a battle 40% of smashes; TreeMonSet_Rock - species, Lv 15)
M.ROCK_RATE = 40
M.ROCK_SET = {{90, 98}, {10, 213}}     -- Krabby, Shuckle
M.can_smash, M.rocks = nil, nil       -- (play: Rock Smash known; world: rocks on a map)
-- M.smash_ever() -> false once Rock Smash is gone for good (its TM, a
-- one-time gift, taken and taught, and nobody owned knows it any more):
-- the rock spots aren't counted even as "potential" then - the Gold catch
-- test, 2026-12-15: 11 hours after a Shuckle no one could smash for. nil:
-- always possible (play sets it).
M.smash_ever = nil
M.can_surf = nil                      -- (play: Surf can be used - the Fog Badge and a SURF user)

-- Where each species can be met in a section: {[species] = {{map, time, pct, rate, method, kind, rod}, ...}}.
-- method: "walk" (grass, cave floors), "surf", "fish", "headbutt"; kind: a
-- tree's ("rare"/"good"/"weak"), or "swarm" (fishing or grass: the swarm's
-- table); rod: the rod a fishing spot uses.
-- Fishing and Headbutt also count an earlier section's maps (section.fishMaps,
-- section.treeMaps): a rod or Headbutt opens their water and trees too.
-- potential: what the section WILL have - its rod (section.rod) and Headbutt
-- even before the bot has them: the forms it needs (M.forms - a tree
-- Pokemon still holds up the gym while the headbutter trains); without it,
-- only what can be hunted now (the hunt's spots).
function M.spots(section, potential)
    Budget.check()
    local out = {}
    -- (rate: the % of steps that meet a wild one there - a tower's 2%
    -- against the grass' 10% - data/hunt.lua counts encounters per step;
    -- fishing and trees: the % of casts / Headbutts that meet one)
    local function add(sp, mp, t, pct, rate, method, kind, rod)
        out[sp] = out[sp] or {}
        out[sp][#out[sp] + 1] = {map = mp, time = t, pct = pct, rate = rate, method = method or "walk", kind = kind, rod = rod}
    end
    local function locked(mp)
        local lock = section.locked and section.locked[mp]
        return lock and M.flag and not M.flag(lock)
    end
    local methods = section.methods or {}
    -- Fishing: the best rod's table, each time of day (the Good and Super
    -- Rods' differ at night), where a fishing spot can be reached.
    local rod = methods.fish and M.rod and M.rod() or nil
    if potential and methods.fish then rod = rod or section.rod end
    if rod and D.wild_fish and D.fish_maps then
        for _, mp in ipairs(section.fishMaps or section.maps) do
            local grp = D.fish_maps[mp]
            -- (the swarm's table only in the hunt's own view, as the grass
            -- swarm's below - review, 2026-11-15)
            local swarmOn = (M.swarm and M.swarm(mp)) and true or false
            local swarm = not potential and swarmOn and D.wild_fish_swarm and D.wild_fish_swarm[grp]
            local tab = swarm or (grp and D.wild_fish[grp])
            local rows = tab and tab[rod]
            if rows and not locked(mp) and (not M.has_water or M.has_water(mp)) then
                for _, t in ipairs({"morn", "day", "nite"}) do
                    local tally = {}
                    for _, r in ipairs(rows[t] or {}) do if r[2] and r[2] > 0 then tally[r[2]] = (tally[r[2]] or 0) + r[1] end end
                    for sp, pct in pairs(tally) do add(sp, mp, t, pct, (D.fish_bite and D.fish_bite[grp]) or M.FISH_RATE, "fish", swarm and "swarm" or nil, rod) end
                end
            end
            -- (a swarm's own species - Ralph's Qwilfish: a form of the
            -- section too, though it's only there on a swarm day)
            local sw = potential and not swarm and grp and D.wild_fish_swarm and D.wild_fish_swarm[grp] or nil
            if sw and not (swarmOn or (M.swarm_possible and M.swarm_possible(mp))) then sw = nil end
            if sw and sw[rod] and not locked(mp) and (not M.has_water or M.has_water(mp)) then
                local normal = {}
                for _, t in ipairs({"morn", "day", "nite"}) do
                    for _, r in ipairs(rows and rows[t] or {}) do normal[r[2]] = true end
                end
                for _, t in ipairs({"morn", "day", "nite"}) do
                    local tally = {}
                    for _, r in ipairs(sw[rod][t] or {}) do
                        if r[2] and r[2] > 0 and not normal[r[2]] then tally[r[2]] = (tally[r[2]] or 0) + r[1] end
                    end
                    for sp, pct in pairs(tally) do add(sp, mp, t, pct, M.FISH_RATE, "fish", "swarm", rod) end
                end
            end
        end
    end
    -- Headbutt trees: a rare tree its rare table at 80%, a good one the
    -- common table at 50% (a weak one: the same table at 10% - only where
    -- there's no good one). No time of day for trees.
    if methods.headbutt and (potential or (M.can_headbutt and M.can_headbutt())) and D.wild_tree and D.tree_maps then
        for _, mp in ipairs(section.treeMaps or section.maps) do
            local set = D.tree_maps[mp]
            local tab = set and D.wild_tree[set]
            local kinds = tab and not locked(mp) and M.trees and M.trees(mp) or nil
            if kinds then
                local function tree(kind, rows)
                    local tally = {}
                    for _, r in ipairs(rows or {}) do tally[r[2]] = (tally[r[2]] or 0) + r[1] end
                    for sp, pct in pairs(tally) do add(sp, mp, "any", pct, M.TREE_RATE[kind], "headbutt", kind) end
                end
                if (kinds.rare or 0) > 0 then tree("rare", tab.rare) end
                if (kinds.good or 0) > 0 then tree("good", tab.common)
                elseif (kinds.weak or 0) > 0 then tree("weak", tab.common) end
            end
        end
    end
    -- Surf water on maps whose grass isn't the section's (section.surfMaps,
    -- section 5 on): their water table only (section.maps' water is below)
    if methods.surf and section.surfMaps and (potential or not M.can_surf or M.can_surf()) then
        for _, mp in ipairs(section.surfMaps) do
            local w = D.wild_water[mp]
            if w and not locked(mp) then
                local tally = {}
                for i, slot in ipairs(w.mons) do tally[slot[2]] = (tally[slot[2]] or 0) + WATER[i] end
                for sp, pct in pairs(tally) do add(sp, mp, "any", pct, w.rate, "surf") end
            end
        end
    end
    -- Rock Smash (section 4 on - docs/section4_draft.md piece C): the rocks on
    -- a RockMonMaps map (engine/events/treemons.asm RockMonEncounter: a
    -- battle 40% of smashes, TreeMonSet_Rock - Krabby 90%, Shuckle 10%,
    -- Lv 15; not in battle_data's wild_tree). Only maps with rocks to smash
    -- (M.rocks(mp) > 0 - world.lua; Slowpoke Well B1F has none).
    if methods.rocksmash and ((potential and (not M.smash_ever or M.smash_ever())) or (M.can_smash and M.can_smash())) and D.rock_maps then
        for _, mp in ipairs(section.rockMaps or {}) do
            if D.rock_maps[mp] and not locked(mp) and (not M.rocks or M.rocks(mp) > 0) then
                for _, r in ipairs(M.ROCK_SET) do add(r[2], mp, "any", r[1], M.ROCK_RATE, "rocksmash") end
            end
        end
    end
    for _, mp in ipairs(section.maps) do
        Budget.check()
        -- (a map whose wild ones need a flag first - the Inner Chamber's
        -- Unown, a puzzle solved: left out until M.flag says it's set)
        local lock = section.locked and section.locked[mp]
        local g = D.wild_grass[mp]
        local swg = D.wild_grass_swarm and D.wild_grass_swarm[mp]
        if lock and M.flag and not M.flag(lock) then g = nil; swg = nil; mp = "-" end
        -- (a grass swarm on today - Arnie's Yanma: its table instead of the
        -- map's own, at its own rate - the game's _SwarmWildmonCheck)
        -- (only in the hunt's own view: planning ahead keeps the map's table
        -- and adds the swarm's own species below - review, 2026-11-15: on a
        -- Yanma day section 3 lost Growlithe and Arcanine as forms, on a
        -- Dunsparce day section 1 its Teddiursa keeper)
        local swarmOn = (g and swg and M.swarm and M.swarm(mp)) and true or false
        local normal = g
        local useSwarm = swarmOn and not potential
        if useSwarm then g = swg end
        if g and section.methods.walk then
            for ti, t in ipairs({"morn", "day", "nite"}) do
                local tally = {}
                for i, slot in ipairs(g[t]) do tally[slot[2]] = (tally[slot[2]] or 0) + SLOTS[i] end
                for sp, pct in pairs(tally) do add(sp, mp, t, pct, g.rates and g.rates[ti], nil, useSwarm and "swarm" or nil) end
            end
        end
        -- (the grass swarm's own species - not in the map's table - are
        -- forms too once its caller is in the phone, as the fishing one's;
        -- on a swarm day too - the same forms whatever the day)
        if potential and swg and normal and section.methods.walk
            and (swarmOn or (M.swarm_possible and M.swarm_possible(mp))) then
            local inNormal = {}
            for _, t in ipairs({"morn", "day", "nite"}) do
                for _, slot in ipairs(normal[t] or {}) do inNormal[slot[2]] = true end
            end
            for ti, t in ipairs({"morn", "day", "nite"}) do
                local tally = {}
                for i, slot in ipairs(swg[t] or {}) do
                    if not inNormal[slot[2]] then tally[slot[2]] = (tally[slot[2]] or 0) + SLOTS[i] end
                end
                for sp, pct in pairs(tally) do add(sp, mp, t, pct, swg.rates and swg.rates[ti], nil, "swarm") end
            end
        end
        local w = D.wild_water[mp]
        -- (Surf, section 5 on: its own method - the hunt paces on the water;
        -- only once Surf can be used, or when planning ahead)
        if w and section.methods.surf and (potential or not M.can_surf or M.can_surf()) then
            local tally = {}
            for i, slot in ipairs(w.mons) do tally[slot[2]] = (tally[slot[2]] or 0) + WATER[i] end
            for sp, pct in pairs(tally) do add(sp, mp, "any", pct, w.rate, "surf") end
        end
    end
    return out
end

-- An evolution step's wording and whether it holds up the gym.
local function how(e)
    local kind, param = e[1], e[2]
    if kind == "level" then return "Lv " .. param, true end
    if kind == "happiness" then return "friendship" .. (param == "TR_MORNDAY" and " (day)" or param == "TR_NITE" and " (night)" or ""), true end
    if kind == "stat" then return "Lv " .. param .. " (by stats)", true end
    if kind == "item" then return param:gsub("_", " "):lower(), false end
    return kind, false
end
M.how = how

-- An evolved form met here is evolved from a pre-evolution met here at
-- least this many times as often, not hunted itself.
-- Only by level, friendship or stats - a form that needs a stone is still
-- caught. nil: every form met here is caught as itself.
M.EVOLVE_RATIO = 2

-- The forms a section needs: {[species] = {species, catchable, met, from,
-- path = {edges from `from`}, blocking}}. met: seen in the wild here.
-- catchable: hunted as itself - met here and not much rarer than a
-- pre-evolution met here (M.EVOLVE_RATIO). The rest come from `from`: the
-- commonest pre-evolution met here for a met form, else the shortest way.
-- Gifts and prizes (section.gifts / section.prizes): their lines too -
-- gift = key or prize = key on those forms (see add_gifts below); owned
-- (optional): to tell which baby the Odd Egg was.
function M.forms(section, owned, opts)
    Budget.check()
    local spots = M.spots(section, true)
    local best = {}
    for sp, list in pairs(spots) do
        local b = 0
        for _, e in ipairs(list) do if e.pct > b then b = e.pct end end
        best[sp] = b
    end
    local function blockingPath(p)
        for _, x in ipairs(p) do local _, b = how(x); if not b then return false end end
        return true
    end
    -- (a line's commonest form is never much rarer than another, so a line
    -- always keeps something to catch)
    local evolveIt = {}
    if M.EVOLVE_RATIO then
        for sp in pairs(spots) do
            Budget.check()
            local function down(cur, path)
                for _, e in ipairs(D.evos[cur] or {}) do
                    if e[1] ~= "trade" then
                        local p = {}
                        for _, x in ipairs(path) do p[#p + 1] = x end
                        p[#p + 1] = e
                        if blockingPath(p) then
                            local into = e[3]
                            if spots[into] and into ~= sp and best[sp] >= M.EVOLVE_RATIO * best[into] then evolveIt[into] = true end
                            down(into, p)
                        end
                    end
                end
            end
            down(sp, {})
        end
    end
    local forms = {}
    for sp in pairs(spots) do forms[sp] = {species = sp, catchable = not evolveIt[sp], met = true, from = sp, path = {}, blocking = true} end
    local function walk(sp, from, path)
        for _, e in ipairs(D.evos[sp] or {}) do
            if e[1] ~= "trade" then
                local into = e[3]
                local p = {}
                for _, x in ipairs(path) do p[#p + 1] = x end
                p[#p + 1] = e
                local f = forms[into]
                local blocking = blockingPath(p)
                local better
                if not f then better = true
                elseif f.catchable then better = false
                elseif f.met then
                    -- (met here, evolved instead: by level etc. only, from the commonest one)
                    better = blocking and (f.from == into or best[from] > best[f.from] or (best[from] == best[f.from] and #p < #f.path))
                else better = #p < #f.path end
                if better then
                    forms[into] = {species = into, catchable = false, met = f and f.met or nil, from = from, path = p, blocking = blocking}
                    walk(into, from, p)
                end
            end
        end
    end
    for sp in pairs(spots) do
        Budget.check()
        if not evolveIt[sp] then walk(sp, sp, {}) end
    end
    M.add_gifts(section, forms, owned, opts)
    return forms, spots
end

-- The section's one-time Pokemon as forms, added to
-- forms (M.forms') - never hunted; a form the wild ones give stays theirs.
--  - prizes (section.prizes): got as itself from the Game Corner
--    (catchable, prize = key), its line evolved as usual. They hold up the
--    gym only with section.prizesBlock (the Game Corner routine buys them
--    before the gym). Abra is wild too: its forms just get prize = key.
--  - gifts (section.gifts): ONE copy (the story step soft-resets it till
--    shiny - once the step's done it's owned, so the gift holds up the
--    gym). That copy fills the line's top form (giftTop): a baby's first
--    evolution - babies never breed, the evolved one breeds the baby later
--    (Togepi -> Togetic by friendship; Pichu -> Pikachu); else the species
--    as given. The line's other forms are breed = true: shown, never
--    holding up the gym.
--  - the Odd Egg: any of seven babies - which one shows only once it's
--    owned (M.gift_copy); till then one placeholder form "Odd Egg baby"
--    (species: the first baby, anyOf = all seven), done by any of them.
--    The other babies come by breeding later (not in this section).
local function blocking_path(p)
    for _, x in ipairs(p) do local _, b = how(x); if not b then return false end end
    return true
end
function M.add_gifts(section, forms, owned, opts)
    if not (section.gifts or section.prizes) then return forms end
    local wild = {}
    for sp in pairs(forms) do wild[sp] = true end
    -- (the base and every form it evolves into, but trades; tag's fields on each)
    local function line_add(base, tag, blockBase)
        local function down(cur, path)
            for _, e in ipairs(D.evos[cur] or {}) do
                if e[1] ~= "trade" and not forms[e[3]] then
                    local p = {}
                    for _, x in ipairs(path) do p[#p + 1] = x end
                    p[#p + 1] = e
                    local f = {species = e[3], catchable = false, from = base, path = p, blocking = blockBase and blocking_path(p)}
                    for k, v in pairs(tag) do f[k] = v end
                    forms[e[3]] = f
                    down(e[3], p)
                end
            end
        end
        down(base, {})
    end
    local prizeBlock = section.prizesBlock == true
    for _, key in ipairs(section.prizes or {}) do
        local sp = M.PRIZES[key]
        if sp and forms[sp] then
            forms[sp].prize = key
        elseif sp then
            forms[sp] = {species = sp, catchable = true, from = sp, path = {}, blocking = prizeBlock, prize = key}
            line_add(sp, {prize = key}, prizeBlock)
        end
    end
    for _, key in ipairs(section.gifts or {}) do
        local list = M.GIFTS[key]
        if list and M.GIFT_FINAL[key] then
            -- (only the last form: the owned copy's line, else the first)
            local base = M.gift_copy(list, owned, opts, wild) or list[1]
            local cur, p = base, {}
            while true do
                local nx = nil
                for _, e in ipairs(D.evos[cur] or {}) do if e[1] ~= "trade" then nx = e; break end end
                if not nx then break end
                p[#p + 1] = nx
                cur = nx[3]
            end
            if not wild[cur] and not forms[cur] then
                forms[cur] = {species = cur, catchable = false, from = base, path = p, blocking = false, gift = key, giftTop = true}
            end
        elseif list then
            local base, copy = M.gift_copy(list, owned, opts, wild, M.GIFT_DVS[key])
            if not base and #list == 1 then base = list[1] end
            if base and not wild[base] then
                forms[base] = forms[base] or {species = base, catchable = false, from = base, path = {}, blocking = false, gift = key, breed = true}
                line_add(base, {gift = key, breed = true}, false)
                local top = forms[base]
                if M.BABIES[base] then
                    local edges = {}
                    for _, e in ipairs(D.evos[base] or {}) do
                        local f = forms[e[3]]
                        if e[1] ~= "trade" and select(2, how(e)) and f and f.gift == key then edges[#edges + 1] = e end
                    end
                    local e = edges[1]
                    -- (Tyrogue's three: by stats at Lv 20 - evos_attacks.asm's
                    -- order ATK_LT_DEF Hitmonchan, ATK_GT_DEF Hitmonlee,
                    -- ATK_EQ_DEF Hitmontop; base Attack = Defense, so the
                    -- DVs decide: the shiny Odd Egg's 2 < 10 makes Hitmonchan)
                    if #edges == 3 and copy and copy.dvs then
                        local atk, def = (copy.dvs[1] or 0) >> 4, (copy.dvs[1] or 0) & 15
                        e = edges[atk < def and 1 or atk > def and 2 or 3]
                    end
                    if e then top = forms[e[3]] end
                end
                if top.gift == key then top.giftTop, top.blocking, top.breed = true, true, nil end
            elseif not base and not forms[list[1]] then
                forms[list[1]] = {species = list[1], catchable = false, from = list[1], path = {}, blocking = true,
                    gift = key, giftTop = true, anyOf = list, label = M.GIFT_LABEL[key]}
            end
        end
    end
    return forms
end

-- What's still needed. owned: {{key, species, shiny, level, egg}, ...}.
local inPrior = setmetatable({}, {__mode = "k"})
function M.plan(section, owned, opts)
    opts = opts or {}
    local forms, spots = M.forms(section, owned, opts)
    local list = {}
    for _, f in pairs(forms) do list[#list + 1] = f end
    table.sort(list, function(a, b) return a.species < b.species end)
    local skipped = {}
    if opts.allShiny and M.TEST_FORMS and #list > M.TEST_FORMS then
        local byRoot, roots = {}, {}
        for _, f in ipairs(list) do
            local r = f.from or f.species
            if not byRoot[r] then byRoot[r] = {}; roots[#roots + 1] = r end
            table.insert(byRoot[r], f)
        end
        local reservedName = {}
        for _, line in ipairs(M.RESERVED_LINES) do for _, n in ipairs(line) do reservedName[n] = true end end
        local function first(r)
            for _, f in ipairs(byRoot[r]) do
                if f.gift or reservedName[tostring(Names[f.species] or ""):upper()] then return true end
            end
            return false
        end
        table.sort(roots, function(a, b)
            local fa, fb = first(a), first(b)
            if fa ~= fb then return fa end
            return a < b
        end)
        local keep, n = {}, 0
        for _, r in ipairs(roots) do
            -- (the team's and the gifts' lines on top: they're often had
            -- already, and the cap is for testing new catches - Morty's
            -- section caught nothing, 2026-12-13)
            if first(r) then
                for _, f in ipairs(byRoot[r]) do keep[f] = true end
            elseif n == 0 or n + #byRoot[r] <= M.TEST_FORMS then
                for _, f in ipairs(byRoot[r]) do keep[f] = true end
                n = n + #byRoot[r]
            end
        end
        local kept = {}
        for _, f in ipairs(list) do
            if keep[f] then kept[#kept + 1] = f else skipped[f.species] = true; skipped[f.from or f.species] = true end
        end
        list = kept
    end
    -- The owned shinies, by species, not yet given a part.
    local pool = {}
    local keys = {}
    for _, m in ipairs(owned) do
        -- (the testing switch makes regular Pokemon "shiny" for the team -
        -- collection.lua keeps the truth in realShiny: only that counts here,
        -- unless opts.allShiny says otherwise)
        local shiny = m.realShiny
        if shiny == nil then shiny = m.shiny end
        if not m.egg and (shiny or opts.allShiny) then
            pool[m.species] = pool[m.species] or {}
            table.insert(pool[m.species], m)
        end
    end
    -- (the same copy keeps the same part as long as nothing changes: by
    -- how long it takes to train (M.train_cost - the EXP still to get, over
    -- its attacking stat), then how far it is (M.train_level), then who it
    -- is (fp) - the SLOWEST stays as it is, the FASTEST spare gets the way
    -- with the most levels to train)
    local reserved = M.reserved and M.reserved() or {}
    local prefer = M.prefer_evolve and M.prefer_evolve() or {}
    for sp, l in pairs(pool) do
        Budget.check()
        local target = M.line_target(sp)
        local happy = M.happiness_ahead(sp)
        for _, m in ipairs(l) do m._cost = M.train_cost(m, target) end
        table.sort(l, function(a, b)
            -- (a reserved one first: it's the one that stays - take(sp))
            local ra, rb = reserved[a.fp or ""] == true, reserved[b.fp or ""] == true
            if ra ~= rb then return ra end
            -- (the preferred one last: the one taken to evolve - the
            -- headbutter becomes the Slowbro, even if another is further)
            local pa, pb = prefer[a.fp or ""] == true, prefer[b.fp or ""] == true
            if pa ~= pb then return pb end
            local ha, hb = a.happiness or 0, b.happiness or 0
            if happy and (ha >= M.FRIENDSHIP) ~= (hb >= M.FRIENDSHIP) then return hb >= M.FRIENDSHIP end
            if a._cost ~= b._cost then return a._cost > b._cost end
            if happy and ha ~= hb then return ha < hb end
            local ta, tb = M.train_level(a), M.train_level(b)
            if ta ~= tb then return ta < tb end
            return tostring(a.fp or a.key) < tostring(b.fp or b.key)
        end)
        for _, m in ipairs(l) do m._cost = nil end
    end
    local function take(sp, highest)
        local l = pool[sp]
        if not l or #l == 0 then return nil end
        -- (a reserved one is never taken to evolve: only as the one that stays)
        if highest and reserved[l[#l].fp or ""] then return nil end
        return table.remove(l, highest and #l or 1)
    end
    -- 0. the team's lines (M.RESERVED_LINES - the catcher's, the HM
    -- slave's): the last form here does the job, so a shiny of the line
    -- goes to that one first - the most evolved, highest level - not to
    -- the copy that stays. Later
    -- ones fill the rest.
    for _, line in ipairs(M.RESERVED_LINES) do
        local lineSet = {}
        for _, n in ipairs(line) do lineSet[n] = true end
        local top = nil
        Budget.check()
        for _, f in ipairs(list) do
            if lineSet[tostring(Names[f.species] or ""):upper()] and (not top or #f.path > #top.path) then top = f end
        end
        if top and not top.evolveFrom and not (pool[top.species] and #pool[top.species] > 0) and #top.path > 0 then
            local chain = {top.from}
            for _, e in ipairs(top.path) do chain[#chain + 1] = e[3] end
            for i = #chain - 1, 1, -1 do
                local m = take(chain[i], true)
                if m then
                    top.evolveFrom = m
                    top.evolvePath = {}
                    for k = i, #top.path do top.evolvePath[#top.evolvePath + 1] = top.path[k] end
                    break
                end
            end
        end
    end
    -- 0b. a gift's one copy (M.add_gifts): to its top form - as it is, or
    -- evolved into it (Togepi -> Togetic); still an egg: f.egg (it counts,
    -- like a catch the instant it's had - the evolution waits for the hatch)
    local eggs = {}
    for _, m in ipairs(owned) do
        local shiny = m.realShiny
        if shiny == nil then shiny = m.shiny end
        if m.egg and (shiny or opts.allShiny) then eggs[#eggs + 1] = m end
    end
    for _, f in ipairs(list) do
        if f.giftTop and not f.anyOf then
            local chain = {f.from}
            for _, e in ipairs(f.path) do chain[#chain + 1] = e[3] end
            local m = take(f.species)
            if m then f.have = m end
            for i = #chain - 1, 1, -1 do
                if m then break end
                m = take(chain[i], true)
                if m then
                    f.evolveFrom = m
                    f.evolvePath = {}
                    for k = i, #f.path do f.evolvePath[#f.evolvePath + 1] = f.path[k] end
                end
            end
            for k = 1, #eggs do
                if m then break end
                for _, sp in ipairs(chain) do
                    if eggs[k].species == sp then m = table.remove(eggs, k); f.egg = m; break end
                end
            end
        end
    end
    -- 1. each form: one of its own species (the lowest level - it stays)
    for _, f in ipairs(list) do if not f.evolveFrom and not f.have and not f.egg then f.have = take(f.species) end end
    -- 2. a form not met here and not had: a spare further down its line to
    -- evolve - the ways with the most levels to train first (a stone step
    -- trains none), so they get the fastest spares; on a tie the one that
    -- holds up the gym first (Poliwhirl at Lv 25 before Poliwrath, the same
    -- Lv 25 and then a Water Stone), then the longer way
    -- Lines against lines that way; inside a line its forms in evolution
    -- order
    Budget.check()
    local byPath, lineOf, line = {}, {}, {}
    for _, f in ipairs(list) do
        byPath[#byPath + 1] = f
        local root = f.from or f.species
        lineOf[f] = root
        local L = line[root] or {levels = 0, blocking = false, steps = 0}
        line[root] = L
        L.levels = math.max(L.levels, M.path_levels(f.path))
        L.blocking = L.blocking or f.blocking == true
        L.steps = math.max(L.steps, #(f.path or {}))
    end
    table.sort(byPath, function(a, b)
        local ra, rb = lineOf[a], lineOf[b]
        if ra ~= rb then
            local A, B = line[ra], line[rb]
            if A.levels ~= B.levels then return A.levels > B.levels end
            if A.blocking ~= B.blocking then return A.blocking end
            if A.steps ~= B.steps then return A.steps > B.steps end
            return ra < rb
        end
        if #a.path ~= #b.path then return #a.path < #b.path end
        return a.species < b.species
    end)
    Budget.check()
    for _, f in ipairs(byPath) do
        if not f.have and not f.catchable and not f.egg and not f.anyOf then
            local chain = {f.from}
            for _, e in ipairs(f.path) do chain[#chain + 1] = e[3] end
            for i = #chain - 1, 1, -1 do        -- (the most evolved spare first, its highest level)
                local m = take(chain[i], true)
                if m then
                    f.evolveFrom = m
                    f.evolvePath = {}
                    for k = i, #f.path do f.evolvePath[#f.evolvePath + 1] = f.path[k] end
                    break
                end
            end
        end
    end
    -- 3. the rest: catch one (more) of where it comes from - but a gift's
    -- form (the story gives it, the rest come by breeding) and a prize's
    -- (the Game Corner's list, plan.prizes - unless it's wild too and the
    -- prizes don't hold up the gym: Abra is then hunted as before)
    local prizeOf = {}
    for _, key in ipairs(section.prizes or {}) do if M.PRIZES[key] then prizeOf[M.PRIZES[key]] = key end end
    local prize, prizeOrder = {}, {}
    local catch, catchOrder = {}, {}
    for _, f in ipairs(list) do
        local sp = f.catchable and f.species or f.from
        if f.have or f.evolveFrom or f.egg or f.gift then
            -- (had, or not got by catching)
        elseif sp and prizeOf[sp] and (section.prizesBlock or not spots[sp]) then
            if not prize[sp] then
                prize[sp] = {species = sp, key = prizeOf[sp], need = 0, later = 0, blocking = false, forms = {}}
                prizeOrder[#prizeOrder + 1] = prize[sp]
            end
            prize[sp].need = prize[sp].need + 1
            if f.blocking then prize[sp].blocking = true else prize[sp].later = prize[sp].later + 1 end
            prize[sp].forms[#prize[sp].forms + 1] = f.species
            f.toPrize = sp
        else
            if not catch[sp] then
                catch[sp] = {species = sp, need = 0, later = 0, blocking = false, spots = spots[sp], forms = {}}
                catchOrder[#catchOrder + 1] = catch[sp]
            end
            catch[sp].need = catch[sp].need + 1
            if f.blocking then catch[sp].blocking = true
            else catch[sp].later = catch[sp].later + 1 end
            catch[sp].forms[#catch[sp].forms + 1] = f.species
            f.toCatch = sp
        end
    end
    Budget.check()
    -- The evolutions to do now (blocking) or once there's a stone.
    local evolve = {}
    for _, f in ipairs(list) do
        if f.evolveFrom then
            local steps, blocking = {}, true
            for _, e in ipairs(f.evolvePath) do
                local w, b = how(e)
                steps[#steps + 1] = w
                if not b then blocking = false end
            end
            evolve[#evolve + 1] = {key = f.evolveFrom.key, fp = f.evolveFrom.fp, level = f.evolveFrom.level, dvs = f.evolveFrom.dvs,
                otId = f.evolveFrom.otId, from = f.evolveFrom.species, to = f.species, how = table.concat(steps, ", then "),
                blocking = blocking, path = f.evolvePath}
        end
    end
    -- Done: every form that holds up the gym is had.
    local done, haveN, blockingN = true, 0, 0
    -- (a gift still an egg: counted had - not done till it's hatched)
    local gifts = {}
    for _, f in ipairs(list) do
        if f.have or f.egg then haveN = haveN + 1 end
        if f.blocking then
            blockingN = blockingN + 1
            if not f.have then done = false end
        end
        if f.giftTop then
            gifts[#gifts + 1] = {key = f.gift, label = f.label or M.GIFT_LABEL[f.gift], species = f.species, anyOf = f.anyOf,
                have = (f.have or f.evolveFrom or f.egg) and true or false, egg = f.egg and true or false,
                blocking = f.blocking and true or false}
        end
    end
    table.sort(catchOrder, function(a, b) return a.species < b.species end)
    table.sort(prizeOrder, function(a, b) return a.species < b.species end)
    table.sort(gifts, function(a, b) return a.species < b.species end)
    -- Keepers: each form's own copy, where it could still evolve - it must
    -- not (data/fighter.lua cancels its evolution with B). By fingerprint,
    -- then species: HOW MANY copies stay (M.stays) - twins (every DV the
    -- same, 1 in 8 for two shinies of a species, and Gen 2 has no ID
    -- number) share a fingerprint, and the one to evolve mustn't be held
    -- back with the one that stays.
    local keepers = {}
    for _, f in ipairs(list) do
        if f.have and D.evos[f.species] and #D.evos[f.species] > 0 then
            local k = f.have.fp or f.have.key
            keepers[k] = keepers[k] or {}
            keepers[k][f.species] = (keepers[k][f.species] or 0) + 1
        end
    end
    -- (the weakener never evolves, in any section - M.reserved: a safety net,
    -- it gets no EXP past its level anyway)
    for fp in pairs(reserved) do keepers[fp] = true end
    -- (and the earlier sections' keepers of forms this section doesn't
    -- have: section 1's only Ledyba, Spinarak or Sentret would evolve as a
    -- specialist trained for Bugsy, and section 1 is never planned again -
    -- review, 2026-11-14. M.prior_keepers(section, opts) -> keepers, set by play)
    -- (inside one: by coroutine - a background plan paused in it must not
    -- make the main thread's plan leave the earlier keepers out)
    local me = coroutine.running() or "main"
    if M.prior_keepers and not inPrior[me] then
        inPrior[me] = true
        local okP, prior = pcall(M.prior_keepers, section, opts)
        inPrior[me] = nil
        if okP and type(prior) == "table" then
            local here = {}
            for _, f in ipairs(list) do here[f.species] = true end
            for fp, t in pairs(prior) do
                if t == true then keepers[fp] = true
                elseif type(t) == "table" and keepers[fp] ~= true then
                    for sp, n in pairs(t) do
                        if not here[sp] then
                            keepers[fp] = keepers[fp] or {}
                            keepers[fp][sp] = math.max(keepers[fp][sp] or 0, n)
                        end
                    end
                end
            end
        end
    end
    -- Spares: the owned shinies no form took, by species.
    local spare = {}
    for sp, l in pairs(pool) do if #l > 0 then spare[sp] = #l end end
    -- (prizes: the Game Corner's list, {species, key, need, later, blocking,
    -- forms} like catch's; gifts: each gift's top form, {key, label,
    -- species, anyOf, have, egg} - the story's)
    return {forms = list, catch = catchOrder, evolve = evolve, done = done, have = haveN, total = #list, blockingTotal = blockingN,
        keepers = keepers, spare = spare, prizes = prizeOrder, gifts = gifts, skipped = skipped,
        -- (whose section: the overlay's SHINY DEX card title, 2026-11-20)
        leader = section.leader, name = section.name}
end

-- Is a shiny of species sp still needed? Yes while any section's plan
-- still has one to catch (need - the stone ones too); no once a section
-- knows the species (a form, or what a form comes from) and none needs it;
-- yes for a species no section knows yet (a later section's). The check
-- before only looked in the current section's catch list - a species with
-- every form owned isn't on it and was caught anyway: the 5th shiny
-- Geodude, 2026-11-15.
function M.shiny_needed(sections, owned, sp, opts)
    local known = false
    for _, s in ipairs(sections or {}) do
        local okP, p = pcall(M.plan, s, owned, opts)
        if okP and p then
            for _, c in ipairs(p.catch or {}) do
                if c.species == sp and (c.need or 0) > 0 then return true end
            end
            -- (a Game Corner prize met wild - a shiny Abra on Route 35: caught,
            -- one fewer to buy)
            for _, c in ipairs(p.prizes or {}) do
                if c.species == sp and (c.need or 0) > 0 then return true end
            end
            for _, f in ipairs(p.forms or {}) do
                if f.species == sp or f.from == sp then known = true end
            end
            if p.skipped and p.skipped[sp] then known = true end
        end
    end
    return not known
end

-- Whether the gym may be fought, past the hunt (plan.catch) and the
-- evolutions (plan.evolve) - review, 2026-11-15: play's gate never looked at
-- the prizes or the gifts, so a failed Game Corner run or an Odd Egg not yet
-- had went straight on to Whitney. plan: a M.plan result. Returns true, or
-- false, why (for the log), what ("prize" - a blocking prize still to buy,
-- plan.prizes' need; "gift" - a blocking gift not had yet, the story's
-- soft reset; "egg" - a gift still an egg, steps hatch it) and the entry
-- (plan.prizes' or plan.gifts').
function M.gym_ready(plan)
    if not plan then return false, "no plan" end
    for _, e in ipairs(plan.prizes or {}) do
        if e.blocking and (e.need or 0) - (e.later or 0) > 0 then
            return false, string.format("%d shiny %s still to get from the Game Corner", e.need - (e.later or 0), name(e.species)), "prize", e
        end
    end
    for _, g in ipairs(plan.gifts or {}) do
        if g.blocking ~= false then
            local what = g.anyOf and (g.label or "the gift") or name(g.species)
            if not g.have then return false, string.format("%s not got yet (the story's gift)", what), "gift", g end
            if g.egg then return false, string.format("%s is still an egg - it has to hatch first", what), "egg", g end
        end
    end
    return true
end

-- Whether a copy (fingerprint fp, species now) must stay as it is - not
-- evolve: keepers from M.plan; have: how many copies of that fingerprint
-- and species are owned now (this one too). One of two twins may evolve
-- when one is to stay; the last may not. (keepers[fp] == true: the old
-- form - every copy stays.)
function M.stays(keepers, fp, species, have)
    local k = keepers and fp and keepers[fp]
    if k == true then return true end
    if type(k) ~= "table" or not k[species] then return false end
    return (have or 1) <= k[species]
end

-- The section now: the first whose gym flag isn't set. flag(name) -> bool.
-- M.special[name]: a section's "gym" that's no event flag - RED_BEATEN:
-- Red's win survives no save (his script ends in the credits and a reset),
-- so story.lua's {red} writes this file with the save's trainer ID
-- (wPlayerID D47B, 2 bytes). M.read8: play sets it (State.read8).
M.RED_FILE = (script_dir or "") .. "play_red_beaten.txt"
M.read8 = nil
-- Lines are "ID:play minutes" (story.lua's remember_red): beaten only for
-- that ID at that play time or later, so an older save of the same game
-- fights Red again; an ID-only line (12-07 format) counts for nothing.
function M.player_id() return M.read8 and (M.read8(0xD47B) * 256 + M.read8(0xD47C)) or nil end
function M.play_minutes() return M.read8 and ((M.read8(0xD4C4) * 256 + M.read8(0xD4C5)) * 60 + M.read8(0xD4C6)) or nil end
function M.red_beaten()
    local id, now = M.player_id(), M.play_minutes()
    local f = id and now and io.open(M.RED_FILE, "r")
    if not f then return false end
    local t = f:read("*a") or ""
    f:close()
    for i, m in t:gmatch("(%d+):(%d+)") do
        if tonumber(i) == id and tonumber(m) <= now then return true end
    end
    return false
end
M.special = {RED_BEATEN = function() return M.red_beaten() end}
function M.current(sections, flag)
    for i, s in ipairs(sections) do
        local sp = M.special[s.gym]
        local done
        if sp then done = sp() else done = flag(s.gym) end
        if not done then return s, i end
    end
    return nil
end

-- A summary for the log.
function M.describe(section, p)
    local lines = {}
    lines[#lines + 1] = string.format("%s: %d of %d forms (%d hold up %s).", section.name, p.have, p.total, p.blockingTotal, section.leader or "the gym")
    local c = {}
    for _, e in ipairs(p.catch) do
        if e.need > 0 then
            c[#c + 1] = string.format("%s x%d%s", name(e.species), e.need,
                e.later > 0 and string.format(" (%d evolves once there's the stone)", e.later) or "")
        end
    end
    if #c > 0 then lines[#lines + 1] = "To catch shiny: " .. table.concat(c, ", ") .. "." end
    local pz = {}
    for _, e in ipairs(p.prizes or {}) do
        if e.need > 0 then pz[#pz + 1] = string.format("%s x%d%s", name(e.species), e.need, e.blocking and "" or " (not holding up the gym)") end
    end
    if #pz > 0 then lines[#lines + 1] = "From the Game Corner, shiny: " .. table.concat(pz, ", ") .. "." end
    local gf = {}
    for _, g in ipairs(p.gifts or {}) do
        if not g.have then gf[#gf + 1] = g.anyOf and (g.label or "a gift") or name(g.species) end
    end
    if #gf > 0 then lines[#lines + 1] = "Gifts still to get: " .. table.concat(gf, ", ") .. "." end
    local ev = {}
    for _, e in ipairs(p.evolve) do
        ev[#ev + 1] = string.format("%s -> %s (%s)%s", name(e.from), name(e.to), e.how, e.blocking and "" or " (once there's the stone)")
    end
    if #ev > 0 then lines[#lines + 1] = "To evolve: " .. table.concat(ev, "; ") .. "." end
    return lines
end

return M
