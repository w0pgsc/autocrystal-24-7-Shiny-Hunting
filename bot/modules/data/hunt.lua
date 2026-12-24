-- hunt.lua (lives in modules/data/)
-- Hunts a section's shinies: until every form
-- data/goals.lua says holds up the gym is had, it picks where to hunt now,
-- walks there and paces in the grass (or a cave/tower floor), running from
-- everything - a shiny is caught (data/fighter.lua: sleep, safe weakening,
-- balls). With the testing switch, regular Pokemon of species still needed
-- are caught too, so the whole loop can be seen working.
--
-- Where: data/hunt_planner.lua splits each time of
-- day's hours between the spots met then, so every shiny still needed is
-- caught soonest; the roll at a time of day follows those hours. While
-- Joey's rematch is awaited for money, maps where the game takes no phone
-- calls (caves) count M.NO_PHONE_WAITING. It rolls again when the time of
-- day changes, after a catch and after a trip (Center, Mart, Joey);
-- otherwise it stays.
--
-- M.score_spots / M.choose are plain functions on tables, tested offline.

local M = {}
-- (long thinking lets frames pass - no stutter at 1x; data/frame_budget.lua)
local okBudget, Budget = pcall(require, "data.frame_budget")
if not okBudget then Budget = {check = function() end} end
local lap = Budget.lap or function() end

local World, State, Walker, Goals, C
local Warmup = require("data.warmup")
local WalkLoop = require("data.walk_loop")
local Planner = require("data.hunt_planner")
local log = print
M.PACES = 30        -- paces between plan checks (each pace: a step or two in the grass)
-- Paces a round's thinking may take in the background before the rest of
-- it is worked out on the spot (an UNPLANNED line in logs/standstill.txt).
M.PLAN_PACES = 300
-- Waiting for Joey's rematch call (money for balls): maps without phone
-- service (data/no_phone.lua - Dark Cave, Union Cave...) count this much.
M.NO_PHONE_WAITING = 0.2
M.no_phone = nil    -- map const -> true (built from data/no_phone.lua at first use; tests set it)
M.joey = nil        -- data/joey.lua (set by play): balls low -> the Mart, or Joey's rematches
-- Training during the hunt: while a team
-- fighter is under the training target (the next big fight's top level
-- +2), it leads and the wild ones not being caught are fought instead of
-- run from - switch-training: a teammate who can win comes in, both get
-- the EXP. Set by play: {next = fn() -> {fp, species, level, target} or
-- nil, front = fn(fp), restore = fn()}.
M.training = nil
-- role_catch(time, spot) -> {[species] = fn(level) -> bool}, why - or nil: the
-- regular Pokemon worth catching now for an empty catcher or trapper
-- slot (set by play: data/team.lua decides who fits).
M.role_catch = nil
-- The times of day in turn, when each starts (Crystal: morning 4:00, day
-- 10:00, night 18:00), and how long until the next one (game clock).
M.NEXT_TIME = {morn = "day", day = "nite", nite = "morn"}
M.TIME_START = {morn = 4, day = 10, nite = 18}
M.TIME_TEXT = {morn = "4 AM", day = "10 AM", nite = "6 PM"}
M.TIME_WORD = {morn = "morning", day = "day", nite = "night"}
function M.minutes_left(time, hours, minutes)
    local nxt = M.TIME_START[M.NEXT_TIME[time] or "day"] or 10
    local left = (nxt * 60 - ((hours or 0) * 60 + (minutes or 0))) % 1440
    if left == 0 then left = 1440 end
    return left
end
-- The reminder step for minutes left: whole hours left
-- (rounded up) while over 30 minutes, 0 for the last 30. A reminder is said
-- when it drops.
function M.reminder_step(left)
    if left > 30 then return math.ceil(left / 60) end
    return 0
end
function M.reminder_text(place, left, nextPlace, nextTime)
    local span
    if left > 30 then
        local h = math.ceil(left / 60)
        span = h == 1 and "1 more hour" or (h .. " more hours")
    else
        span = math.max(1, left) .. " more minutes"
    end
    if nextPlace and nextPlace == place then
        local wait = left > 30 and span:gsub(" more", "") or (math.max(1, left) .. " minutes")
        return string.format("Hunting on %s - staying here for the %s Pokemon at %s, in %s.", place,
            M.TIME_WORD[nextTime] or "next", M.TIME_TEXT[nextTime] or "the next change", wait)
    end
    local after = nextPlace and string.format(" - then %s at %s", nextPlace, M.TIME_TEXT[nextTime] or "the next change") or ""
    return string.format("Hunting on %s for %s%s.", place, span, after)
end

-- The section's species the hunt needs no more of (Goals.plan): met here,
-- and nothing left to catch for them - not for their own form, not as a
-- spare to evolve. Sorted ids.
function M.done_species(plan)
    local open, out, seen = {}, {}, {}
    -- (the Game Corner's still to buy count as open too: a prize form is
    -- "catchable" - got as itself - but not caught by the hunt)
    for _, list in ipairs({plan.catch or {}, plan.prizes or {}}) do
        for _, c in ipairs(list) do
            if (c.need or 0) + (c.later or 0) > 0 then open[c.species] = true end
        end
    end
    for _, f in ipairs(plan.forms or {}) do
        -- (a gift's top form once its copy is had - an egg too)
        local giftHad = f.giftTop and (f.have or f.evolveFrom or f.egg)
        if (f.met or f.catchable or giftHad) and not open[f.species] and not seen[f.species] then
            seen[f.species] = true
            out[#out + 1] = f.species
        end
    end
    table.sort(out)
    return out
end

-- Tell the overlay where the section stands: the icons in colour
-- (done_species) and "CURRENT PHASE SHINIES n/total" - the shinies the
-- section has for its forms: each form owned, and each copy set aside to
-- evolve into one, of all its forms (one shiny each).
M.secured = function(plan) return (plan.have or 0) + #(plan.evolve or {}) end
-- Each species the section catches, with how many of its forms are had and
-- how many it gives. A
-- form counts the way the phase does: owned, or a copy set aside to evolve
-- into it. A form that's evolved, not caught (Metapod), counts for the one
-- it comes from (Caterpie). {{species, have, need}, ...} by species.
-- Shinies beyond what's needed count too.
-- A gift's or prize's row says so (how = "gift" / "prize"; label: the Odd
-- Egg's "Odd Egg baby" before it's known) - not met in the grass.
function M.needed(plan)
    local by, out, source = {}, {}, {}
    for _, f in ipairs(plan.forms or {}) do
        local sp = f.catchable and f.species or f.from or f.species
        if sp then
            source[f.species] = sp
            if not by[sp] then
                by[sp] = {species = sp, have = 0, need = 0,
                    how = (f.gift and "gift") or (f.prize and not f.met and "prize") or nil, label = f.anyOf and f.label or nil}
                out[#out + 1] = by[sp]
            end
            by[sp].need = by[sp].need + 1
            if f.have or f.evolveFrom or f.egg then by[sp].have = by[sp].have + 1 end
        end
    end
    for sp, n in pairs(plan.spare or {}) do
        local into = by[source[sp] or sp]
        if into then into.have = into.have + n end
    end
    for sp, n in pairs(M.skipped and M.skipped() or {}) do
        local into = by[source[sp] or sp]
        if into then into.have = into.have + n end
    end
    table.sort(out, function(a, b) return a.species < b.species end)
    return out
end
-- skipped() -> {[species] = n}: real shinies met and not caught, not needed
-- any more (set by play: shiny_skipped.txt). nil: none.
M.skipped = nil
-- The overlay's SHINY DEX card: every form of the
-- section, by evolution line (M.dex_order), each "have" (its shiny is
-- owned), "evolve" (a caught copy is set aside to evolve into it - shown
-- faded, as the phase count already counts it) or "need". {leader, forms =
-- {{species, state}, ...}}.
-- dex_order(forms) -> the same forms, each evolution line together: a line sits where
-- its lowest dex number would, its forms in evolution order (Zubat, Golbat,
-- Crobat; Pichu, Pikachu, Raichu; Eevee, then its evolutions by number).
-- Lines come from each form's chain (from, path).
function M.dex_order(list)
    local parent, nxt = {}, {}
    local function find(x) while parent[x] and parent[x] ~= x do x = parent[x] end return x end
    local function join(a, b)
        parent[a] = parent[a] or a; parent[b] = parent[b] or b
        local ra, rb = find(a), find(b)
        if ra ~= rb then if ra < rb then parent[rb] = ra else parent[ra] = rb end end
    end
    for _, f in ipairs(list) do
        if f.species then
            parent[f.species] = parent[f.species] or f.species
            local prev = f.from
            for _, e in ipairs(f.path or {}) do
                if prev and e[3] then join(prev, e[3]); nxt[#nxt + 1] = {prev, e[3]} end
                prev = e[3]
            end
            if f.from then join(f.from, f.species) end
        end
    end
    -- (the stage: the longest run of evolutions leading to it)
    local stage = {}
    for _ = 1, 4 do
        for _, ed in ipairs(nxt) do
            local s = (stage[ed[1]] or 0) + 1
            if s > (stage[ed[2]] or 0) then stage[ed[2]] = s end
        end
    end
    local out = {}
    for i, f in ipairs(list) do out[i] = f end
    table.sort(out, function(a, b)
        local ra, rb = find(a.species or 0), find(b.species or 0)
        if ra ~= rb then return ra < rb end
        local sa, sb = stage[a.species] or 0, stage[b.species] or 0
        if sa ~= sb then return sa < sb end
        return (a.species or 0) < (b.species or 0)
    end)
    return out
end
function M.dex(plan)
    local forms = {}
    for _, f in ipairs(M.dex_order(plan.forms or {})) do
        if f.species then
            local state = f.have and "have" or ((f.evolveFrom or f.egg) and "evolve") or "need"
            -- (a gift not had yet whose Pokemon isn't known - the Odd Egg's
            -- baby, one of several: shown as a shadow, not as its first choice)
            forms[#forms + 1] = {species = f.species, state = state, unknown = (f.anyOf and state == "need") or nil,
                from = f.evolveFrom and f.evolveFrom.species or nil}
        end
    end
    local bySpecies = {}
    for _, e in ipairs(forms) do bySpecies[e.species] = e end
    for _, e in ipairs(forms) do
        local src = e.state == "evolve" and e.from and bySpecies[e.from]
        if src and src.state == "need" and not src.unknown then
            src.state, e.state = "have", "need"
        end
        e.from = nil
    end
    return {leader = plan.leader, name = plan.name, forms = forms}
end
function M.tell_overlay(plan, opts)
    if opts.on_dex then pcall(opts.on_dex, M.dex(plan)) end
    if opts.on_done then pcall(opts.on_done, M.done_species(plan)) end
    if opts.on_phase then pcall(opts.on_phase, M.secured(plan), plan.total) end
    if opts.on_needed then pcall(opts.on_needed, M.needed(plan)) end
end

-- Where species (a list) are met most often at this time of day (per second
-- of game time - hunt_planner.secs): a spot
-- (the scored one if there is one) and the wild table's entry - or nil.
function M.role_spot(section, time, species, scored)
    local best, bestPs = nil, nil
    local all = Goals.spots(section)
    for _, sp in ipairs(species) do
        for _, s in ipairs(all[sp] or {}) do
            if s.time == time or s.time == "any" then
                local ps = s.pct / Planner.secs(s.rate, s.map, s.method)
                if not bestPs or ps > bestPs then best, bestPs = s, ps end
            end
        end
    end
    if not best then return nil end
    local id = Planner.spot_id(best)
    for _, e in ipairs(scored or {}) do if e.id == id and e.time == time then return e, best end end
    return {map = best.map, id = id, method = best.method or "walk", kind = best.kind, rod = best.rod, time = time,
        species = {}, onlyNow = {}, value = 0, share = 0, weight = 0}, best
end
-- role_species(time) -> {species, ...}, job - or nil: a catcher missing whose
-- species to go and find (the hunt goes where it's met most now).
M.role_species = nil
-- idle(time, still) -> stop, did: the hunt's spare time (nothing needed
-- shows up at this time of day, or no way to any spot): evolve and level the
-- team while still() is true. stop: why to stop (a walker reason) or nil;
-- did: false when there was nothing to do (then it waits a minute).
M.idle = nil
-- lead_for(species list) -> changed: the spot's needed species, so the
-- trapper can lead where one can run away (set by play). nil: no trapper.
M.lead_for = nil
-- errand() -> an errand before walking to a newly rolled spot (play: a TM
-- trip). nil: none.
M.errand = nil
-- before_walk_hunt(spot, opts) -> nil, or why to stop the hunt: called on
-- a walking spot each round (every M.PACES paces), right before the pacing
-- starts - so BEFORE the walk there (the walk is the pacing's first step):
-- the bot can still be on another map, on foot. opts: a COPY of the hunt's
-- options, only for this round's paces - what it sets (opts.bike = true)
-- goes with every pace walk of the round and nowhere else (review,
-- 2026-11-15: not into the heal trips, Joey's or the phone's walks). For
-- the walk's options only (the bike); nothing that needs the hunting map -
-- that's on_pace. nil: none.
M.before_walk_hunt = nil
-- on_pace(spot, opts) -> nil, or why to stop the hunt: called after each
-- successful pace walk (Walker.go). A travel interruption passes nil for
-- spot. With a spot, the
-- bot is on the hunting map and, with opts.bike, already on the bike (the
-- walker gets on at the start of a walk). opts: the round's options, as
-- before_walk_hunt left them. Called every pace, so it must be cheap when
-- there's nothing to do. For the radio's Pokemon March (review, 2026-11-15:
-- a map change and getting on the bike both end it, so tuning it before
-- the walk there was undone at once). Errors are said once each, hunting
-- on. nil: none.
M.on_pace = nil
-- side_trip(time) -> nil, or why to stop the hunt; and true when a trip
-- was made (the hunt then plans again from where it is): called first
-- thing each round - before Joey, the phone, the training and a Center
-- (review, 2026-11-15: a contest still running after a restart must be
-- seen to before anything walks; Walker.heal_at met the gate's "finish
-- now?") - and every M.SIDE_TRIP_IDLE_SECONDS while M.idle trains in the
-- spare time (then the spare time ends and the hunt plans again; a contest
-- day isn't skipped while it levels). The Bug-Catching Contest on contest
-- days (play sets it; data/evolve.lua's own M.side_trip too). nil: none.
M.side_trip = nil
M.TRIPS_IN_A_ROW = 3
M.SIDE_TRIP_IDLE_SECONDS = 60
M.ORDER_CHECK_SECONDS = 120
M.ORDER_RETRY_SECONDS = 20    -- (after a reorder that didn't work)
-- train_map(time, traineeFp) -> map const, avg level, EXP a second: where the
-- one training gets the most EXP (play: Evolve.best_training_map). The hunt
-- trains there while someone trains - a swarm still first. nil: it trains
-- wherever the hunt is.
M.train_map = nil
M.HUNT_HP = 0.9     -- pure hunting: anyone under this share of HP -> a Pokemon Center first
-- A spot with no way there: tried again from the nearest Pokemon Center,
-- then left out of the roll this long (real seconds) - the bot keeps going.
M.UNREACHABLE_SECONDS = 3600
-- needCenter: set to a reason to visit a Center next (the Teamer there
-- re-picks the team - the future catcher at its level).
M.needCenter = nil

function M.setup(world, state, walker, goals, collection, logger)
    World, State, Walker, Goals, C = world, state, walker, goals, collection
    if walker then walker.vote_waits = function() return M.switch_want ~= nil or M.lead_want ~= nil end end
    log = logger or print
end

-- The spot rolled for this time of day, kept in a file (M.ROLL_FILE, set by
-- play - a runtime file; nil: not kept, the tests): a restart hunts on
-- where it was instead of rolling again - no walk across the map, and no
-- half minute of working one out, because BizHawk was started again.
-- "section|time|id|chat's pick until (0: the bot's own roll)|since when":
-- chat's pick still ends on time after a restart, and a roll is only good
-- for the very morning, day or night it was made in.
M.ROLL_FILE = nil
-- (when the game's day began - 4 AM, the morning's start - by the PC's clock)
local function day_began()
    local now = os.time()
    if not State.clock then return now // 86400 * 86400 end
    local ok, _, h, m = pcall(State.clock)
    if not (ok and h) then return now // 86400 * 86400 end
    return now - ((h - 4) % 24) * 3600 - (m or 0) * 60
end
local function kept_roll(section)
    if not M.ROLL_FILE then return nil end
    local f = io.open(M.ROLL_FILE, "r")
    if not f then return nil end
    local line = f:read("l") or ""
    f:close()
    local name, time, id, till, began = line:match("^([^|]*)|(%a+)|([^|]+)|(%d+)|(%d+)$")
    if name == tostring(section and section.name) and math.abs(day_began() - tonumber(began)) < 6 * 3600 then
        return id, time, tonumber(till) > 0 and tonumber(till) or nil
    end
    return nil
end
local function keep_roll(section, id, time, till)
    if not M.ROLL_FILE then return end
    local f = io.open(M.ROLL_FILE, "w")
    if not f then return end
    f:write(tostring(section and section.name), "|", tostring(time), "|", tostring(id), "|", math.floor(till or 0), "|", math.floor(day_began()), "\n")
    f:close()
end

-- The hours each spot is owed, by time of day: every hour hunted adds
-- each spot's planned share of it, and takes the hour off the spot it was
-- hunted at. M.choose goes to the one owed the most. Counted with the plan
-- of that hour, so a catch that changes the plan leaves nothing to make up
-- for, and a 1% spot really gets 1%. Kept in M.ROLL_FILE's folder,
-- "time|id|hours" a line; no more than HOURS_CAP either way.
M.HOURS_CAP = 40
M.HOURS_AHEAD = 8               -- (a stay's length: what the next one adds)
M.owed, M.hoursTick = nil, nil
M.shares = {}                   -- [time] = {[spot id] = its share now} (M.choose)
local function hours_file() return M.ROLL_FILE and (M.ROLL_FILE:gsub("%.txt$", "") .. "_hours.txt") or nil end
function M.owed_at(time)
    if not M.owed then
        M.owed = {}
        local f = hours_file() and io.open(hours_file(), "r")
        if f then
            for line in f:lines() do
                local t, id, h = line:match("^(%a+)|([^|]+)|(%-?[%d.]+)")
                if t and tonumber(h) then M.owed[t] = M.owed[t] or {}; M.owed[t][id] = tonumber(h) end
            end
            f:close()
        end
    end
    M.owed[time] = M.owed[time] or {}
    return M.owed[time]
end
-- Called every round it hunts at spot id; a gap over 30 minutes isn't counted.
function M.count_hours(time, id, now)
    local tick = M.hoursTick
    if not tick or tick.time ~= time or tick.id ~= id or now < tick.at or now - tick.at > 1800 then
        M.hoursTick = {time = time, id = id, at = now, saved = tick and tick.saved or now}
        return
    end
    local h, owed, shares = (now - tick.at) / 3600, M.owed_at(time), M.shares[time]
    tick.at = now
    if not shares then return end
    for k in pairs(owed) do if not shares[k] then owed[k] = nil end end
    for k, share in pairs(shares) do
        local o = (owed[k] or 0) + share * h - (k == id and h or 0)
        owed[k] = math.max(-M.HOURS_CAP, math.min(M.HOURS_CAP, o))
    end
    if now - tick.saved < 300 then return end
    tick.saved = now
    local f = hours_file() and io.open(hours_file(), "w")
    if not f then return end
    for t, list in pairs(M.owed) do
        for k, o in pairs(list) do f:write(string.format("%s|%s|%.3f\n", t, k, o)) end
    end
    f:close()
end
-- now: {{spot, weight}, ...}: the one owed the most by the end of the stay
-- to come (the first of equals: the biggest share).
function M.furthest_behind(now, total, owed)
    local best, most
    for _, x in ipairs(now) do
        local o = (owed[tostring(x[1].id)] or 0) + x[2] / total * M.HOURS_AHEAD
        if not best or o > most + 1e-9 then best, most = x[1], o end
    end
    return best
end

-- Every (map, time of day) of the section where something still needed is
-- met, with its planned hours (data/hunt_planner.lua). plan: Goals.plan.
-- Returns a list, most hours first: {map, time, weight (hours a day planned
-- there), share (% of encounters there that are needed species), species
-- (the needed ones: met on this map only first, then met only at this time of
-- day, then furthest behind), onlyNow (needed ones met only at this time of
-- day), exclusive (needed ones met on this map only), rate, secs} - and the planner's result ({spots,
-- days = {[species] = days}, finish = days for the section, on average}).
-- What's still needed, for linux/eta.lua (!eta): a line, written when it
-- changes (only in the real run: play sets ROLL_FILE).
local needSaved = nil
function M.save_need(section, plan)
    if not M.ROLL_FILE or not section or not plan then return end
    local l = {}
    for _, c in ipairs(plan.catch) do if (c.need or 0) > 0 then l[#l + 1] = {c.species, c.need} end end
    table.sort(l, function(a, b) return a[1] < b[1] end)
    for i, x in ipairs(l) do l[i] = x[1] .. "=" .. x[2] end
    local text = tostring(section.name) .. "|" .. table.concat(l, ",")
    if text == needSaved then return end
    local f = io.open(require("data.paths").log_path("eta_need.txt"), "w")
    if not f then return end
    f:write(text, "\n")
    f:close()
    needSaved = text
end

-- A section's dayLast maps have no hours by day while something needed is
-- met by day only elsewhere:
-- Dark Cave's 1% Dunsparce took 41% of the days, and the whole section
-- played out 367 times each way was done no sooner for it.
function M.day_last(section, need, all)
    local last = section and section.dayLast
    if not last then return all end
    local function by_day(sp, inLast)
        for _, s in ipairs(all[sp] or {}) do
            if (s.time == "day" or s.time == "any") and (last[s.map] or false) == inLast then return true end
        end
        return false
    end
    local waits = false
    for sp, n in pairs(need) do
        if n > 0 and by_day(sp, false) and not by_day(sp, true) then waits = true; break end
    end
    if not waits then return all end
    local out = {}
    for sp, list in pairs(all) do
        out[sp] = {}
        for _, s in ipairs(list) do
            if not (last[s.map] and s.time == "day") then out[sp][#out[sp] + 1] = s end
        end
    end
    return out
end
function M.score_spots(section, plan)
    Budget.check()
    local need = {}
    for _, c in ipairs(plan.catch) do if (c.need or 0) > 0 then need[c.species] = c.need end end
    local all = M.day_last(section, need, Goals.spots(section))
    local r = Planner.plan(need, all)
    local times = {}          -- species -> {[time] = true}
    for sp, list in pairs(all) do
        Budget.check()
        times[sp] = {}
        for _, s in ipairs(list) do
            if s.time == "any" then for _, t in ipairs(Planner.TIMES) do times[sp][t] = true end
            else times[sp][s.time] = true end
        end
    end
    local onMaps = {}         -- species -> number of maps
    for sp, list in pairs(all) do
        local seen, n = {}, 0
        for _, s in ipairs(list) do if not seen[s.map] then seen[s.map] = true; n = n + 1 end end
        onMaps[sp] = n
    end
    local out = {}
    for _, e in ipairs(r.spots) do
        Budget.check()
        local species, onlyNow, exclusive, share = {}, {}, {}, 0
        for _, sp in ipairs(e.needed) do
            species[#species + 1] = sp
            share = share + e.pct[sp]
            local n = 0
            for _ in pairs(times[sp]) do n = n + 1 end
            if n == 1 then onlyNow[#onlyNow + 1] = sp end
            if onMaps[sp] == 1 then exclusive[#exclusive + 1] = sp end
        end
        local isOwn, isExcl = {}, {}
        for _, sp in ipairs(onlyNow) do isOwn[sp] = true end
        for _, sp in ipairs(exclusive) do isExcl[sp] = true end
        -- (the map's exclusive ones first, then this time of day's own ones -
        -- the planner hunts them first - then the furthest behind)
        local function behind(a, b)
            if (isExcl[a] or false) ~= (isExcl[b] or false) then return isExcl[a] or false end
            if (isOwn[a] or false) ~= (isOwn[b] or false) then return isOwn[a] or false end
            if r.days[a] ~= r.days[b] then return r.days[a] > r.days[b] end
            return a < b
        end
        table.sort(species, behind)
        table.sort(onlyNow, behind)
        table.sort(exclusive, behind)
        out[#out + 1] = {map = e.map, id = e.id or e.map, method = e.method or "walk", kind = e.kind, rod = e.rod,
            time = e.time, weight = e.hours, hours = e.hours, share = share, species = species,
            onlyNow = onlyNow, exclusive = exclusive, rate = e.rate, secs = e.secs}
    end
    table.sort(out, function(a, b) if a.weight ~= b.weight then return a.weight > b.weight end; return a.id < b.id end)
    return out, r
end

-- A spot in words: the map's name, and how - "Route 32 (fishing)",
-- "Ilex Forest (Headbutt, rare trees)". name(map const) -> its name.
M.HOW = {fish = "fishing", headbutt = "Headbutt", surf = "surfing", rocksmash = "Rock Smash"}
function M.spot_label(e, name)
    local n = name and name(e.map) or e.map
    local how = M.HOW[e.method or "walk"]
    -- (a grass swarm: "Route 35 (the swarm)")
    if not how and e.kind == "swarm" then return n .. " (the swarm)" end
    if not how then return n end
    if e.kind == "swarm" then how = how .. ", the swarm"
    elseif e.kind then how = how .. ", " .. e.kind .. " trees" end
    return n .. " (" .. how .. ")"
end

-- A spot's name for a line of chat's poll (overlay/scene.html's poll box:
-- 12 letters, capitals): "ROUTE 31", "DARK CAVE", "SPROUT 2F", "ALPH
-- CHAMBER", "ROUTE 32 ROD", "R29 TREES". name(map const) -> its name.
M.SHORT = {
    {"RUINS OF ALPH INNER CHAMBER", "ALPH CHAMBER"}, {"RUINS OF ALPH OUTSIDE", "ALPH RUINS"}, {"RUINS OF ALPH", "ALPH RUINS"},
    {" VIOLET ENTRANCE", ""}, {" BLACKTHORN ENTRANCE", " EAST"}, {"SPROUT TOWER", "SPROUT"}, {"BURNED TOWER", "BURNED"},
    {"SLOWPOKE WELL", "SLOWPOKE"}, {"NATIONAL PARK", "NATL PARK"}, {"UNION CAVE", "UNION"}, {"MOUNT MORTAR", "MT MORTAR"},
    {"WHIRL ISLAND", "WHIRL"}, {"VICTORY ROAD", "VICTORY RD"}, {"DRAGONS DEN", "DRAGON DEN"}, {"SILVER CAVE", "SILVER"},
}
function M.short_label(e, name)
    local n = tostring(name and name(e.map) or e.map)
    n = n:gsub("(%l)(%u)", "%1 %2"):gsub("(%a)(%d)", "%1 %2"):gsub("(%d)(%u%l)", "%1 %2"):upper()
    n = n:gsub(" B (%d)", " B%1")                      -- ("SLOWPOKE WELL B 1F": the basement's "B1F" whole)
    for _, r in ipairs(M.SHORT) do
        local a, b = n:find(r[1], 1, true)
        if a then n = n:sub(1, a - 1) .. r[2] .. n:sub(b + 1) end
    end
    local tail = ({fish = " ROD", headbutt = " TREES"})[e.method or "walk"] or (e.kind == "swarm" and " SWARM") or ""
    -- (too long: "R29 TREES", then two words as one - "DARKCAVE ROD" - then
    -- the name's last words dropped - "ILEX TREES")
    local out = n .. tail
    if #out > 12 then
        n = n:gsub("^ROUTE (%d+)", "R%1")
        out = n .. tail
    end
    if #out > 12 then
        local joined = n:gsub(" ", "", 1)
        if #(joined .. tail) <= 12 then out = joined .. tail end
    end
    while #out > 12 and n:find(" ", 1, true) do
        n = n:gsub(" [^ ]*$", "")
        out = n .. tail
    end
    return out:sub(1, 12)
end

-- The plan in words: "morning: Dark Cave 49%, Route 46 42%...; day: ...".
-- name(map const) -> its name.
function M.describe_plan(scored, name)
    local parts = {}
    for _, t in ipairs(Planner.TIMES) do
        local l = {}
        for _, e in ipairs(scored) do
            if e.time == t and e.weight > 0 then
                l[#l + 1] = string.format("%s %d%%", M.spot_label(e, name), math.floor(100 * e.weight / Planner.HOURS[t] + 0.5))
            end
        end
        parts[#parts + 1] = M.TIME_WORD[t] .. ": " .. (#l > 0 and table.concat(l, ", ") or "nothing needed")
    end
    return table.concat(parts, "; ")
end

-- What !locationodds answers from: the spots of this
-- time of day with their share now, most first - {time, at, list = {{name, share}}}.
function M.chat_label(e, name)
    local n = tostring(name and name(e.map) or e.map)
    n = n:gsub("(%l)(%u)", "%1 %2"):gsub("(%a)(%d)", "%1 %2"):gsub("(%d)(%u%l)", "%1 %2")
    n = n:gsub(" Violet Entrance$", ""):gsub("^Ruins Of Alph.*", "Ruins of Alph"):gsub("^(Sprout Tower) %d.*", "%1")
    return M.spot_label({map = n, method = e.method, kind = e.kind})
end
function M.odds_view(scored, time, skip, name)
    local by, list, total = {}, {}, 0
    for _, e in ipairs(scored or {}) do
        local w = e.time == time and not (skip and skip[e.id]) and (e.roll or M.roll_weight(e)) or 0
        if w > 0 then
            local n = M.chat_label(e, name)
            if not by[n] then by[n] = {name = n, w = 0}; list[#list + 1] = by[n] end
            by[n].w = by[n].w + w
            total = total + w
        end
    end
    for _, x in ipairs(list) do x.share = x.w / total end
    table.sort(list, function(a, b) if a.w ~= b.w then return a.w > b.w end; return a.name < b.name end)
    return {time = time, at = os.time(), list = list}
end

-- A map's weight in the roll now: the catches still to be had, less on a
-- map without phone service while a call is awaited - Joey's rematch, or a
-- swarm caller's swarm (Ralph's Qwilfish: and less on his own map too, where
-- he never calls - review, 2026-11-14).
-- swarm_wait() -> the waited swarm caller's home map const, or nil (play).
M.swarm_wait = nil
function M.phone_factor(map)
    local j = M.joey
    local waitJoey = j and j.state and j.state.waiting and (not j.registered or j.registered())
    local okS, home = false, nil
    if M.swarm_wait then okS, home = pcall(M.swarm_wait) end
    if not okS then home = nil end
    if not waitJoey and not home then return 1 end
    if not M.no_phone and World and World.key_of then
        local t = {}
        local ok, list = pcall(require, "data.no_phone")
        for _, name in ipairs(ok and list or {}) do
            local key = World.key_of(name)
            local m = key and World.map(key)
            if m and m.const then t[m.const] = true end
        end
        M.no_phone = t
    end
    local f = 1
    if M.no_phone and M.no_phone[map] then f = f * M.NO_PHONE_WAITING end
    if home and map == home then f = f * M.NO_PHONE_WAITING end
    return f
end
function M.roll_weight(e)
    return e.weight * M.phone_factor(e.map)
end

-- Where to hunt at this time of day ("morn"/"day"/"nite"): currentMap
-- while the plan still gives it hours now - else the one furthest behind its
-- planned share of the hours (M.roll_weight, M.furthest_behind). Returns the spot (nil if nothing
-- needed shows up at this time), every spot scored, the odds of the roll
-- ({{spot, share}, ...}, most likely first; nil when it stayed) and the
-- planner's result.
-- skip: {[spot id] = true} - spots left out (no way there just now).
-- currentMap: the spot id to stay at (a map const for grass - data/
-- hunt_planner.lua's spot_id).
-- A swarm on today: its spot first, whatever the plan's hours.
function M.choose(section, plan, time, currentMap, skip)
    local scored, r = M.score_spots(section, plan)
    local now, total = {}, 0
    local all = nil       -- (Goals.spots, for the swarm check - only if there's a swarm)
    for _, e in ipairs(scored) do
        if e.time == time and not (skip and skip[e.id]) then
            -- (only while the swarm makes a species still needed here much
            -- commoner - Goals.SWARM_PRIORITY: Qwilfish only in it, Yanma
            -- 30x; Magikarp or Ditto alone don't make it a swarm day)
            if e.kind == "swarm" then
                for _, sp in ipairs(e.species or {}) do
                    local first
                    if Goals.swarm_priority then
                        all = all or Goals.spots(section)
                        first = Goals.swarm_priority(sp, e, time, all)
                    else
                        first = Goals.swarm_only and Goals.swarm_only(sp, e.rod or "old")
                    end
                    if first then return e, scored, nil, r end
                end
            end
            local w = M.roll_weight(e)
            e.roll = w  -- reuse the phone-adjusted weight in the chat choices
            if w > 0 then now[#now + 1] = {e, w}; total = total + w end
        end
    end
    if #now == 0 then return nil, scored, nil, r end
    if total > 0 then
        local shares = {}
        for _, x in ipairs(now) do shares[tostring(x[1].id)] = x[2] / total end
        M.shares[time] = shares
    end
    if currentMap then
        for _, x in ipairs(now) do if x[1].id == currentMap then return x[1], scored, nil, r end end
    end
    table.sort(now, function(a, b) if a[2] ~= b[2] then return a[2] > b[2] end; return a[1].id < b[1].id end)
    local odds = {}
    for _, x in ipairs(now) do odds[#odds + 1] = {x[1], x[2] / total} end
    return M.furthest_behind(now, total, M.owed_at(time)), scored, odds, r
end

-- ------------------------------------------------------------ in the game

-- Two tiles next to each other where wild ones appear, that we can walk to:
-- the nearest to where we are (or the map's first such), checked with the
-- route planner (Route 36's west grass is behind the Sudowoodo).
-- Where to pace on a map: world.lua's shared picker (nobody standing on
-- it, reachable, near us or the map's entrances).
-- A route's separate meadows: a random one for each stay
-- (M.patch_done), never the last one's again if there's another.
-- Only grass (a cave floor is one big patch), at least PATCH_MIN tiles, no
-- more than PATCH_FAR steps further than the nearest pair.
M.PATCH_NEW, M.PATCH_MIN, M.PATCH_FAR = 3600, 8, 100
M.patch_last = {}       -- [map key] = "x,y" in the last stay's meadow
M.patch_now = {}        -- [map key] = {near = {x, y}, tiles, since: standing in it from then on, time: of day}
function M.patches(key, flag)
    local m = World.map(key)
    if not m or m.env == "CAVE" or m.env == "DUNGEON" then return {} end
    local block, avoid = World.blocked(key, flag), World.avoid and World.avoid(key, flag) or {}
    local seen, out = {}, {}
    local function grass(x, y)
        local k = x .. "," .. y
        return not block[k] and not avoid[k] and World.GRASS[World.coll(key, x, y) or -1] and k or nil
    end
    for y = 0, m.h * 2 - 1 do
        Budget.check()
        for x = 0, m.w * 2 - 1 do
            local k = grass(x, y)
            if k and not seen[k] then
                seen[k] = true
                local list, tiles, i = {{x, y}}, {[k] = true}, 1
                while list[i] do
                    for _, d in pairs(World.DIRS) do
                        local nx, ny = list[i][1] + d.dx, list[i][2] + d.dy
                        local nk = grass(nx, ny)
                        if nk and not seen[nk] then seen[nk], tiles[nk] = true, true; list[#list + 1] = {nx, ny} end
                    end
                    i = i + 1
                end
                if #list >= M.PATCH_MIN then out[#out + 1] = {list = list, tiles = tiles} end
            end
        end
    end
    return out
end
-- Where to pace on key, from a: its chosen meadow's pair - picked now if
-- there's none yet - or the nearest pair, as before.
function M.ground_pair(key, a, flag, water)
    if water then return World.pace_pair(key, a, flag, nil, {water = true}) end
    local at = M.patch_now[key]
    if at then
        local pair = World.pace_pair(key, a, flag, at.near)
        if pair and at.tiles[pair[1] .. "," .. pair[2]] then return pair end
        M.patch_now[key] = nil
    end
    local nearest = World.pace_pair(key, a, flag)
    if not nearest or not a then return nearest end
    local all = M.patches(key, flag)
    if #all == 0 then return nearest end
    local first = World.route(a, {map = key, x = nearest[1], y = nearest[2]}, {flag = flag})
    local limit = (first and #first or 0) + M.PATCH_FAR
    -- (the last one only when there's no other: another part of it then)
    local last = M.patch_last[key] or ""
    for i = #all, 2, -1 do local j = math.random(i); all[i], all[j] = all[j], all[i] end
    for i, p in ipairs(all) do if p.tiles[last] then table.insert(all, table.remove(all, i)); break end end
    for _, p in ipairs(all) do
        local near = p.list[math.random(#p.list)]
        local way = World.route(a, {map = key, x = near[1], y = near[2]}, {flag = flag})
        if way and #way <= limit then
            local pair = World.pace_pair(key, a, flag, near)
            if pair and p.tiles[pair[1] .. "," .. pair[2]] then
                M.patch_now[key] = {near = near, tiles = p.tiles}
                return pair
            end
        end
    end
    return nearest
end
-- A new stay - another meadow? (Asked at a round's start on key.) One meadow
-- for the whole stay: a stay ends when the hunt goes to another map or the
-- time of day changes - not for a time it has only just come here for
-- (PATCH_NEW). Trips to a Center or the Mart don't end it. The meadow left
-- is remembered, so the next stay on that map gets another one.
function M.patch_done(key, map, now, time)
    local function left(k)
        local p = M.patch_now[k]
        M.patch_last[k], M.patch_now[k] = p.near[1] .. "," .. p.near[2], nil
    end
    local gone = {}
    for k, p in pairs(M.patch_now) do if k ~= key and p.since then gone[#gone + 1] = k end end
    for _, k in ipairs(gone) do left(k) end
    local at = M.patch_now[key]
    if not at then return false end
    if map == key and not at.since then at.since, at.time = now, time end
    if not at.since or at.time == time then return false end
    if now - at.since < M.PATCH_NEW then at.time = time; return false end
    left(key)
    return true
end

local function spot_tiles(key, flag, water)
    local w = State.where()
    local po = water and {water = true} or nil
    local pair = M.ground_pair(key, {map = w.map, x = w.x, y = w.y, face = State.facing()}, flag, water)
    -- (no way from where it stands - but that check doesn't know where
    -- pushed boulders are now: inside Cianwood Gym after Chuck's trainers,
    -- 2026-12-06, every spot was "no way". A pair on the map itself then;
    -- the walk there (it knows) still says if there's really none.)
    if not pair and w.map ~= key then pair = World.pace_pair(key, nil, flag, nil, po) end
    return pair
end

local function key_of_const(const)
    for k, m in pairs(World.data.maps) do if m.const == const then return k end end
    return nil
end
local function map_name(const) local k = key_of_const(const); return k and World.map(k).name or const end

-- Fishing and Headbutt: set by play. field: the module;
-- tid(): the trainer ID (which trees are rare); on_spot(spot): the spot's
-- method now (the headbutter in the party) -> true when the order changed.
M.field, M.tid, M.on_spot = nil, nil, nil
-- Tries at a fishing or tree spot before the hunt looks round again (like PACES).
M.TRIES = 30
-- The wild ones' level there, for the speckle check: the Old Rod's 10, the Good's 20,
-- the Super's 40, trees 10.
M.FIELD_LEVEL = {old = 10, good = 20, super = 40, headbutt = 10, rocksmash = 15}

-- The next rotation, planned ahead. Register on the real advance roll. Never call choose (or
-- any of the live role/errand hooks) speculatively.
-- anchor() -> {map, x, y}: this spot's own tile - where every trip from
-- here is planned from (the pacing stays within a few tiles of it, and a
-- plan from there serves them all: data/world.lua's flows); nil while
-- there's none. The way there (the tiles to pace on, the walk, a TM on the
-- way) is planned as soon as the spot is known, and again when the story
-- state changes; who leads only in the last
-- minutes - the party can still change till then.
function M.prepare_rotation(time, current, upcoming, opts, anchor)
    local block = M.NEXT_TIME[time]
    local checkedFrame, cachedWindow
    local function window()
        -- All rotation jobs read the same clock during one battle frame.
        local frame = emu and emu.framecount and emu.framecount()
        if frame and frame == checkedFrame then return cachedWindow end
        checkedFrame, cachedWindow = frame, nil
        if State.time_of_day():lower() ~= time then return end
        local day, h, m = State.clock()
        if M.minutes_left(time, h, m) <= 5 then cachedWindow = tostring(day) .. block end
        return cachedWindow
    end
    local function from()
        if not upcoming or not anchor then return end
        if State.time_of_day():lower() ~= time then return end
        return anchor()
    end
    local function trip()
        local a = from()
        if not a then return end
        local stamp = World.route_stamp and World.route_stamp() or ""
        return table.concat({tostring(stamp), tostring(a.map), a.x, a.y, tostring(upcoming.id or upcoming.map), block}, "|")
    end
    if M.warm_lead then
        Warmup.register("next rotation: lead", function()
            if upcoming then M.warm_lead(upcoming.species, upcoming) end
        end, window, true)
    end
    Warmup.register("next rotation: pace pair", function()
        local a = from()
        if a and (upcoming.method == "walk" or upcoming.method == "surf") then
            local key = key_of_const(upcoming.map)
            local pair = key and M.ground_pair(key, a, State.flag_checker(World.data.flags), upcoming.method == "surf")
            if pair and Walker.warm_walk then
                Walker.warm_walk(a, {map = key, x = pair[1], y = pair[2]}, opts or {})
            end
        end
    end, trip, true)
    Warmup.register("next rotation: field access", function()
        if upcoming and M.warm_field then
            if upcoming.method == "fish" then M.warm_field(upcoming.map, "water")
            elseif upcoming.method == "headbutt" then M.warm_field(upcoming.map, "trees") end
        end
    end, trip, true)
    if M.rotation_items then
        -- (what lies about changes with the clock - a gift's hours, a skip
        -- that ran out: looked at again every quarter of an hour)
        local function tms()
            local k = trip()
            if k then return k .. "|" .. (os.time() // 900) end
        end
        for i = 1, M.rotation_items.TRIP_TRIES do
            Warmup.register("next rotation: TM " .. i, function()
                M.rotation_items.warm_tm(block, i, from())
            end, tms, true)
        end
    end
end

-- Hunt the section until its gym-blocking forms are had. opts: the walker's
-- (say, should_stop, catch...), allShiny (the testing switch). Returns true
-- when done, or false and why ("stopped", "box full", "shiny", ...).
-- (M.run itself is at the file's end: this, and what a chat vote may know
-- while it runs.)
local function run(section, opts)
    local say = opts.say or log
    local flag = State.flag_checker(World.data.flags)
    local o = {}
    for k, v in pairs(opts) do o[k] = v end
    o.catch = true
    o.hunting = true
    -- Where it paces: the spot of the last round that hunted on foot - its
    -- map, its two tiles, the walk a pace there takes (step) and the tile
    -- every trip from there is planned from (from). Kept across rounds and
    -- trips: the thinking goes on while it paces there, or walks back.
    local ground = nil
    -- leaving: another spot is chosen than the one it paces at - like ground,
    -- the way there (no step: not known - the round thinks on the spot). The
    -- thinking still paces where it is while that's in the old spot's grass;
    -- from anywhere else it goes on towards the new one, never back.
    local leaving = nil
    -- (in the grass it paced last - ground.here, kept by its steps)
    local function on_ground()
        if not ground or not ground.here then return false end
        local w = State.where()
        return ground.here[1] == w.map and ground.here[2] == w.x and ground.here[3] == w.y
    end
    local errandDue = false      -- (a TM trip that couldn't be looked at yet: again next round)
    local hunted = nil           -- (the spot it really was at last - for chat's answer)
    local elsewhere = false      -- (the last round's spot wasn't the rolled one: a catcher's, a training map)
    local paceMap, paceOptions
    if World.route_stamp and Walker.warm_errands then
        Warmup.register_errands(World, State, Walker, function()
            return paceMap, paceOptions, M.joey and M.joey.shop_skip, ground and ground.key == paceMap and ground.from or nil
        end)
    end
    local encounters, lastMap, lastTime, waitingSaid = 0, nil, nil, false
    local lastRemaining, rollMap, rollTime = nil, nil, nil
    -- (the spot it hunted on before a restart, while it's still that time of day)
    local chatHold = nil         -- (chat's pick of a spot: {id, till} - kept at most that long)
    do
        local okK, id, t, till = pcall(kept_roll, section)
        if okK and id and t == (State.time_of_day() or "DAY"):lower() then
            rollMap, rollTime = id, t
            chatHold = till and {id = id, till = till} or nil
        end
    end
    local function roll_mark() return rollMap and rollTime and rollTime .. "|" .. rollMap .. "|" .. (chatHold and chatHold.till or 0) or nil end
    local rollKept = roll_mark()
    local onOver, onCaught = opts.on_battle_over, opts.on_caught
    local logged = 0
    o.on_battle_over = function(sp, lv)
        encounters = encounters + 1
        if onOver then onOver(sp, lv) end
        if encounters >= logged + 100 then logged = encounters; say(string.format("%d encounters so far this hunt.", encounters)) end
    end
    -- (testing: one caught - not that species again until the next re-plan says it's still needed)
    local curTargets = nil       -- (what the overlay's TARGET shows now)
    local function refresh_overlay()
        local okP, p = pcall(Goals.plan, section, C.all(), {allShiny = opts.allShiny})
        if not (okP and p) then return end
        M.tell_overlay(p, opts)
        if opts.on_targets and curTargets then
            local open = {}
            for _, c in ipairs(p.catch) do if (c.need or 0) > 0 then open[c.species] = true end end
            local left = {}
            for _, t in ipairs(curTargets) do if open[t] then left[#left + 1] = t end end
            curTargets = left
            pcall(opts.on_targets, left)
        end
    end
    -- (the party and the current box full after a catch: the pacing stops at
    -- once - boxFilled - and the next round's check sends it to a Center)
    local boxFilled, refreshNeeded = false, false
    -- (seen: the last round's own view - where it hunts, what the plan gave
    -- hours then; caughtSince: what was caught after it, {species = how many})
    local seen, caughtSince = nil, {}
    local function check_box_after(caught)
        if not caught then return end
        refreshNeeded = true
        local count, full = C.catch_counts()
        boxFilled = full or not count
    end
    o.on_caught = function(sp, lv, caught)
        check_box_after(caught)
        if caught and sp then caughtSince[sp] = (caughtSince[sp] or 0) + 1 end
        if caught and o.catch_species then o.catch_species[sp] = nil end
        -- (one regular one for the job is enough: no more until the next re-plan)
        if caught and o.roleCatch then
            o.catch_species, o.roleCatch = nil, nil
            M.needCenter = M.needCenter or "a new catcher caught - the team is picked again at a Pokemon Center"
        end
        -- Publish catches before returning to the walker.
        if caught then refresh_overlay() end
        if onCaught then onCaught(sp, lv, caught) end
    end
    -- The hunt publishes the overlay for both kinds of catches.
    local onShiny = opts.on_shiny
    o.on_shiny = function(sp, lv, caught)
        refreshNeeded = true
        check_box_after(caught)
        if caught and sp then caughtSince[sp] = (caughtSince[sp] or 0) + 1 end
        if caught then refresh_overlay() end
        if onShiny then onShiny(sp, lv, caught, true) end
    end
    local planNote = nil
    local planSaid = nil
    local roleSaid, roleSpotSaid = nil, nil
    local grindSaid = nil
    local preMap, preTime, preFor, preName = nil, nil, nil, nil
    local upcoming = nil         -- (that spot itself: its way is planned ahead)
    local chatPlanned = nil      -- (the spots chat can vote for whose ways are being planned)
    local chatPick = nil         -- (chat's spot, taken at a round's start: {id, time} until that round puts it there)
    local remindStep, remindFor = nil, nil
    local trainingFp = nil
    local orderCheckedAt = 0     -- (when the hunting order was last checked)
    local leadChanged = false
    local orderDue = false       -- (check it at once when it next hunts: after spare-time training, a new lead)
    local boxTried = nil       -- (the full box a Center visit was made for)
    local healTried = nil        -- (the HP/status a heal was last tried for: not again for the same)
    -- (spots with no way there: map const -> os.time it may be tried again;
    -- centerTried: already tried again from a Center)
    -- (kept on M, not per run: a Center visit ends the run and play starts
    -- it again - fresh tables there meant "No way ... to the Center" for
    -- ever, never the leaving out. The Gold run, 2026-12-09: 6,800 times)
    M.unreachable, M.centerTried = M.unreachable or {}, M.centerTried or {}
    local unreachable, centerTried = M.unreachable, M.centerTried
    local tripsInARow = 0        -- (side trips one after another: M.side_trip)
    local onPaceErr = nil        -- (M.on_pace's last error: said once, not every pace)
    local function skipping()
        local s, now = {}, os.time()
        for m, t in pairs(unreachable) do
            if t > now then s[m] = true else unreachable[m] = nil end
        end
        return s
    end
    -- No way to the spot: the nearest Center first and from there again;
    -- still none - left out for M.UNREACHABLE_SECONDS, and a new roll.
    -- Returns why to stop, or nil.
    local function cant_reach(map, name)
        local w = State.where()
        local c = not centerTried[map] and Walker.nearest_center and Walker.heal_at
            and Walker.nearest_center({map = w.map, x = w.x, y = w.y, face = State.facing()}, flag)
        rollMap, lastMap, preFor = nil, nil, nil
        if c then
            centerTried[map] = true
            say(string.format("No way to %s from here - to the %s, to try again from there.", name, Walker.center_name(c.key)))
            return Walker.heal_at(c, {}, o, say)
        end
        centerTried[map] = nil
        unreachable[map] = os.time() + M.UNREACHABLE_SECONDS
        say(string.format("Still no way to %s - leaving it out for %d minutes and rolling somewhere else.", name,
            M.UNREACHABLE_SECONDS // 60))
        return nil
    end
    -- The round's thinking runs in the background while the player keeps
    -- moving:
    -- advance(slice, finished) takes it a pace on - round its spot, or
    -- along the way back to it after a trip (ground.step) - and says false
    -- when there's nowhere to pace or something came up that the round has
    -- to look at first (came_up, below): then the thinking starts over.
    -- Share the limit across all calculations in one round. Menus, errands
    -- and publishing results stay on the main thread at pace boundaries.
    local advance, interrupted, walkError, planPacesLeft
    local function think(fn, ...)
        if not advance or not Budget.enabled then return fn(...) end
        local args, result = table.pack(...)
        -- (for logs/late_frames.txt: which of the round's thoughts)
        local info = debug.getinfo(fn == pcall and args[1] or fn, "S")
        local label = "the hunt's round (" .. info.short_src:match("[^/\\]*$") .. ":" .. info.linedefined .. ")"
        local co = coroutine.create(function() return fn(table.unpack(args, 1, args.n)) end)
        local function resume()
            local r = table.pack(Budget.resume(co, label))
            if not r[1] or coroutine.status(co) == "dead" then result = r end
        end
        local function slice()
            if not result and not Budget.exhausted() and not (Budget.busy and Budget.busy()) then resume() end
        end
        local function finished() return result ~= nil end
        -- (what's left of this frame - but for the pace that starts next,
        -- which needs its own share: else that pace's first look lets a
        -- frame pass)
        Budget.reserve = (Budget.BUDGET or 0) * 0.4
        slice()
        Budget.reserve = nil
        -- (on the way back from a trip no pace calls slice: the pump does)
        local front = Warmup.front
        Warmup.front = slice
        local okW, errW = pcall(function()
            while not result do
                if (planPacesLeft or 0) <= 0 then
                    -- Keep partial work. Only the main thread may advance frames.
                    advance = nil
                    M.planFallbacks = (M.planFallbacks or 0) + 1
                    local frames = 0
                    repeat
                        resume()
                        if not result then
                            frames = frames + 1
                            emu.frameadvance()
                        end
                    until result
                    if Budget.note_unplanned and frames >= (Budget.UNPLANNED_FRAMES or 2) then
                        Budget.note_unplanned(frames, string.format("the hunt's round wasn't planned after %d paces", M.PLAN_PACES), "hunt.think")
                    end
                    break
                end
                planPacesLeft = planPacesLeft - 1
                local keep, why = advance(slice, finished)
                if not keep then
                    interrupted, walkError = true, why
                    return
                end
            end
        end)
        Warmup.front = front
        if not okW then error(errW, 0) end
        if interrupted then return end
        if not result[1] then
            -- (something in it wanted a frame of its own - only the main
            -- thread may advance one: here then, on the spot, and said so
            -- it can be planned properly)
            if tostring(result[2]):find("inside a background plan", 1, true) then
                if Budget.note_unplanned then
                    Budget.note_unplanned(0, "the hunt's thinking advanced a frame in the background: " .. tostring(result[2]), "hunt.think")
                end
                return fn(...)
            end
            error(result[2], 0)
        end
        return table.unpack(result, 2, result.n)
    end
    local function ready()
        return M.joey and M.joey.ready and M.joey.ready() or false
    end
    -- Weekly windows open on a game day or rotation change. The
    -- remaining timers are retries after a failed trip or phone call.
    local function retry_at()
        local deadline, now = math.huge, os.time()
        local function consider(at, wait)
            if at and at + wait > now then deadline = math.min(deadline, at + wait) end
        end
        local j, c = M.joey, M.callers
        if j and j.state and j.state.joeyTriedAt then consider(j.state.joeyTriedAt, j.RETRY_MINUTES * 60) end
        if c and c.state then
            for _, r in pairs(c.state.tries or {}) do consider(r.at, c.RETRY_MINUTES * 60) end
            for _, r in pairs(c.state.calls or {}) do consider(r.at, c.CALL_RETRY_MINUTES * 60) end
            for _, r in pairs(c.state.fights or {}) do consider(r.noRouteAt, c.NO_ROUTE_WAIT) end
        end
        -- (one already past is the round's to clear - skipping(): counted
        -- here it would end every pace, and every bit of thinking, at once)
        for _, untilTime in pairs(unreachable) do
            if untilTime > now then deadline = math.min(deadline, untilTime) end
        end
        return deadline
    end
    local function day()
        if State.clock then return (State.clock()) end
    end
    -- What a round has to look at when it changes: the time of day, the
    -- day, Joey and the callers ready, a retry come due, chat's wishes, a
    -- Center asked for, the box filled. mark: how they stood at the last
    -- look - a round's start, and again right before the pacing (pacing:
    -- a Center or a move asked for by then - after the round's own look at
    -- them - counts as new: the pacing ends for it at once).
    local mark = {rematches = {}, swarms = {}, retry = math.huge}
    local function snapshot(pacing)
        mark = {time = (State.time_of_day() or "DAY"):lower(), day = day(), joey = ready(), retry = retry_at(),
            rematches = {}, swarms = {},
            switch = (not pacing) and M.switch_want or nil, lead = (not pacing) and M.lead_want or nil,
            need = (not pacing) and M.needCenter or nil,
            hold = (chatHold and os.time() >= chatHold.till) and true or false}
        local c = M.callers
        for id, t in pairs(c and c.TRAINERS or {}) do
            if t.ready then mark.rematches[id] = c.ready(id) end
            if t.swarm then mark.swarms[id] = c.swarm_on(id) end
        end
    end
    local function phone_changed()
        if ready() ~= mark.joey then return true end
        for id, was in pairs(mark.rematches) do
            if M.callers.ready(id) ~= was then return true end
        end
        for id, was in pairs(mark.swarms) do
            if M.callers.swarm_on(id) ~= was then return true end
        end
        return false
    end
    -- (what's new besides chat's own requests and a full box)
    local function other_news()
        return M.needCenter ~= mark.need
            or (State.time_of_day() or "DAY"):lower() ~= mark.time
            or phone_changed() or day() ~= mark.day or os.time() >= mark.retry
            or ((chatHold and os.time() >= chatHold.till) and not mark.hold)
            or false
    end
    local function came_up()
        return M.switch_want ~= mark.switch or M.lead_want ~= mark.lead or boxFilled
            or (opts.should_stop and opts.should_stop())
            or other_news()
            or false
    end
    -- Where a trip that starts now is planned from: the spot's own tile
    -- while it paces there (that plan serves every tile of the spot), else
    -- where it stands.
    local function trip_from()
        local w = State.where()
        if ground and ground.key == w.map then return ground.from end
        return {map = w.map, x = w.x, y = w.y, face = State.facing()}
    end
    local function arm()
        advance = ground and function(slice, finished)
            -- (off to another spot, and not in the old one's grass any more)
            if leaving and ground ~= leaving and not on_ground() then
                ground = leaving.step and leaving or nil
            end
            -- (nothing more at the party's and the box's last place: a shiny met now couldn't be caught)
            if boxFilled or not ground or came_up() then
                if boxFilled or not ground then advance = nil end
                return false
            end
            local walked, err = ground.step(slice, finished)
            if not walked then
                advance = nil
                return false, err
            end
            -- Restart from fresh ownership after a catch, and for anything
            -- that came up, charging the retry to the same movement limit.
            if refreshNeeded or came_up() then return false end
            return true
        end or nil
    end
    -- The way to spot e, thought out with the round's paces: what bound_for
    -- takes. nil: interrupted, or it's where it is already.
    local function way_to(e)
        if not ground or not e or ground.id == e.id or (leaving and leaving.id == e.id) then return nil end
        return think(function()
            local k = key_of_const(e.map)
            local water = e.method == "surf"
            local from, found = nil, nil
            if on_ground() then
                from = ground.from
                found = k and M.ground_pair(k, from, flag, water)
            end
            found = found or (k and spot_tiles(k, flag, water))
            if found and Walker.warm_walk then
                local w = State.where()
                from = from or {map = w.map, x = w.x, y = w.y, face = State.facing()}
                if from.map ~= k then Walker.warm_walk(from, {map = k, x = found[1], y = found[2]}, o) end
            end
            return {id = e.id, key = k, pair = found or nil}
        end)
    end
    -- That spot is the one now: every pace and trip from here on goes there.
    local function bound_for(at)
        if not at then return end
        leaving = at
        o.warmReturn, o.warmGoal = nil, nil
        local pair, key = at.pair, at.key
        if not pair then return end
        at.from = {map = key, x = pair[1], y = pair[2]}
        at.opts = function() return o end
        local second = false
        at.step = function(slice, finished)
            local w = State.where()
            -- (there before the thinking's done: to and fro on its two tiles)
            if w.map == key then
                if w.x == pair[1] and w.y == pair[2] then second = true
                elseif w.x == pair[3] and w.y == pair[4] then second = false end
            else second = false end
            local x, y = pair[second and 3 or 1], pair[second and 4 or 2]
            local po = {}
            for k, v in pairs(o) do po[k] = v end
            local doneWas = o.done
            po.done = function() return refreshNeeded or came_up() or (doneWas ~= nil and doneWas()) end
            local success, ok, why = pcall(Walker.go, {map = key, x = x, y = y, pacing = true, onMoving = slice, pause = finished,
                approach = (w.map == key and math.abs(x - w.x) + math.abs(y - w.y) > 1) or nil}, po)
            if not success then error(ok, 0) end
            if not ok and tostring(why):match("^no route") then
                -- (the round's own look at the way there says so, and what then)
                ground, leaving, advance = nil, nil, nil
                o.warmReturn, o.warmGoal = nil, nil
                return false
            end
            if not ok then return false, why end
            return true
        end
        if Walker.warm_walk then
            o.warmReturn = function(from) Walker.warm_walk(from, {map = key, x = pair[1], y = pair[2]}, o) end
            o.warmGoal = Walker.goal_tag and Walker.goal_tag({map = key, x = pair[1], y = pair[2]}) or nil
        end
    end
    while true do
        if walkError then return false, walkError end
        interrupted = false
        if opts.should_stop and opts.should_stop() then return false, "stopped" end
        -- (the thinking of this round: while it paces on, or walks back
        -- from a trip - unless the party and the box are full, then not a
        -- pace more before the Center)
        planPacesLeft = M.PLAN_PACES
        local boxJustFilled = boxFilled
        if boxFilled then
            boxFilled, advance = false, nil
        elseif ground and not advance then
            arm()
        end
        -- (chat asks for another spot or another lead, and nothing else is
        -- new since the last round looked - nothing caught, no call, the
        -- same time of day: that round's view is this one's)
        local chatWay = nil             -- (chat's spot, its way still to be thought out)
        local chatFirst = false         -- (this round thinks on the spot until chat has its answer)
        local chatOnly = advance ~= nil and seen ~= nil and (M.switch_want ~= nil or M.lead_want ~= nil)
            and not next(caughtSince) and not other_news()
            and seen.time == (State.time_of_day() or "DAY"):lower()
        -- (news since the last round: its view is no answer to a later vote either)
        if other_news() then seen = nil end
        snapshot()
        -- (a side trip first of all - the contest on contest days, and one
        -- still running after a restart before anything else walks or opens
        -- a menu (review, 2026-11-15): then the plan again, from where it
        -- is - a catch there, the time of day moved on)
        -- (at most M.TRIPS_IN_A_ROW trips without a round of hunting between)
        refreshNeeded = false
        -- Chat's request, answered now - not after the round's thinking has
        -- had its paces in the grass, where a battle (a catch takes minutes)
        -- would keep chat waiting (the replay test's chat_switch, 2026-12-21:
        -- one run in three never got its answer). With nothing else new, a
        -- yes is given from the last round's own view, and the thinking goes
        -- with the next paces as ever. Anything else - something caught
        -- since, a call, a no to give: this one round thinks on the spot, as
        -- every round with a request did before, and answers further down.
        if advance and (M.switch_want ~= nil or M.lead_want ~= nil) then
            if chatOnly then
                local want = M.switch_want
                if want and want.id ~= nil and seen.spot and not seen.cant then
                    local skip, alt = skipping(), nil
                    for _, e in ipairs(seen.scored or {}) do
                        if e.time == seen.time and e.id == want.id and not skip[e.id] and (e.roll or M.roll_weight(e)) > 0 then alt = e end
                    end
                    if alt and alt.id ~= seen.spot.id and alt.kind ~= "swarm" then
                        -- (on its way back to the grass: the way to the new
                        -- spot first, a few steps on - then it turns there at once)
                        local at = nil
                        if not on_ground() then
                            at = way_to(alt)
                            if interrupted then goto continue end
                        end
                        M.switch_want, mark.switch = nil, nil
                        say(string.format("Chat voted to switch location: leaving %s for %s.", M.spot_label(seen.spot, map_name), M.spot_label(alt, map_name)))
                        rollMap, rollTime = alt.id, seen.time
                        chatHold = {id = alt.id, till = os.time() + (tonumber(want.hold) or M.CHAT_HOLD)}
                        chatPick = {id = alt.id, time = seen.time}
                        bound_for(at)
                        chatWay = alt
                        if want.done then pcall(want.done, M.spot_label(alt, map_name), nil) end
                    end
                end
                local lead = M.lead_want
                if lead and M.lead_info and M.lead_info.can and M.lead_set then
                    M.lead_want, mark.lead = nil, nil
                    local done, why = false, "the bot needs the front itself right now"
                    local okS, d, w = pcall(M.lead_set, lead.fp)
                    if okS then done, why = d == true, w else why = tostring(d) end
                    if done then orderDue = true end
                    if lead.done then pcall(lead.done, done, why) end
                end
            end
            if M.switch_want ~= nil or M.lead_want ~= nil then advance, chatFirst = nil, true end
            seen = nil      -- (the answer changes what the next request finds)
            if chatWay and advance then
                bound_for(way_to(chatWay))
                if interrupted then goto continue end
            end
        end
        local due = true
        if advance and M.side_due then
            local ok, result = think(pcall, M.side_due)
            due = not ok or result
            if interrupted then goto continue end
        end
        if due and M.side_trip and tripsInARow < M.TRIPS_IN_A_ROW then
            local okT, stopT, did = pcall(M.side_trip, (State.time_of_day() or "DAY"):lower())
            if not okT then say("(The side trip went wrong: " .. tostring(stopT) .. " - hunting on.)")
            elseif stopT then return false, stopT
            elseif did then
                tripsInARow = tripsInARow + 1
                lastMap, orderDue = nil, true
                goto continue
            end
        end
        tripsInARow = 0
        -- (the party and the box just filled by a catch: straight to a
        -- Center, where the box is changed - not a pace more here, and
        -- nothing thought out standing here first either: the round's
        -- thinking comes on the walk back. Still full after that visit: the
        -- check further down says "box full", as ever.)
        if boxJustFilled and Walker.nearest_center and Walker.heal_at and Walker.center_name then
            local count, full = C.catch_counts()
            if count and full and boxTried ~= C.current_box() then
                local c = Walker.nearest_center(trip_from(), flag)
                if c then
                    boxTried = C.current_box()
                    say(string.format("Box %d is full - changing to a box with room at the PC - to the %s.", C.current_box(), Walker.center_name(c.key)))
                    local stop = Walker.heal_at(c, {}, o, say)
                    if stop then return false, stop end
                    lastMap = nil
                    goto continue
                end
            end
        end
        local plan, owned = think(function()
            local all = C.all()
            if advance and Walker.supply and Walker.supply.refresh then
                Walker.supply.refresh(all)
            end
            return Goals.plan(section, all, {allShiny = opts.allShiny}), all
        end)
        if interrupted then goto continue end
        lap("thinking")
        caughtSince = {}        -- (what was caught till now is in this plan)
        M.tell_overlay(plan, opts)
        -- (the keepers' evolutions are stopped; friendship copies ride along
        -- in the party - the steps raise it)
        if Walker.fighter then Walker.fighter.no_evolve = plan.keepers end
        if Walker.teamer then
            local keep = {}
            for _, e in ipairs(plan.evolve) do
                for _, step in ipairs(e.path or {}) do if step[1] == "happiness" and e.fp then keep[e.fp] = true end end
            end
            Walker.teamer.keep = keep
        end
        -- (the hunt's job is catching: once nothing's left to catch, it's over -
        -- what's still to evolve is the next part's)
        local toCatch = 0
        for _, c in ipairs(plan.catch) do toCatch = toCatch + c.need end
        if toCatch == 0 then
            if opts.on_targets then pcall(opts.on_targets, {}) end
            if trainingFp and M.training then M.training.restore() end   -- (the team's own order again)
            local ev = 0
            for _, e in ipairs(plan.evolve) do if e.blocking then ev = ev + 1 end end
            if opts.on_stage then
                pcall(opts.on_stage, ev > 0 and "EVERY SHINY CAUGHT - EVOLVING"
                    or ("EVERY SHINY CAUGHT - ON TO " .. string.upper(section.leader or "the gym")))
            end
            if ev > 0 then
                say(string.format("Every shiny %s holds up is caught - %d evolution%s still to do before %s.", section.leader or "the gym",
                    ev, ev == 1 and "" or "s", section.leader or "the gym"))
            else
                say(string.format("Every shiny %s holds up is caught (%d forms)!", section.leader or "the gym", plan.blockingTotal))
            end
            return true
        end
        if opts.on_stage then pcall(opts.on_stage, nil) end     -- (hunting: the targets show)
        -- (the box: 6 in the party and 20 in the current box - a catch would
        -- have nowhere to go: to a Center, where the teamer changes to a box
        -- with room - it saves the game; still full after that: every box is)
        local count, boxFull = C.catch_counts()
        if not count then boxFull = #C.party() >= 6 and #(C.box(C.current_box()) or {}) >= 20 end
        if boxFull then
            if boxTried == C.current_box() then return false, "box full" end
            boxTried = C.current_box()
            M.needCenter = string.format("Box %d is full - changing to a box with room at the PC", C.current_box())
        end
        -- (balls running low: buy more, or earn the money from Joey)
        -- (not while the party and the box are full: the Center below
        -- changes boxes first - an errand's walk catches too, and with
        -- nowhere for a catch to go the game refuses every ball: the replay
        -- test, 2026-11-15 - the phone errand met a Snubbull on Route 34 and
        -- threw "a ball" 100 times)
        -- (Joey's rematch or a Mart about to send it off: that walk's way
        -- first - there in a moment when the spot's own plans are in, else
        -- it paces on while it's found)
        if M.joey and not boxFull and advance and M.joey.pending_trip and Walker.warm_joey then
            local okT, trip = pcall(M.joey.pending_trip)
            if okT and trip then
                think(function()
                    local from, po = trip_from(), ground and ground.opts() or o
                    if trip == "shop" then Walker.warm_errands(from, po, M.joey.shop_skip)
                    else Walker.warm_joey(from, po, M.joey.shop_skip, true, ground and ground.from) end
                end)
                if interrupted then goto continue end
            end
        end
        if M.joey and not boxFull then
            local jo = {}
            for k, v in pairs(opts) do jo[k] = v end
            jo.hunting = true
            jo.warmReturn, jo.warmGoal = o.warmReturn, o.warmGoal
            jo.catch = true
            if opts.allShiny then
                jo.catch_species = {}
                for _, c in ipairs(plan.catch) do if (c.need or 0) > 0 then jo.catch_species[c.species] = true end end
                for _, c in ipairs(plan.prizes or {}) do if (c.need or 0) > 0 then jo.catch_species[c.species] = true end end
            else
                jo.catch_species = o.catch_species
            end
            -- (its own copy of the list: a species caught on the way is
            -- crossed off it too, or the way back catches one more than
            -- needed - review, 2026-11-14)
            jo.on_caught = function(sp, lv, caught)
                if caught and jo.catch_species and jo.catch_species ~= o.catch_species then jo.catch_species[sp] = nil end
                if o.on_caught then o.on_caught(sp, lv, caught) end
            end
            jo.on_shiny = o.on_shiny
            local stop = M.joey.look_after(jo)
            if stop then return false, stop end
            if M.callers then
                if M.callers.context and not refreshNeeded then
                    local ok, ctx = pcall(M.callers.context, owned)
                    if ok then jo.ctx = ctx end
                end
                local okC, stopC = pcall(M.callers.look_after, jo)
                if not okC then say("(The phone went wrong: " .. tostring(stopC) .. ")")
                elseif stopC then return false, stopC end
            end
            -- (an errand done is no news to the rest of this round)
            snapshot()
        end
        -- (a fighter under the training target: it leads, the wild ones not
        -- being caught are fought - switch-training)
        local tr = M.training and think(M.training.next)
        if interrupted then goto continue end
        if tr then
            o.fight_wild, o.trainee = true, tr.fp or true      -- (who: the walker checks it's in front)
            if trainingFp ~= tr.fp then
                say(string.format("Training %s (Lv %d) to Lv %d while hunting%s: it leads, a teammate finishes the fights - both get the EXP.",
                    Goals.name(tr.species), tr.level, tr.target, tr.why and (" (" .. tr.why .. ")") or ""))
                trainingFp = tr.fp
            end
            M.training.front(tr.fp)
        elseif trainingFp then
            o.fight_wild, o.trainee = nil, nil
            trainingFp = nil
            say("The team's at its training target - back to running from everything not wanted.")
            M.training.restore()
        end
        -- (nobody training: the catcher in front - checked every
        -- ORDER_CHECK_SECONDS and put back through the party menu if not,
        -- whatever put it out of order; no Center needed)
        local function check_order(force)
            if tr or not (M.training and M.training.ensure_order) then return end
            if not force and os.time() - orderCheckedAt < M.ORDER_CHECK_SECONDS then return end
            orderCheckedAt = os.time()
            local okO, errO = pcall(M.training.ensure_order)
            if not okO then say("(Checking the hunting order failed: " .. tostring(errO) .. ")") end
            if not okO or errO == false then
                orderCheckedAt = os.time() - M.ORDER_CHECK_SECONDS + M.ORDER_RETRY_SECONDS
                return false
            end
        end
        -- (the healer - Milk Drink, Softboiled - tops them up first, and
        -- its own HP doesn't count: it doesn't fight in the grass)
        if (not tr or M.needCenter) and Walker.bag and Walker.heal_at then
            local function find_low()
                local party = Walker.bag.party()
                local h = Walker.healer_index and Walker.healer_index(C.party())
                local low = nil
                local riding = Walker.passengers and Walker.passengers() or {}
                for i, p in ipairs(party) do
                    local hpLow = i ~= h and p.hp < M.HUNT_HP * p.maxhp
                    if not p.egg and not riding[i] and p.maxhp > 0 and (hpLow or (p.hp > 0 and p.status ~= 0) or p.hp == 0) then
                        low = low or p
                    end
                end
                return low
            end
            local low = (not tr) and find_low() or nil
            if low and low.hp > 0 and low.status == 0 and Walker.field_heal and Walker.field_heal(1, {say = say}) > 0 then
                low = find_low()
                if not low then say("The healer topped the team up - hunting on, no Center needed.") end
            end
            local sig = low and (low.species .. ":" .. low.hp .. ":" .. low.status) or nil
            local why = M.needCenter
            if why then M.needCenter = nil end
            mark.need = M.needCenter
            if (low and sig ~= healTried) or why then
                -- (which Center: looked up while it paces on - from the
                -- spot's own plans that's a moment)
                local c = think(function()
                    local from = trip_from()
                    local found = Walker.nearest_center(from, flag)
                    if found and Walker.warm_walk and World.talk_spots then
                        local wo = {}
                        for k, v in pairs(o) do wo[k] = v end
                        wo.noPickup = true          -- (a walk to the nurse picks nothing up)
                        Walker.warm_walk(from, {map = found.key, tiles = World.talk_spots(found.key, found.nurse[1], found.nurse[2])}, wo)
                    end
                    return found
                end)
                if interrupted then
                    M.needCenter = M.needCenter or why       -- (asked for again by the next round)
                    goto continue
                end
                if low then healTried = sig end
                if c then
                    if low then
                        say(string.format("Hunting at full strength: %s is at %d/%d HP%s - to the %s first.", Goals.name(low.species), low.hp, low.maxhp,
                            low.status ~= 0 and " with a status" or "", Walker.center_name(c.key)))
                    else
                        say(string.format("%s - to the %s.", why, Walker.center_name(c.key)))
                    end
                    local stop = Walker.heal_at(c, {}, o, say)
                    if stop then return false, stop end
                    lastMap = nil       -- (say where the hunt goes on - back to the same spot, no new roll)
                    snapshot()
                end
            end
        end
        local time = (State.time_of_day() or "DAY"):lower()
        local remaining = 0
        for _, c in ipairs(plan.catch) do remaining = remaining + c.need end
        if chatHold and (rollMap ~= chatHold.id or time ~= rollTime) then chatHold = nil end
        if chatHold and os.time() >= chatHold.till then
            say("Chat's pick has had its time - back to the plan's own roll.")
            chatHold, rollMap = nil, nil
        end
        local stay = (time == rollTime) and rollMap or nil
        -- (the time of day changed: the spot rolled for it beforehand)
        if not stay and time ~= rollTime and time == preTime then stay = preMap end
        local skip = skipping()
        local spot, scored, odds, planned = think(M.choose, section, plan, time, stay, skip)
        if interrupted then goto continue end
        if stay and spot and spot.id == stay then odds = nil end
        lap("round: before the spot")
        M.save_need(section, plan)
        lap("round: save_need")
        -- (the plan, each time it changes - after a catch)
        if planned then
            local text = M.describe_plan(scored, function(m) local k = key_of_const(m); return k and World.map(k).name or m end)
            if text ~= planSaid then
                planSaid = text
                say(string.format("Hunt plan - each time of day's hours, to catch every shiny still needed soonest: %s.", text))
            end
        end
        lastRemaining = remaining
        local moved = (not stay) or (spot ~= nil and spot.id ~= rollMap)
        local rolledBefore, timeBefore = rollMap, rollTime
        -- (the way there now: once it's the one, no pace goes back to the
        -- old spot - unless it paces for something else than the roll anyway)
        if moved and spot and advance and not elsewhere then
            local at = way_to(spot)
            if interrupted then goto continue end
            bound_for(at)
        end
        rollMap, rollTime = spot and spot.id, time
        -- (errandDue: a TM trip the flood wasn't ready for - once it is)
        if (moved or errandDue and not Warmup.planning("items: where it can walk")) and M.errand then
            -- (the ways to what lies about, before it decides to go)
            if advance and M.rotation_items and M.rotation_items.warm_tm then
                think(function()
                    for i = 1, M.rotation_items.TRIP_TRIES or 0 do M.rotation_items.warm_tm(nil, i) end
                end)
                -- (not looked at yet: the next round rolls as this one did)
                if interrupted then rollMap, rollTime = rolledBefore, timeBefore; goto continue end
            end
            local items = M.rotation_items
            if items then items.way_on, items.way_goal = o.warmReturn, o.warmGoal end
            local okE, why = pcall(M.errand)
            errandDue = items ~= nil and items.trip_waits == true
            if items then items.way_on, items.way_goal = nil, nil end
            if not okE then say("(The errand went wrong: " .. tostring(why) .. " - hunting on.)") end
            if moved or (okE and why) then lastMap = nil end
        end
        local roleSp, roleJob = nil, nil
        local roleHere = false
        if M.role_species then roleSp, roleJob = think(M.role_species, time) end
        if interrupted then goto continue end
        if roleSp and #roleSp > 0 then
            local rs, best = think(M.role_spot, section, time, roleSp, scored)
            if interrupted then goto continue end
            if rs and not skip[rs.id] then
                spot = rs
                roleHere = true
                odds = nil
                rollMap = nil          -- (once it's caught: a fresh roll)
                local k = key_of_const(best.map)
                local note = string.format("Off to %s for a %s - the %s (%d%% of encounters there now).", k and World.map(k).name or best.map,
                    Goals.name(roleSp[1]), roleJob or "catcher", math.floor(best.pct + 0.5))
                if note ~= roleSpotSaid then say(note); roleSpotSaid = note end
            end
        end
        local grindMap, grindRate = nil, nil
        local grindHere = false
        if tr and not roleHere and not (spot and spot.kind == "swarm") then
            grindMap = section.grind
            if not grindMap and M.train_map then
                local okG, mp, _, rate = think(pcall, M.train_map, time, tr.fp)
                if interrupted then goto continue end
                if okG then grindMap, grindRate = mp, rate end
            end
        end
        if grindMap and not skip[grindMap] then
            local g = nil
            for _, e in ipairs(scored or {}) do if e.id == grindMap and e.time == time then g = e end end
            g = g or {map = grindMap, id = grindMap, method = "walk", time = time,
                species = {}, onlyNow = {}, value = 0, share = 0, weight = 0}
            if not spot or spot.id ~= g.id then
                local why = section.grind and "the section's grinding map"
                    or (grindRate and string.format("the most EXP for it, ~%d a minute", math.floor(grindRate * 60 + 0.5)) or "the most EXP for it")
                local note = string.format("Training %s: on %s meanwhile (%s)%s.", Goals.name(tr.species), M.spot_label(g, map_name), why,
                    spot and (" - back to " .. M.spot_label(spot, map_name) .. " once it's trained") or "")
                if note ~= grindSaid then say(note); grindSaid = note end
            end
            spot, odds = g, nil
            grindHere = true
        end
        -- Chat moves the hunt on: among the spots the plan
        -- gives hours now, the one it's at left out - places the hunt would
        -- go to anyway (M.switch_info's options: the three with the most
        -- hours). The pick is kept like a rolled spot, till the time of day
        -- changes - and for M.CHAT_HOLD seconds at most (chatHold, above).
        -- Not while a team member is being caught or trained, nor off a
        -- swarm (those come first). Answered either way: where to, or why
        -- not. (No spot asked for - want.id nil: another roll.)
        local function cant_switch()
            if not spot then return "nothing still needed shows up right now" end
            if roleHere then return "the bot is catching a team member" end
            if grindHere then return "the bot is training its team" end
            if spot.kind == "swarm" then return "a swarm is on" end
            for _, e in ipairs(scored or {}) do
                if e.time == time and e.id ~= spot.id and not skip[e.id] and (e.roll or M.roll_weight(e)) > 0 then return nil end
            end
            return "there's nowhere else to hunt right now"
        end
        -- (chat's spot taken at this round's start: put there as the vote's
        -- own lines below do it - whatever the roll above kept)
        if chatPick then
            local pick = chatPick
            chatPick = nil
            if pick.time == time and spot and not roleHere and not grindHere and spot.kind ~= "swarm" then
                for _, e in ipairs(scored or {}) do
                    if e.time == time and e.id == pick.id and not skip[e.id] and (e.roll or M.roll_weight(e)) > 0 then
                        spot, odds = e, nil
                        rollMap, rollTime = e.id, time
                    end
                end
            end
        end
        if M.switch_want then
            local want = M.switch_want
            M.switch_want, mark.switch = nil, nil
            local moved, why = nil, cant_switch()
            if not why then
                local alt, altOdds = nil, nil
                if want.id ~= nil then
                    for _, e in ipairs(scored or {}) do
                        if e.time == time and e.id == want.id and not skip[e.id] and (e.roll or M.roll_weight(e)) > 0 then alt = e end
                    end
                    if not alt then why = "that spot has nothing for the bot right now" end
                else
                    local sk = {}
                    for k, v in pairs(skip) do sk[k] = v end
                    sk[spot.id] = true
                    local rolled, _, rolledOdds = M.choose(section, plan, time, nil, sk)
                    alt, altOdds = rolled, rolledOdds
                    if not alt then why = "there's nowhere else to hunt right now" end
                end
                if alt and alt.id ~= spot.id and alt.kind ~= "swarm" then
                    say(string.format("Chat voted to switch location: leaving %s for %s.", M.spot_label(spot, map_name), M.spot_label(alt, map_name)))
                    moved, spot, odds = alt, alt, altOdds
                    rollMap, rollTime = alt.id, time
                    chatHold = {id = alt.id, till = os.time() + (tonumber(want.hold) or M.CHAT_HOLD)}
                elseif alt and hunted and hunted.id ~= alt.id and not (chatHold and chatHold.id == alt.id) then
                    -- (this round's own roll landed on chat's spot - but the
                    -- bot is still at, or on its way from, the old one)
                    say(string.format("Chat voted to switch location: leaving %s for %s.", M.spot_label(hunted, map_name), M.spot_label(alt, map_name)))
                    moved, odds = alt, nil
                    chatHold = {id = alt.id, till = os.time() + (tonumber(want.hold) or M.CHAT_HOLD)}
                elseif alt then
                    why = "the bot is there already"
                end
            end
            if want.done then pcall(want.done, moved and M.spot_label(moved, map_name) or nil, why) end
        end
        lap("round: the spot")
        M.location_odds = M.odds_view(scored, time, skip, map_name)
        -- (what chat could do now: data/chat.lua asks before it opens a
        -- poll - the other spots with the most hours now, three at most)
        do
            local why, options = cant_switch(), {}
            if not why then
                local list = {}
                for _, e in ipairs(scored or {}) do
                    if e.time == time and e.id ~= spot.id and not skip[e.id] and e.kind ~= "swarm" then
                        local w = e.roll or M.roll_weight(e)
                        if w > 0 then list[#list + 1] = {e = e, w = w} end
                    end
                end
                table.sort(list, function(a, b) if a.w ~= b.w then return a.w > b.w end; return tostring(a.e.id) < tostring(b.e.id) end)
                local seen = {}
                for i = 1, math.min(#list, 3) do
                    local name = M.short_label(list[i].e, map_name)
                    if seen[name] then name = name:sub(1, 11) .. i end
                    seen[name] = true
                    options[#options + 1] = {id = list[i].e.id, name = name}
                end
            end
            M.switch_info = {can = why == nil, why = why, options = options, at = os.time(),
                here = spot and M.spot_label(spot, map_name) or nil, lead = spot and M.short_label(spot, map_name) or nil}
            -- (this round's view, for a vote that comes before the next one has looked)
            seen = {time = time, spot = spot, scored = scored, plan = plan, cant = why}
            -- (the ways to the spots chat can vote for, from this one - after
            -- everything else that's planned ahead: a vote then moves it at
            -- once, not after minutes of working the way out)
            if Walker.warm_walk and World.route_stamp and World.pace_pair then
                local here, ids, list = spot, {}, {}
                for _, opt in ipairs(options) do
                    for _, e in ipairs(scored or {}) do
                        if e.time == time and e.id == opt.id and (e.method == "walk" or e.method == "surf") then
                            ids[#ids + 1] = tostring(e.id)
                            list[#list + 1] = e
                        end
                    end
                end
                local function from()
                    return ground and here and ground.id == here.id and ground.from or nil
                end
                local asked = tostring(here and here.id) .. "|" .. time .. "|" .. table.concat(ids, ",")
                if asked ~= chatPlanned then
                    chatPlanned = asked
                    Warmup.register("chat: the other spots", function()
                        local a = from()
                        if not a then return end
                        local fl = State.flag_checker(World.data.flags)
                        for _, e in ipairs(list) do
                            local k = key_of_const(e.map)
                            local found = k and M.ground_pair(k, a, fl, e.method == "surf")
                            if found then Walker.warm_walk(a, {map = k, x = found[1], y = found[2]}, o) end
                        end
                    end, function(catching)
                        local a = from()
                        if catching or not a or #list == 0 then return end
                        local stamp = World.route_stamp()
                        if stamp then return table.concat({stamp, tostring(a.map), a.x, a.y, time, table.concat(ids, ",")}, "|") end
                    end, true)
                end
            end
        end
        if spot and odds and #odds > 1 then
            local list = {}
            for i = 1, math.min(#odds, 5) do
                list[#list + 1] = string.format("%s %d%%", M.spot_label(odds[i][1], map_name), math.floor(odds[i][2] * 100 + 0.5))
            end
            say(string.format("Picked where to hunt (planned: %s): %s - furthest behind its share.", table.concat(list, ", "),
                M.spot_label(spot, map_name)))
        end
        lap("round: chat's choices")
        curTargets = spot and spot.species or {}
        if opts.on_targets then pcall(opts.on_targets, curTargets) end
        local leadList = {}
        if M.lead_for or M.lead_options then
            -- (and a Game Corner prize still needed that lives on this map -
            -- Abra on Route 35, caught wild too: it Teleports, so the trapper
            -- leads for it as well; the replay test, 2026-11-15 - "The Abra
            -- got away", the trapper in the box)
            for _, sp in ipairs(curTargets) do leadList[#leadList + 1] = sp end
            if spot and spot.map and plan and plan.prizes and #plan.prizes > 0 then
                local okS, all = think(pcall, Goals.spots, section)
                if interrupted then goto continue end
                for _, c in ipairs(okS and plan.prizes or {}) do
                    if (c.need or 0) > 0 then
                        for _, s in ipairs(all[c.species] or {}) do
                            if s.map == spot.map then leadList[#leadList + 1] = c.species; break end
                        end
                    end
                end
            end
        end
        lap("round: targets")
        if M.lead_for then
            local okL, changed = pcall(M.lead_for, leadList, spot)
            -- Both lead changes must take effect before the next walk.
            if okL and changed then leadChanged = true end
        end
        -- Chat picks who leads. M.lead_options (set by play) says who could
        -- lead here now, or why nobody may (a target that can get away,
        -- someone in training) - and takes chat's pick back when the bot
        -- needs the front itself; M.lead_set puts the poll's winner there.
        -- The order itself: check_order, below, as for the bot's own.
        if M.lead_options then
            local okI, info = pcall(M.lead_options, leadList, spot, tr ~= nil)
            M.lead_info = (okI and type(info) == "table") and info or nil
            if M.lead_info and M.lead_info.changed then orderDue = true end
            if not okI then say("(Chat's lead: " .. tostring(info) .. ")") end
        end
        lap("round: lead")
        if M.lead_want then
            local want = M.lead_want
            M.lead_want, mark.lead = nil, nil
            local done, why = false, "the bot needs the front itself right now"
            if M.lead_info and not M.lead_info.can then why = M.lead_info.why or why
            elseif M.lead_set then
                local okS, d, w = pcall(M.lead_set, want.fp)
                if okS then done, why = d == true, w else why = tostring(d) end
            end
            if done then orderDue = true end
            if want.done then pcall(want.done, done, why) end
        end
        -- (chat has its answer: what's left of this round - the next
        -- rotation, the way to a new spot - is thought out with the paces
        -- again, not standing)
        -- (where it hunts is settled: from here on no pace back to another spot)
        if spot and ground then
            if chatFirst and not advance and on_ground() then arm() end
            if ground.id == spot.id then leaving = nil
            elseif not (leaving and leaving.id == spot.id) then
                local at = way_to(spot)
                if interrupted then goto continue end
                bound_for(at)
            end
        end
        elsewhere = roleHere or grindHere
        if roll_mark() and roll_mark() ~= rollKept then
            rollKept = roll_mark()
            pcall(keep_roll, section, rollMap, rollTime, chatHold and chatHold.till)
        end
        if chatFirst and not advance and ground then arm() end
        -- The next rotation: rolled once per (time of day, catches left) -
        -- said in the log and shown as the overlay's NEXT ROTATION.
        local function place(e) return M.spot_label(e, map_name) end
        local nt = M.NEXT_TIME[time]
        local forKey = time .. "|" .. remaining .. "|" .. tostring(spot and spot.id)
        if nt and forKey ~= preFor then
            local nspot = think(M.choose, section, plan, nt, nil, skip)
            if interrupted then goto continue end
            preFor = forKey
            preMap, preTime = nspot and nspot.id, nt
            upcoming = nspot
            if not State.gs_where then
                local here = spot
                M.prepare_rotation(time, spot, nspot, o, function()
                    return ground and here and ground.id == here.id and ground.from or nil
                end)
            end
            preName = nspot and place(nspot) or nil
            local text = preName and string.format("%s - %s", M.TIME_TEXT[nt], preName) or string.format("%s - nothing to hunt then", M.TIME_TEXT[nt])
            if spot and nspot and nspot.id == spot.id then
                say(string.format("Staying in %s for the next rotation (%s).", preName, M.TIME_TEXT[nt]))
            else
                say(string.format("Next rotation, at %s: %s.", M.TIME_TEXT[nt], preName or "nothing still needed shows up then"))
            end
            if opts.on_next then pcall(opts.on_next, text) end
        end
        -- (every hour, and 30 minutes before the change: how long it stays)
        local function remind()
            if not spot or not State.clock then return end
            local okC, _, hh, mm = pcall(State.clock)
            if okC and hh then
                local left = M.minutes_left(time, hh, mm)
                local step = M.reminder_step(left)
                local rk = time .. "|" .. spot.id
                if rk ~= remindFor then remindFor, remindStep = rk, step
                elseif step < (remindStep or step) then
                    remindStep = step
                    say(M.reminder_text(place(spot), left, preName, preTime))
                end
            end
        end
        remind()
        lap("round: rotation")
        if not spot then
            ground, leaving, advance = nil, nil, nil
            o.warmReturn, o.warmGoal = nil, nil
            local soonest = nil
            for _, t in pairs(unreachable) do if not soonest or t < soonest then soonest = t end end
            -- (the side trip while it trains: every M.SIDE_TRIP_IDLE_SECONDS,
            -- made from here - between paces - and then the spare time is
            -- over: the hunt plans again. Review, 2026-11-15: a contest day
            -- went by during hours of spare-time levelling.)
            local sideStop, sideDid, sideAt = nil, false, os.time()
            local function still()
                if opts.should_stop and opts.should_stop() then return false end
                if (State.time_of_day() or "DAY"):lower() ~= time then return false end
                if sideStop or sideDid then return false end
                if M.side_trip and os.time() - sideAt >= M.SIDE_TRIP_IDLE_SECONDS then
                    sideAt = os.time()
                    local okT, stopT, didT = pcall(M.side_trip, time)
                    if not okT then say("(The side trip went wrong: " .. tostring(stopT) .. " - training on.)")
                    elseif stopT then sideStop = stopT; return false
                    elseif didT then sideDid = true; return false end
                end
                return not soonest or os.time() < soonest
            end
            local stop, did = nil, false
            if M.idle then
                if not waitingSaid then
                    if next(skip) then
                        say(string.format("No way to any spot for the %s right now - evolving and training the team meanwhile, then trying them again.", M.TIME_WORD[time] or time))
                    else
                        say(string.format("Nothing still needed shows up in the %s - evolving and training the team till the time of day changes.", M.TIME_WORD[time] or time))
                    end
                    waitingSaid = true
                end
                stop, did = M.idle(time, still)
                orderDue = true             -- (the hunting order checked once it hunts again)
                lastMap = nil
            end
            -- (the side trip's reason stops the hunt as at a round's start;
            -- a trip made: straight on to the next round, no wait)
            if sideStop then return false, sideStop end
            if sideDid and not stop then did = true end
            if stop == "stopped" or stop == "shiny" or stop == "box full" then return false, stop end
            if stop then
                say(string.format("Training meanwhile didn't work (%s) - waiting a minute instead.", tostring(stop)))
                did = false
            end
            if not did then
                if not M.idle and not waitingSaid then
                    if next(skip) then
                        say(string.format("No way to any spot for the %s right now - waiting, then trying them again.", time))
                    else
                        say(string.format("Nothing still needed shows up in the %s - waiting for the time of day to change.", time))
                    end
                    waitingSaid = true
                end
                -- (waiting for the time of day is a wait made on purpose: the
                -- never-stuck guard told so - data/guard.lua. Not when the
                -- training failed or no spot can be walked to: a recovery
                -- might fix those)
                local G = (not stop and not next(skip)) and package.loaded["data.guard"] or nil
                for _ = 1, 60 * 60 do
                    emu.frameadvance()
                    if G and G.alive then G.alive() end
                    if opts.should_stop and opts.should_stop() then return false, "stopped" end
                end
            end
        else
            waitingSaid = false
            -- (testing: the needed species at this spot are caught even when not shiny)
            if opts.allShiny then
                o.catch_species = {}
                for _, c in ipairs(plan.catch) do if c.need > 0 then o.catch_species[c.species] = true end end
                for _, c in ipairs(plan.prizes or {}) do if (c.need or 0) > 0 then o.catch_species[c.species] = true end end
            else
                local rc, why = nil, nil
                if M.role_catch then rc, why = think(M.role_catch, time, spot) end
                if interrupted then goto continue end
                o.catch_species, o.roleCatch = nil, nil
                if rc and next(rc) then
                    o.catch_species, o.roleCatch = rc, true
                    if why and why ~= roleSaid then say(why); roleSaid = why end
                end
            end
            local key = key_of_const(spot.map)
            if not key then return false, "no map " .. spot.map end
            -- (the headbutter in the party only at a tree spot - play)
            if M.on_spot then
                local okS, turned = pcall(M.on_spot, spot)
                if okS and turned then orderDue = true end
            end
            lap("round: on_spot")
            local walking = not (spot.method == "fish" or spot.method == "headbutt" or spot.method == "rocksmash")
            -- (the walking hunt's own set-up - the bike: on a copy of o, the
            -- round's pace walks only - review, 2026-11-15: opts.bike set on o
            -- itself went with every heal trip and Joey's walks after it.
            -- What the hook changed is kept apart (set/unset) and put on a
            -- fresh copy of o at each pace, so o's own changes - the catch
            -- list after a catch - still reach the walker.)
            local roundSet, roundUnset = {}, {}
            if walking and M.before_walk_hunt then
                local po = {}
                for k, v in pairs(o) do po[k] = v end
                local okB, stopB = pcall(M.before_walk_hunt, spot, po)
                if not okB then say("(Getting ready to hunt on " .. M.spot_label(spot, map_name) .. " went wrong: " .. tostring(stopB) .. " - hunting on.)")
                elseif stopB then return false, stopB
                else
                    for k, v in pairs(po) do if o[k] ~= v then roundSet[k] = v end end
                    for k in pairs(o) do if po[k] == nil then roundUnset[k] = true end end
                end
            end
            local function pace_opts()
                local po = {}
                for k, v in pairs(o) do po[k] = v end
                for k, v in pairs(roundSet) do po[k] = v end
                for k in pairs(roundUnset) do po[k] = nil end
                return po
            end
            -- The two tiles to pace on. This spot's own while it stays here
            -- (they're where its trips are planned from - and the hunt
            -- doesn't drift across the map round by round); a new spot's -
            -- with the way there - thought out while it still paces, before
            -- the party menu below: once that closes, the walk is known.
            -- (a Surf spot: pacing on the water - section 5 on)
            local pair
            if State.where().map == key then M.count_hours(time, tostring(spot.id), os.time()) end
            if walking then
                local kept = ground and ground.id == spot.id and ground.key == key and ground.pair
                    or leaving and leaving.id == spot.id and leaving.key == key and leaving.pair
                if M.patch_done(key, State.where().map, os.time(), time) then kept = nil end
                if kept then
                    local taken = World.blocked and World.blocked(key, flag) or {}
                    if taken[kept[1] .. "," .. kept[2]] or taken[kept[3] .. "," .. kept[4]] then kept = nil end
                end
                if kept then
                    pair = kept
                else
                    pair = think(function()
                        local found = spot_tiles(key, flag, spot.method == "surf")
                        local w = State.where()
                        if found and w.map ~= key and Walker.warm_walk then
                            Walker.warm_walk({map = w.map, x = w.x, y = w.y, face = State.facing()},
                                {map = key, x = found[1], y = found[2]}, pace_opts())
                        end
                        return found
                    end)
                    if interrupted then goto continue end
                end
            end
            lap("round: the ground")
            local ordered = check_order(orderDue or leadChanged)
            lap("round: order")
            if leadChanged and ordered == false and check_order(true) == false then
                return false, "could not put the new hunting lead in front"
            end
            orderDue, leadChanged = false, false
            if spot.id ~= lastMap or time ~= lastTime then
                local names = {}
                for _, sp in ipairs(spot.species) do names[#names + 1] = Goals.name(sp) end
                local why = ""
                if spot.onlyNow and #spot.onlyNow > 0 then
                    local own = {}
                    for _, sp in ipairs(spot.onlyNow) do own[#own + 1] = Goals.name(sp) end
                    local word = ({morn = "morning", day = "day", nite = "night"})[time] or time
                    why = string.format(" (%s-only: %s)", word, table.concat(own, ", "))
                end
                -- (a spot kept for a later hour - nothing needed there now:
                -- not "0% ... still needed - ." as it read, 2026-12-06)
                if #names == 0 then
                    say(string.format("Staying on %s (%s) - nothing needed here right now; waiting for the next rotation.%s",
                        M.spot_label(spot, map_name), time, why))
                else
                    say(string.format("Hunting on %s (%s): %d%% of encounters there are still needed - %s.%s", M.spot_label(spot, map_name), time,
                        math.floor(spot.share + 0.5), table.concat(names, ", "), why))
                end
                local note = string.format("%d of %d forms; to catch: ", plan.have, plan.total)
                local c = {}
                for _, e in ipairs(plan.catch) do if e.need > 0 then c[#c + 1] = Goals.name(e.species) .. " x" .. e.need end end
                note = note .. table.concat(c, ", ")
                if note ~= planNote then say(note .. "."); planNote = note end
                lastMap, lastTime = spot.id, time
            end
            if not walking then
                ground, leaving, advance, hunted = nil, nil, nil, spot
                o.warmReturn, o.warmGoal = nil, nil
                local stop, err = M.field_spot(section, spot, key, time, flag, o, say, cant_reach)
                if stop then return false, stop end
                if err == "reached" then centerTried[spot.id] = nil end
                goto continue
            end
            if not pair then
                ground, leaving, advance = nil, nil, nil
                o.warmReturn, o.warmGoal = nil, nil
                local stop = cant_reach(spot.id, M.spot_label(spot, map_name))
                if stop then return false, stop end
            end
            -- (1.2's walking pattern: a loop round the edge of the grass patch)
            -- (a new loop each round in a big patch: WalkLoop.pacer)
            lap("round: said")
            local pacer = pair and WalkLoop.pacer(World, key, pair, flag)
            local battlesSeen = Walker.battles or 0
            -- (a loop tile it's still on its way to - from across the map,
            -- after an item fetched or a restart away from the grass)
            local approachTo = nil
            -- (someone stood in the way of the last pace: the next tile round
            -- them by the pacing's own rules - as before, no waiting)
            local skipped = false
            local mine = nil        -- (this spot's own ground)
            -- A pace: the next tile of the loop - or, from another map, the
            -- walk to the spot. onMoving: the round's thinking gets its
            -- slices while the step is under way; finished() -> true ends
            -- the walk back after a step (the thinking is done - the round
            -- goes on from there, and the next pace picks the way up).
            local function step(onMoving, finished)
                -- (a battle since the last pace: a new round, a random way round)
                if (Walker.battles or 0) ~= battlesSeen then battlesSeen = Walker.battles or 0; if pacer.reshuffle then pacer:reshuffle() end end
                local w = State.where()
                -- Enter at the prepared grass tile, then randomize the loop as usual.
                local t
                if w.map ~= key then
                    t, approachTo = {pair[1], pair[2]}, nil
                elseif approachTo and not (approachTo[1] == w.x and approachTo[2] == w.y) then
                    t = approachTo          -- (still on its way there)
                else
                    t = pacer:next(w.x, w.y)
                end
                -- (a loop tile more than a step off: a walk to the spot like
                -- the one from another map - planned once, followed, and
                -- picked up again after the thinking has had its word; not
                -- looked for anew at every pace)
                local far = w.map == key and not skipped and math.abs(t[1] - w.x) + math.abs(t[2] - w.y) > 1
                approachTo = far and t or nil
                lap("round's end")
                local po = pace_opts()
                lap("pace options")
                -- (chat voted to move on while it's still on its way here -
                -- maps away at a round's start, catches on the way: the walk
                -- ends at its next plan, not at the spot. The replay test,
                -- 2026-11-24: six minutes on the way to Dark Cave after the
                -- vote had passed.)
                local doneWas = po.done
                -- A trip can span several maps and battles. Recheck the plan
                -- before continuing after a catch or a new phone event.
                local travelling = w.map ~= key
                po.done = function()
                    return M.switch_want ~= mark.switch or M.lead_want ~= mark.lead
                        or (travelling and (refreshNeeded or came_up()))
                        or (doneWas ~= nil and doneWas())
                end
                -- (pause: the thinking is done - the walk ends after the step
                -- it's on, wherever that is; the round goes on from there)
                local target = {map = key, x = t[1], y = t[2], pacing = true, onMoving = onMoving, pause = finished,
                    approach = far or nil,
                    -- (on into the tile after without a stop: no turn on the spot at every corner)
                    then_dir = w.map == key and pacer.peek and pacer.way(t, pacer:peek(t[1], t[2])) or nil}
                paceMap, paceOptions = key, po
                local success, ok, why = pcall(Walker.go, target, po)
                paceMap, paceOptions = nil, nil
                lap("the walk's end")
                if not success then error(ok, 0) end
                -- (no way to that tile, or the walk went wrong: not the
                -- same tile again - the loop's next, or the two tiles)
                skipped = ok and tostring(why):find("^skipped") ~= nil
                if not ok or skipped then approachTo = nil end
                if mine then
                    -- (still in this spot's grass: on the tile, or no more
                    -- than a step from where it was in it)
                    local at = State.where()
                    local was = mine.here
                    if at.map == key and (at.x == t[1] and at.y == t[2]
                        or was and was[2] == w.x and was[3] == w.y and math.abs(at.x - w.x) + math.abs(at.y - w.y) <= 1) then
                        mine.here = {key, at.x, at.y}
                        hunted = spot
                    else
                        mine.here = nil
                    end
                end
                if ok and M.on_pace then
                    local arrived = State.where().map == key
                    local okP, stopP = pcall(M.on_pace, arrived and spot or nil, po)
                    if not okP then
                        local msg = tostring(stopP)
                        if msg ~= onPaceErr then
                            onPaceErr = msg
                            say("(On the hunting map: " .. msg .. " - hunting on.)")
                        end
                    elseif stopP then return false, stopP end
                end
                lap("on_pace")
                if not ok and tostring(why):match("^no route") and not pacer.pairOnly then
                    -- (a loop tile we can't get to: the two tiles, as before)
                    pacer:fallback()
                    ok = true
                end
                if not ok and tostring(why):match("^no route") then
                    -- (not even the two tiles: as with no way there at all -
                    -- but another spot is chosen already: nothing about this
                    -- one matters now, and the new roll stays)
                    local newer = leaving or (rollMap ~= nil and rollMap ~= spot.id and not roleHere and not grindHere)
                    ground, leaving, advance = nil, nil, nil
                    o.warmReturn, o.warmGoal = nil, nil
                    if newer then return false end
                    local stop = cant_reach(spot.id, M.spot_label(spot, map_name))
                    if stop then return false, stop end
                    return false
                end
                if not ok then return false, why end
                if State.where().map == key then centerTried[spot.id] = nil end
                return true
            end
            -- (from now on the thinking paces here, and every trip is
            -- planned from this spot's own tile - o.warmReturn: the way
            -- back to it from wherever a trip ends)
            if pair then
                -- (the same spot as in the last round: still in its grass, if it was)
                mine = {id = spot.id, key = key, pair = pair, from = {map = key, x = pair[1], y = pair[2]}, step = step, opts = pace_opts,
                    here = ground and ground.id == spot.id and ground.here or nil}
                ground, leaving = mine, nil
                o.warmReturn = Walker.warm_walk and function(from)
                    local po = pace_opts()
                    Walker.warm_walk(from, {map = key, x = pair[1], y = pair[2]}, po)
                    -- (and what may come before that from there: Joey once
                    -- he's in the phone - his call can come on the way; the
                    -- next spot when the time of day turns within minutes)
                    if from.map == key then return end
                    if M.joey and Walker.warm_joey and M.joey.registered and (not M.joey.is_enabled or M.joey.is_enabled())
                        and M.joey.registered() then
                        Walker.warm_joey(from, po, nil, true, {map = key, x = pair[1], y = pair[2]})
                    end
                    local nxt = upcoming
                    if nxt and (nxt.method == "walk" or nxt.method == "surf") and nxt.id ~= spot.id and State.clock then
                        local okC, _, hh, mm = pcall(State.clock)
                        if okC and hh and M.minutes_left(time, hh, mm) <= 10 then
                            local k2 = key_of_const(nxt.map)
                            local found = k2 and M.ground_pair(k2, from, flag, nxt.method == "surf")
                            if found then Walker.warm_walk(from, {map = k2, x = found[1], y = found[2]}, po) end
                        end
                    end
                end or nil
                o.warmGoal = Walker.goal_tag and Walker.goal_tag({map = key, x = pair[1], y = pair[2]}) or nil
            end
            lap("round: the loop")
            arm()
            if other_news() then seen = nil end
            snapshot(true)
            mark.time = time
            hunted = hunted or spot
            for p = 1, pair and M.PACES or 0 do
                local ok, why = step()
                if not ok then
                    if why then return false, why end
                    break
                end
                -- (something to look at, a catch, or the round's paces done:
                -- the next round - thought out while it paces on)
                local news = came_up()
                lap("came_up")
                if news or refreshNeeded or p == M.PACES then break end
            end
        end
        ::continue::
    end
end

-- A fishing or tree spot: up to M.TRIES casts / Headbutts from a stand
-- tile there (data/world.lua stand_spots: nearest first), the battle each
-- time to the walker (Walker.interruptions: catch, run, fight - as in the
-- grass). Stand tiles where the speckle intro would pin the DVs are left
-- (field_hunt.pinned), and ones a cast says aren't water. Returns why to
-- stop, or nil and "reached" once it got there.
-- (["key|x,y"] = os.time it may be tried again: pinned, not water, no
-- way there - for M.BAD_STAND_SECONDS, then again: a passing blocker, a
-- cutscene; review, 2026-11-14)
local badStand = {}
M.BAD_STAND_SECONDS = 6 * 3600
local function bad(key, s) badStand[key .. "|" .. s.x .. "," .. s.y] = os.time() + M.BAD_STAND_SECONDS end
local function is_bad(key, s)
    local k = key .. "|" .. s.x .. "," .. s.y
    local t = badStand[k]
    if t and t <= os.time() then badStand[k] = nil; return false end
    return t ~= nil
end
-- Out of a map and back in (its rocks come back - a map load): through the
-- door nearest by steps, then back in through the same one. Nil, or why to
-- stop.
function M.reload_map(key, o, say)
    local m = World.map(key)
    local w = State.where()
    local here = {map = w.map, x = w.x, y = w.y, face = State.facing()}
    local flag = State.flag_checker(World.data.flags)
    local best, bestN
    for wi, wp in ipairs(m and m.warps or {}) do
        local wk, wx, wy = World.warp_dest(key, wi)
        if wk and wk ~= key then
            -- (where the warp really leaves you - out of the door: settled;
            -- the door tile itself is never reached by a step)
            wk, wx, wy = World.settle(wk, wx, wy)
            local okR, path = pcall(World.route, here, {map = wk, x = wx, y = wy}, {flag = flag})
            if okR and path and (not bestN or #path < bestN) then
                local bk, bx, by = World.settle(key, wp[1], wp[2])
                best, bestN = {wk, wx, wy, bx, by, bk}, #path
            end
        end
    end
    if not best then return "no way out to reload" end
    say("(Every rock here is smashed - out and back in, so they come back.)")
    local okW, ok, why = pcall(Walker.go, {map = best[1], tiles = {{best[2], best[3]}}}, o)
    if not okW then error(ok, 0) end
    if not ok and not tostring(why):match("^no route") then return why end
    local okB, okb, whyb = pcall(Walker.go, {map = best[6] or key, tiles = {{best[4], best[5]}}}, o)
    if not okB then error(okb, 0) end
    if not okb and not tostring(whyb):match("^no route") then return whyb end
    return nil
end
function M.field_spot(section, spot, key, time, flag, o, say, cant_reach)
    local F = M.field
    local label = M.spot_label(spot, map_name)
    if not (F and World.stand_spots) then
        say("(Fishing and Headbutt aren't set up - leaving " .. label .. " out.)")
        return cant_reach(spot.id, label)
    end
    -- (a tree spot with the headbutter still in the box: the Center that
    -- fetches it first - Hunt.on_spot asked for it - not a walk to the
    -- tree for nothing; review, 2026-11-14)
    if spot.method == "headbutt" and M.needCenter and F.party_knows_headbutt and not F.party_knows_headbutt() then return nil end
    if spot.method == "rocksmash" and not (F.rocksmash_try and F.party_knows_rocksmash and F.party_knows_rocksmash()) then
        say("(Nobody in the party knows Rock Smash - " .. label .. " waits.)")
        return cant_reach(spot.id, label)
    end
    local w = State.where()
    local here = {map = w.map, x = w.x, y = w.y, face = State.facing()}
    local want = {method = spot.method, kind = spot.kind ~= "swarm" and spot.kind or nil, tid = M.tid and M.tid() or 0}
    -- (reached from home and from where we stand, as play's water and tree counts)
    local fo = World.HOME and {from = {{map = World.key_of(World.HOME.name), x = World.HOME.x, y = World.HOME.y}, here}} or nil
    local stands = World.stand_spots(key, flag, want, here, fo) or {}
    local list = {}
    for _, s in ipairs(stands) do if not is_bad(key, s) then list[#list + 1] = s end end
    if #list == 0 then return cant_reach(spot.id, label) end
    -- (fishing: the rod on SELECT first - registered in the Pack once, as a
    -- player does; the best one the bot has)
    if spot.method == "fish" then
        local want = ({old = 0x3A, good = 0x3B, super = 0x3D})[spot.rod or "old"]
        if F.rod_registered() ~= want then
            local okR, why = F.register_rod(want, o)
            if not okR then
                say(string.format("(Couldn't put the %s Rod on SELECT: %s - leaving %s out.)", spot.rod or "Old", tostring(why), label))
                return cant_reach(spot.id, label)
            end
        end
    end
    local level = (spot.method == "headbutt" or spot.method == "rocksmash") and M.FIELD_LEVEL[spot.method] or M.FIELD_LEVEL[spot.rod or "old"] or 10
    -- (Rock Smash: each rock once a map load - every stand tried and gone,
    -- out through the nearest door and back in brings them all back)
    local gone = {}
    local i, reached = 1, false
    for _ = 1, M.TRIES do
        if o.should_stop and o.should_stop() then return "stopped" end
        local s = list[i]
        if not s then return cant_reach(spot.id, label) end
        -- (chat voted to move on: the walk here ends at its next plan - as in the grass)
        local doneWas = o.done
        o.done = function() return M.switch_want ~= nil or M.lead_want ~= nil or (doneWas ~= nil and doneWas()) end
        local okW, ok, why = pcall(Walker.go, {map = key, tiles = {{s.x, s.y, s.face}}}, o)
        o.done = doneWas
        if not okW then error(ok, 0) end
        if M.switch_want or M.lead_want then break end
        if not ok and tostring(why):match("^no route") then
            bad(key, s)
            i = i + 1
        elseif not ok then
            return why
        else
            reached = true
            local here2 = State.where()
            if here2.map ~= key or here2.x ~= s.x or here2.y ~= s.y then
                -- (a battle or a script moved us: walk back first)
            elseif select(3, F.pinned(level)) then
                -- (the speckle intro here would pin a wild one's DVs - no
                -- shiny could appear: another tile, for good. Pinned only by
                -- a higher LAST battle - a trainer, Joey: the cast goes on -
                -- that one battle here resets it to the spot's own level,
                -- and from then on the tile is fine; review, 2026-11-14)
                say(string.format("(Standing at %d,%d on %s, a wild one's DVs would be fixed by the battle's opening - moving to another spot.)",
                    s.x, s.y, World.map(key).name))
                bad(key, s)
                i = i + 1
            else
                local r
                if spot.method == "fish" then r = F.fish_cast(o)
                elseif spot.method == "rocksmash" then r = F.rocksmash_try(o)
                else r = F.headbutt_try(o) end
                -- (a rock smashed with no battle is gone till the map loads again)
                if spot.method == "rocksmash" then log(string.format("(Rock Smash at %d,%d facing %s: %s)", s.x, s.y, tostring(s.face), tostring(r))) end
                if r == "nothing" and spot.method == "rocksmash" then r = "no rock" end
                if r == "encounter" then
                    local stop = Walker.interruptions(o)
                    if stop then return stop end
                elseif r == "not a tree" or r == "surfing" then
                    -- (not facing it after all - a battle or a person turned
                    -- us; surfing: walk back to the shore) - the walk again
                elseif r == "not water" or r == "no headbutt" then
                    if r == "no headbutt" then
                        -- (the headbutter in the box: a Center visit is on its
                        -- way - Hunt.on_spot asked for it; else nobody can)
                        if M.needCenter then return nil end
                        say("(Nobody in the party knows Headbutt - " .. label .. " waits.)")
                        return cant_reach(spot.id, label)
                    end
                    bad(key, s)
                    i = i + 1
                elseif r == "no rock" then
                    gone[(s.tx or 0) .. "," .. (s.ty or 0)] = true
                    local left = false
                    for _, s2 in ipairs(list) do if not gone[(s2.tx or 0) .. "," .. (s2.ty or 0)] then left = true end end
                    if not left then
                        -- (every rock smashed: the map again - its rocks come back)
                        local stop = M.reload_map(key, o, say)
                        if stop == "no way out to reload" then
                            say("(" .. label .. ": every rock is smashed and there's no way out to bring them back - another spot.)")
                            return cant_reach(spot.id, label)
                        end
                        if stop then return stop end
                        gone, i = {}, 1
                    else
                        repeat i = i % #list + 1 until not gone[(list[i].tx or 0) .. "," .. (list[i].ty or 0)]
                    end
                elseif r == "no rocksmash" then
                    say("(Nobody in the party knows Rock Smash - " .. label .. " waits.)")
                    return cant_reach(spot.id, label)
                elseif r == "no rod" then
                    return cant_reach(spot.id, label)
                elseif r ~= "nothing" then
                    say("(" .. label .. ": " .. tostring(r) .. ")")
                end
            end
        end
        if (State.time_of_day() or "DAY"):lower() ~= time then break end
        if M.switch_want or M.lead_want then break end      -- (chat voted: the next round moves on)
    end
    return nil, reached and "reached" or nil
end

-- Chat's polls and the hunt (data/chat.lua, data/chat_poll.lua):
--   M.switch_info  {can, why, here, options = {{id, name}}, at} - where chat could send it now,
--                  set at every round's start; nil while it doesn't hunt
--                  (the story, a gym, the bot stopped): no vote opens then
--   M.switch_want  {id, hold, done = function(place, why)} - the location poll's winner: the round
--                  ends after the battle it's in and the next one moves on
--                  (run, above), then done() is told where to or why not
--   M.lead_info    {can, why, options = {{fp, name, level}}, lead} - who
--                  chat could put in front now (play's M.lead_options)
--   M.lead_want    {fp, name, done = function(ok, why)} - the lead poll's
--                  winner: in front at the next round's start (M.lead_set)
M.CHAT_HOLD = 7200        -- s chat's pick of a spot is kept at most (want.hold: another)
M.switch_info, M.switch_want = nil, nil
M.lead_info, M.lead_want = nil, nil
M.lead_options, M.lead_set = nil, nil      -- (set by play)
function M.run(section, opts)
    if C and C.battle_stamp and not State.gs_where then
        Warmup.register("collection", function() C.box(C.current_box()) end, C.battle_stamp, true)
    end
    local r = table.pack(pcall(run, section, opts))
    Warmup.front = nil
    Warmup.clear()
    M.switch_info, M.lead_info = nil, nil
    if not r[1] then error(r[2], 0) end
    return table.unpack(r, 2, r.n)
end

if Budget.profile then
    M.choose = Budget.profile("pick", M.choose)
    M.score_spots = Budget.profile("score_spots", M.score_spots)
end

return M
