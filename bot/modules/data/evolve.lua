-- evolve.lua (lives in modules/data/)
-- The section's evolutions before the gym:
-- every form data/goals.lua says is made by evolving a spare copy - level
-- and friendship ones before the gym (stone ones once there's the stone,
-- not here yet; trade ones are left out).
--
-- One copy at a time: fetched from the current PC box if it's there (at the
-- nearest Pokemon Center, data/teamer.lua's keep list), put in front, and
-- trained in the section's grass with the most EXP (the highest wild levels
-- at this time of day) - switch-training: it leads, a teammate who can win
-- comes in, both share the EXP (data/fighter.lua). It evolves on the
-- level-up that does it; the keepers (the copy of each form that stays)
-- have theirs stopped with B (fighter.no_evolve). Friendship (Crobat): the
-- level-ups and the steps raise it; it evolves on a level-up at 220+.
--
-- M.training_spot is a plain function on tables, tested offline.

local M = {}

local D, World, State, Walker, Goals, C, PC, Teamer, Fighter
local log = print
M.PACES = 40         -- paces between re-plans
M.joey = nil         -- data/joey.lua (set by play): his rematches while evolving too
M.FRIENDSHIP = 220
-- side_trip(time) -> nil, or why to stop; and true when a trip was made:
-- data/hunt.lua's contract (play sets both to the same - the Bug-Catching
-- Contest), called first thing each round here too (every M.PACES paces) -
-- review, 2026-11-15: contest days were skipped during long evolve phases
-- (Marowak at Lv 28, Togetic by friendship). nil: none.
M.side_trip = nil
M.TRIPS_IN_A_ROW = 3

function M.setup(battleData, world, state, walker, goals, collection, pc, teamer, fighter, logger)
    D, World, State, Walker, Goals, C, PC, Teamer, Fighter = battleData, world, state, walker, goals, collection, pc, teamer, fighter
    log = logger or print
end

local SLOTS = {30, 30, 20, 10, 5, 4, 1}

-- Where to train: with the trainee known, by the EXP it gets per second of game time
-- (M.exp_rate) - its moves, its partners' and what lives on each map decide
-- it; picked again before every round of paces, so as it gets stronger the
-- map moves with it - but only for one clearly better (M.TRAIN_SWITCH).
-- Without a trainee: the highest average wild level, as before.
-- (a battle's turns, its end and a switch: fighter.lua's own seconds from
-- the logs, T_TURN / T_END / T_SWITCH - the same as its alone-or-switch call)
M.RUN_SECS = 4           -- running from one
M.TRAIN_SWITCH = 1.2     -- another map only for this much more EXP a second
local TIME_IDX = {morn = 1, day = 2, nite = 3}
local function avg_level(g, time)
    local avg = 0
    for i, slot in ipairs(g[time]) do avg = avg + slot[1] * SLOTS[i] / 100 end
    return avg
end
local function open_maps(section, time)
    local out = {}
    for _, mp in ipairs(section.maps) do
        -- (not a puzzle-locked map - the Inner Chamber's Unown: nothing
        -- there until it's solved, and only Unown after)
        local lock = section.locked and section.locked[mp]
        local shut = lock and not (Goals and Goals.flag and Goals.flag(lock))
        local g = not shut and D.wild_grass[mp]
        if g and g[time] then out[#out + 1] = {mp, g} end
    end
    return out
end
-- EXP a second for trainee (battle-ready, as fighter.party_mons reads it)
-- on map mp at this time, partners: the teammates who may finish a fight.
-- Each encounter slot (the game's 30/30/20/10/5/4/1%): a wild one gives base
-- EXP x level / 7 (Gen 2), all to the trainee when it wins alone
-- (fighter.solo_ok), half when a partner finishes (both fought), none when
-- the bot runs from it (fighter.wild_verdict - a poison move, a
-- super-effective one...). Time: the walk between encounters (the planner's
-- WALK_SECS / the map's encounter rate - or its measured time), the
-- battle's own part and its turns. Returns EXP a second, and the share of
-- encounters it fights.
local function full_pp(m)
    if not (m and m.moves) then return m end
    local c = {}
    for k, v in pairs(m) do c[k] = v end
    c.moves = {}
    for i, mvs in ipairs(m.moves) do
        local mv = mvs[1] ~= 0 and D.moves[mvs[1]]
        c.moves[i] = {mvs[1], mv and math.max(mvs[2] or 0, mv[6] or 1, 1) or 0}
    end
    return c
end
M.full_pp = full_pp
function M.exp_rate(mp, time, trainee, partners)
    trainee = full_pp(trainee)
    if partners then
        local p2 = {}
        for i, p in ipairs(partners) do p2[i] = full_pp(p) end
        partners = p2
    end
    local g = D.wild_grass[mp]
    if not (g and g[time] and D.exp) then return 0, 0 end
    local Planner = require("data.hunt_planner")
    local SS = require("data.sweet_spot")
    local rate = g.rates and g.rates[TIME_IDX[time] or 1] or 10
    local walk = (Planner.MEASURED[mp] and (Planner.MEASURED[mp] - Planner.BATTLE_SECS)) or Planner.WALK_SECS / math.max(1, rate)
    local exp, secs, fought = 0, walk, 0
    for i, slot in ipairs(g[time]) do
        local w = (SLOTS[i] or 0) / 100
        local L, sp = slot[1], slot[2]
        local okE, enemy = pcall(SS.at_level, sp, L, 8, 8, 8, 8, SS.wild_moves(sp, L))
        local base = math.floor((D.exp[sp] or 0) * L / 7)
        local gain, t = 0, M.RUN_SECS
        local TT, TE, TS = Fighter.T_TURN or 5, Fighter.T_END or 4, Fighter.T_SWITCH or 7
        if okE and enemy then
            local best, bestP = nil, nil
            for _, p in ipairs(partners or {}) do
                if p.hp > 0 and Fighter.wild_verdict(p, enemy) then
                    local n = Fighter.turns_to_ko(p, enemy)
                    if n < math.huge and (not best or n < best) then best, bestP = n, p end
                end
            end
            if Fighter.solo_ok(trainee, enemy, nil, bestP) then
                gain = base
                t = Fighter.turns_to_ko(trainee, enemy) * TT + TE
            else
                -- (as the battle decides it - walker.lua: a trainee fights
                -- unless the wild one can poison, paralyse or put it to sleep
                -- ("status": the teammate coming in takes that free hit -
                -- "Not fighting the wild Spinarak ..."); one that can't hurt
                -- anything yet (a Hoppip before Tackle) or faces a super-
                -- effective move still switch-trains)
                local okT, _, kindT = Fighter.wild_verdict(trainee, enemy)
                if best and (okT or kindT ~= "status") then
                    gain = math.floor(base / 2)
                    t = TS + best * TT + TE
                end
            end
        end
        if gain > 0 then fought = fought + w end
        exp, secs = exp + w * gain, secs + w * t
    end
    return exp / secs, fought
end
M.trainAt = nil       -- {fp, map}: where the trainee trains now (the hysteresis)
-- map const, average wild level there, EXP a second (nil without a trainee).
function M.training_spot(section, time, trainee, partners)
    local maps = open_maps(section, time)
    if section.grind then
        for _, e in ipairs(maps) do
            if e[1] == section.grind then
                local rate = nil
                if trainee and Fighter and Fighter.solo_ok and D.exp then
                    local okR, r = pcall(M.exp_rate, e[1], time, trainee, partners)
                    rate = okR and r or 0
                end
                if not trainee or (rate or 0) > 0 then
                    if trainee then M.trainAt = {fp = trainee.fp, map = e[1]} end
                    return e[1], avg_level(e[2], time), rate
                end
            end
        end
    end
    if trainee and Fighter and Fighter.solo_ok and D.exp then
        local best, bestRate, cur, curRate = nil, -1, nil, nil
        for _, e in ipairs(maps) do
            local okR, rate = pcall(M.exp_rate, e[1], time, trainee, partners)
            rate = (okR and rate or 0) * (M.map_weight and M.map_weight(e[1], time) or 1)
            if rate > bestRate then best, bestRate = e, rate end
            if M.trainAt and M.trainAt.fp == trainee.fp and M.trainAt.map == e[1] then cur, curRate = e, rate end
        end
        if cur and curRate > 0 and curRate * M.TRAIN_SWITCH >= bestRate then best, bestRate = cur, curRate end
        if best and bestRate > 0 then
            M.trainAt = {fp = trainee.fp, map = best[1]}
            return best[1], avg_level(best[2], time), bestRate
        end
    end
    local best, bestAvg, bestRealAvg = nil, -1, nil
    for _, e in ipairs(maps) do
        local avg = avg_level(e[2], time)
        -- (a map where an awaited call can't come counts less - play's
        -- map_weight, the hunt's phone_factor; review, 2026-11-14)
        local wavg = avg * (M.map_weight and M.map_weight(e[1], time) or 1)
        if wavg > bestAvg then best, bestAvg, bestRealAvg = e[1], wavg, avg end
    end
    return best, bestRealAvg or bestAvg
end

-- The friendship ones (Crobat...): keep them in the party while hunting -
-- the steps raise friendship. A set of fingerprints.
function M.friendship_copies(plan)
    local out = {}
    for _, e in ipairs(plan.evolve) do
        for _, step in ipairs(e.path or {}) do
            if step[1] == "happiness" and e.fp then out[e.fp] = true end
        end
    end
    return out
end

local function key_of_const(const)
    for k, m in pairs(World.data.maps) do if m.const == const then return k end end
    return nil
end

-- The copy now (it may have evolved: its species changed, its DVs and
-- trainer ID didn't).
local function find_copy(ev)
    local Family = require("data.family")
    for _, m in ipairs(C.all()) do
        if ev.fp and m.fp then
            if m.fp == ev.fp then return m end
        elseif ev.dvs and m.dvs and m.dvs[1] == ev.dvs[1] and m.dvs[2] == ev.dvs[2] and m.otId == ev.otId
            and (not ev.from or Family.base(m.species) == Family.base(ev.from)) then
            return m
        end
    end
    return nil
end

-- Pace tiles on a map we can walk to (as data/hunt.lua does).
-- Where to pace on a map: world.lua's shared picker.
local function pace_tiles(key, flag)
    local w = State.where()
    return World.pace_pair(key, {map = w.map, x = w.x, y = w.y, face = State.facing()}, flag)
end

-- Pacing on the section's best grass for the one in front (M.training_spot:
-- the most EXP a second for it, at this time of day), fighting the wild
-- ones (switch-training: the one in front leads), up to M.PACES paces.
-- note(mapName, avgLevel, expPerMinute) is told where first; after() ->
-- true stops sooner. Returns true, or false and why (any walker reason).
function M.pace_train(section, opts, flag, note, after, traineeFp)
    local time = (State.time_of_day() or "DAY"):lower()
    local mp, avg, rate = M.best_training_map(section, time, traineeFp)
    local key = mp and key_of_const(mp)
    if not key then return false, "nowhere to train in " .. section.name end
    if note then note(World.map(key).name, avg, rate and math.floor(rate * 60 + 0.5) or nil) end
    return M._pace_on(section, opts, flag, after, key, time, rate)
end

-- The training map for the one training now (by fingerprint; else the one
-- in front), rated with the party's partners: map const, average level, EXP
-- a second. data/hunt.lua's train_map too - the hunt trains there while
-- someone trains.
function M.best_training_map(section, time, traineeFp)
    local trainee, partners = nil, {}
    if Fighter and Fighter.party_mons then
        local okP, party = pcall(Fighter.party_mons)
        if okP and party then
            local ti = nil
            for i, p in ipairs(party) do if traineeFp and p.fp == traineeFp and not p.egg then ti = i end end
            if not ti and party[1] and not party[1].egg then ti = 1 end
            if ti then
                trainee = party[ti]
                for i, p in ipairs(party) do
                    if i ~= ti and not p.egg and p.hp > 0 and not (Fighter.no_partner and Fighter.no_partner[p.fp or ""]) then partners[#partners + 1] = p end
                end
            end
        end
    end
    return M.training_spot(section, time, trainee, partners)
end

-- Pacing on map key's grass, fighting the wild ones (switch-training), up
-- to M.PACES paces; rate: the spot's EXP a second (a fight under it isn't
-- worth the time).
function M._pace_on(section, opts, flag, after, key, time, rate)
    local tiles = pace_tiles(key, flag)
    if not tiles then return false, "no way to the grass on " .. World.map(key).name end
    local o = {}
    for k, v in pairs(opts) do o[k] = v end
    o.fight_wild = true
    o.minRate = rate            -- (the spot's EXP a second: a fight below it isn't worth the time - fighter.lua)
    o.trainee = (Teamer and Teamer.front) or true
    -- (1.2's walking pattern: a loop round the edge of the grass patch)
    -- (a new loop each round in a big patch)
    local pacer = require("data.walk_loop").pacer(World, key, tiles, flag)
    for _ = 1, M.PACES do
        local here = State.where()
        local t = pacer:next(here.map == key and here.x or nil, here.map == key and here.y or nil)
        local ok, why = Walker.go({map = key, x = t[1], y = t[2], pacing = true,
            -- (on into the tile after without a stop: no turn on the spot at every corner)
            then_dir = pacer.peek and pacer.way(t, pacer:peek(t[1], t[2])) or nil}, o)
        if not ok and tostring(why):match("^no route") and not pacer.pairOnly then
            pacer:fallback()   -- (a loop tile out of reach: the two tiles)
            ok = true
        end
        if not ok then return false, why end
        if after and after() then break end
    end
    return true
end

-- Do the section's blocking evolutions. opts: the walker's (say,
-- should_stop...), allShiny. Returns true when none is left, or false and
-- why ("catch" - something's to be caught first - "stopped", ...).
-- opts.idle (a function): the hunt's spare time - nothing needed shows up at
-- this time of day. Shinies still to catch don't end it;
-- it's over (true) once idle() is false or nothing is left to evolve.
function M.run(section, opts)
    local say = opts.say or log
    local flag = State.flag_checker(World.data.flags)
    local idle = opts.idle
    local skip = {}             -- copies that can't be had (in another box)
    local boxTried = nil        -- (the full box a Center visit was made for)
    local lastNote = nil
    local tripsInARow = 0       -- (side trips one after another: M.side_trip)
    while true do
        if opts.should_stop and opts.should_stop() then return false, "stopped" end
        if idle and not idle() then Teamer.front = nil; return true end
        -- (a side trip first - a contest day, or one still running after a
        -- restart: then this round again from where it is; at most
        -- M.TRIPS_IN_A_ROW without a round of training between)
        if M.side_trip and tripsInARow < M.TRIPS_IN_A_ROW then
            local okT, stopT, did = pcall(M.side_trip, (State.time_of_day() or "DAY"):lower())
            if not okT then say("(The side trip went wrong: " .. tostring(stopT) .. " - evolving on.)")
            elseif stopT then return false, stopT
            elseif did then
                tripsInARow = tripsInARow + 1
                goto continue
            end
        end
        tripsInARow = 0
        if M.joey then
            local jo = {}
            for k, v in pairs(opts) do jo[k] = v end
            jo.trainee, jo.trainTrainer = Teamer.front, Teamer.front ~= nil or nil
            local stop = M.joey.look_after(jo)
            if stop then return false, stop end
        end
        local plan = Goals.plan(section, C.all(), {allShiny = opts.allShiny})
        -- (the overlay's SHINY DEX: an evolved one turns from faded to full -
        -- review, 2026-11-20; set_dex sends only what changed)
        if opts.on_dex then pcall(require("data.hunt").tell_overlay, plan, opts) end
        Fighter.no_evolve = plan.keepers
        local toCatch = 0
        for _, c in ipairs(plan.catch) do toCatch = toCatch + c.need end
        if toCatch > 0 and not idle then Teamer.front = nil; return false, "catch" end
        local ev = nil
        local anyBlocking = false
        for _, e in ipairs(plan.evolve) do if e.blocking and not skip[e.fp] then anyBlocking = true end end
        if Teamer.front and anyBlocking then
            for _, e in ipairs(plan.evolve) do
                local step = e.path and e.path[1]
                local trainable = e.blocking or (step and (step[1] == "level" or step[1] == "happiness"))
                if trainable and not skip[e.fp] and e.fp == Teamer.front then ev = e; break end
            end
        end
        if not ev then
            for _, e in ipairs(plan.evolve) do
                local step = e.path and e.path[1]
                local levels = step and (step[1] == "level" or step[1] == "happiness")
                if e.blocking and levels and not skip[e.fp] then
                    local c = find_copy(e)
                    if c and c.where == "party" then ev = e; break end
                end
            end
        end
        if not ev then
            for _, e in ipairs(plan.evolve) do
                if e.blocking and not skip[e.fp] then ev = e; break end
            end
        end
        if not ev then
            Teamer.front = nil
            if idle then return true end
            if next(skip) then return false, "a copy to evolve is in another PC box" end
            Teamer.keep = {}
            return true
        end
        local copy = find_copy(ev)
        if not copy then return false, "lost track of " .. Goals.name(ev.from) end
        local fp = PC.fingerprint(copy)
        Teamer.keep = {[fp] = true}
        -- (the party full and the current box too: a shiny met while
        -- training would have nowhere to go - a Center, where the teamer
        -- changes to a box with room)
        local party, curList = C.party(), C.box and C.current_box and C.box(C.current_box())
        local boxFull = #party >= 6 and curList and #curList >= 20
        if boxFull and copy.where == "party" then
            if boxTried == C.current_box() then return false, "box full" end
            boxTried = C.current_box()
            local w = State.where()
            local c = Walker.nearest_center({map = w.map, x = w.x, y = w.y, face = State.facing()}, flag)
            if not c then return false, "box full" end
            say(string.format("Box %d is full - changing to a box with room at the PC first.", C.current_box()))
            Walker.healing = true
            local stop = Teamer.manage(c.key, opts)
            Walker.healing = false
            if stop then return false, stop end
        end
        -- In the party? If not: the nearest Pokemon Center's PC (the teamer
        -- fetches it - from whichever box it's in).
        if copy.where ~= "party" then
            do
                local w = State.where()
                local c = Walker.nearest_center({map = w.map, x = w.x, y = w.y, face = State.facing()}, flag)
                if not c then return false, "no Pokemon Center to fetch " .. Goals.name(copy.species) end
                say(string.format("Fetching %s from box %d to evolve it into %s.", Goals.name(copy.species), copy.box or 0, Goals.name(ev.to)))
                Walker.healing = true
                local stop = Teamer.manage(c.key, opts)
                Walker.healing = false
                if stop then return false, stop end
                local now = find_copy(ev)
                if not now or now.where ~= "party" then return false, "couldn't get " .. Goals.name(copy.species) .. " out of the PC" end
            end
        else
            -- In front, then train where the EXP is.
            local first = C.party()[1]
            Teamer.front = fp           -- (a Center visit keeps it in front)
            if not first or PC.fingerprint(first) ~= fp then PC.order_party({fp}, {say = say}) end
            local friendship = false
            for _, step in ipairs(ev.path or {}) do if step[1] == "happiness" then friendship = true end end
            local species0 = copy.species
            local ok, why = M.pace_train(section, opts, flag, function(name, avg, perMin)
                local note = string.format("Evolving %s (Lv %d) into %s (%s): training it on %s (wild Lv ~%d%s), switch-training%s%s.",
                    Goals.name(copy.species), copy.level, Goals.name(ev.to), ev.how, name, math.floor(avg + 0.5),
                    perMin and string.format(", ~%d EXP a minute for it", perMin) or "",
                    friendship and string.format(" - friendship %d/%d", copy.happiness or 0, M.FRIENDSHIP) or "",
                    idle and " - nothing needed to hunt at this time of day" or "")
                local key = fp .. "|" .. name
                if key ~= lastNote then say(note); lastNote = key end
            end, function()
                local now = find_copy(ev)
                if not now then return true end
                if now.species ~= species0 then
                    say(string.format("%s evolved into %s!", Goals.name(species0), Goals.name(now.species)))
                    return true
                end
                if idle and not idle() then return true end
                -- (a Center trip may have put the team's order back: in front again)
                local f1 = C.party()[1]
                if not f1 or PC.fingerprint(f1) ~= PC.fingerprint(now) then PC.order_party({PC.fingerprint(now)}, {say = say}) end
                return false
            end, fp)
            if not ok then return false, why end
        end
        ::continue::
    end
end
-- (stopped part way - a shiny, a whiteout, no route: the one in training
-- isn't "in front" any more - a stale Teamer.front kept it leading the hunt
-- and every Center's order; review, 2026-11-15)
local run_body = M.run
function M.run(section, opts)
    local ok, why = run_body(section, opts)
    if not ok and Teamer then Teamer.front = nil end
    return ok, why
end

return M
