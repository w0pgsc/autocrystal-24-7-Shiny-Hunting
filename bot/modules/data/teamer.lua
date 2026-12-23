-- teamer.lua (lives in modules/data/)
-- Keeps the party set to the team data/team.lua picks: on a visit to a
-- Pokemon Center (the walker calls M.manage after healing there), it works
-- out the team from everything owned (data/collection.lua), then at that
-- Center's PC deposits who's not in it and withdraws who is (data/pc.lua),
-- changing boxes as it needs to: a full box -> the first box with room;
-- someone wanted in another box -> that box; and the box left current
-- always has room for a catch. Then it puts the party in order.
--
-- M.plan_moves is a plain function on tables, tested offline.

local M = {}

local World, State, Walker, Team, C, PC
local Names = {}
local log = print
M.starterLine = {}
M.current = nil         -- the last team picked (so a new one has to be clearly better)
M.said = {}             -- notes already logged once ("X is in box 4")
-- Fingerprints to have in the party besides the team (data/evolve.lua: the
-- copy being trained to evolve, friendship ones) - never put away, and
-- fetched from the current box like a team member.
M.keep = {}
-- The fingerprint of the one being trained (story training, the hunt's
-- training, evolving): kept in front when a Center visit sets the order.
-- nil: the team's own order.
M.front = nil
-- Party slots to leave empty at this visit (data/story.lua's room action:
-- Elm's aide's egg). nil: none.
M.free = nil

function M.setup(world, state, walker, team, collection, pc, names, logger, starterLine)
    World, State, Walker, Team, C, PC = world, state, walker, team, collection, pc
    Names = names or {}
    log = logger or print
    M.starterLine = starterLine or {}
end

local function name_of(sp) return Names[sp] or ("#" .. tostring(sp)) end

-- What to do: owned (collection, with keys), team (team.pick), party (C.party()),
-- the current box's number and how many are in it. Returns jobs for PC.use_pc,
-- the party order (fingerprints) and notes for the log.
-- counts ({[1..14] = how many in that box; nil: it doesn't read right}):
-- with it, boxes are changed as needed ({op = "box"} jobs, in order);
-- without, the current box only (as before).
M.BOX_SIZE = 20
-- Changed from at this many free slots or fewer, not only when full: a
-- shiny on the walk from the grass to the next PC always has a place.
M.BOX_MARGIN = 1
function M.plan_moves(team, party, curBox, boxCount, hunting, counts)
    local wantKeys, wantList = {}, {}
    local function want(m) if m and not wantKeys[m.key] then wantKeys[m.key] = m; wantList[#wantList + 1] = m end end
    want(team.starter); want(team.catcher)
    local hmFirst = Team.hm_first ~= nil and Team.hm_first() == true and team.hm ~= nil
    if hmFirst then want(team.hm) end
    -- (the job the spot needs right now comes before the others: the
    -- headbutter at a tree, the trapper where a target can run away - else
    -- an egg along or a full party left them in the box; review, 2026-11-14)
    if Team.headbutting and team.headbutt then want(team.headbutt) end
    if Team.trap_lead and team.trap then want(team.trap) end
    for _, m in ipairs(team.specialists or {}) do want(m) end
    want(team.weak); want(team.healer)
    -- (the trapper only takes a party slot when it's needed: a target that
    -- runs away here (Team.trap_lead), or it's still to be trained to Mean
    -- Look - else it waits in the box, after the future catcher, the HM
    -- slave and the copies kept for evolving, and only if there's room. A
    -- regular one on the stream took the sixth slot and left the shiny
    -- future catcher in the box - review, 2026-11-14)
    local trapNow = team.trap and (Team.trap_lead or (team.trapLevel and (team.trap.level or 0) < team.trapLevel)
        or (M.front ~= nil and PC.fingerprint(team.trap) == M.front))
    if trapNow then want(team.trap) end
    -- (the headbutter the same way: a party slot only while the hunt's spot
    -- is a tree (Team.headbutting), it's still to be trained to Headbutt or
    -- taught TM02, or it's the one being trained - else the box, if there's
    -- no room; Headbutt works from any party slot)
    local hbNow = team.headbutt and ((Team.headbutt_now and Team.headbutt_now(team))
        or (M.front ~= nil and PC.fingerprint(team.headbutt) == M.front))
    if hbNow then want(team.headbutt) end
    want(team.prospect and team.prospect.mon)     -- (the future catcher, in training: before the HM slave)
    want(team.hm)
    -- (a field HM only someone outside the team knows stays along with it:
    -- Waterfall went to a Gyarados - the slave can't learn it - and a Center
    -- making room for Kiyo's Tyrogue put the Gyarados away, so Mt. Mortar's
    -- falls had no climber: "no way there", the Gold run, 2026-12-13. Cut,
    -- Fly, Surf, Strength, Flash, Waterfall, Whirlpool - their move ids)
    local HM_MOVES = {[15] = true, [19] = true, [57] = true, [70] = true, [148] = true, [127] = true, [250] = true}
    local function hms_of(m)
        local t = {}
        for _, mv in ipairs(m and m.moves or {}) do
            local id = type(mv) == "table" and mv[1] or mv
            if HM_MOVES[id] then t[id] = true end
        end
        return t
    end
    local hmHolders = {}
    do
        local have = {}
        for _, w in ipairs(wantList) do for id in pairs(hms_of(w)) do have[id] = true end end
        for _, p in ipairs(party or {}) do
            if not p.egg and not wantKeys[p.key] then
                local needed = false
                for id in pairs(hms_of(p)) do if not have[id] then needed = true end end
                if needed then
                    want(p); hmHolders[p.key] = true
                    for id in pairs(hms_of(p)) do have[id] = true end
                end
            end
        end
    end
    -- (and the ones to keep in the party: wherever they are now - one per
    -- fingerprint, the one in the party if there is: not every twin)
    if M.allOwned then
        local kept = {}
        for _, pass in ipairs({"party", "box"}) do
            for _, m in ipairs(M.allOwned) do
                local fp = PC.fingerprint(m)
                if M.keep[fp] and not kept[fp] and m.where == pass then kept[fp] = true; want(m) end
            end
        end
    end
    -- (an egg riding along - Elm's aide's, till it hatches - takes a slot:
    -- never put away, so the team gets the rest)
    local eggs = 0
    for _, p in ipairs(party) do if p.egg then eggs = eggs + 1 end end
    -- (only into a slot nobody else wants - M.free's empty ones count: the
    -- Odd Egg's room boxed a specialist for an idle trapper; review, 2026-11-15)
    if team.trap and not trapNow and #wantList < (Team.PARTY or 6) - (M.free or 0) - eggs then want(team.trap) end
    if team.headbutt and not hbNow and #wantList < (Team.PARTY or 6) - (M.free or 0) - eggs then want(team.headbutt) end
    -- (M.free slots left empty - a story step that gets a Pokemon: Elm's
    -- aide's egg, "party full" with 6 - and the eggs' slots. The last
    -- wanted ones stay in the box: the trapper, the HM slave, the future
    -- catcher... - the team's own order of need, not the boxes' order; the
    -- review, 2026-11-14)
    -- (with a full party too: more wanted than slots - the headbutter
    -- for a tree, the HM slave and a kept copy - the last wanted stay in
    -- the box, not whoever happens to be in the party; the one being
    -- trained (M.front) is never the one left out - review, 2026-11-14)
    local cap = math.max(1, 6 - (M.free or 0) - eggs)
    if hmFirst and #wantList > cap then
        local specs = team.specialists or {}
        for k = #specs, 1, -1 do
            local s = specs[k]
            -- (not the future catcher, nor a copy kept for evolving - M.keep;
            -- review, 2026-11-15)
            local busy = (M.front ~= nil and PC.fingerprint(s) == M.front)
                or (team.prospect and team.prospect.mon and team.prospect.mon.key == s.key)
                or (M.keep and M.keep[PC.fingerprint(s)])
            if wantKeys[s.key] and not busy then
                for j = #wantList, 1, -1 do
                    if wantList[j].key == s.key then table.remove(wantList, j); break end
                end
                wantKeys[s.key] = nil
                break
            end
        end
    end
    local i = #wantList
    while #wantList > cap and i >= 1 do
        local m = wantList[i]
        -- (nor a copy kept for evolving - M.keep: with the Odd Egg's slot
        -- held free the cap was 5 and the kept copy, last in the list, was
        -- dropped every time - "couldn't get Nidoran-F out of the PC" each
        -- minute till the stall guard; stress test, 2026-12-10)
        local fp = PC.fingerprint(m)
        if not ((M.front ~= nil and fp == M.front) or (M.keep and M.keep[fp]) or hmHolders[m.key]) then
            table.remove(wantList, i)
            wantKeys[m.key] = nil
        end
        i = i - 1
    end
    -- Twins (all DVs the same - Gen 2 has no ID number): one wanted from
    -- the box while one the same in every way that counts (species, level,
    -- moves) is in the party unwanted - that one does the job, no PC moves.
    local function same(a, b)
        return PC.fingerprint(a) == PC.fingerprint(b) and a.species == b.species and a.level == b.level
            and table.concat(a.moves or {}, ",") == table.concat(b.moves or {}, ",")
    end
    for i, m in ipairs(wantList) do
        if m.where == "box" then
            for _, p in ipairs(party) do
                if not wantKeys[p.key] and not p.egg and same(m, p) then
                    wantList[i] = p
                    wantKeys[p.key] = p
                    wantKeys[m.key] = p       -- (the team's key for it - the party order finds it)
                    break
                end
            end
        end
    end
    local jobs, notes = {}, {}
    if counts then return M.plan_with_boxes(wantKeys, wantList, team, party, curBox, boxCount, hunting, counts) end
    local partyCount, room = #party, 20 - boxCount
    -- Deposits: in the party, not in the team (never the last one).
    for _, m in ipairs(party) do
        if not wantKeys[m.key] and not m.egg then
            if partyCount <= 1 then break end
            if room <= 0 then notes[#notes + 1] = "box " .. curBox .. " is full - can't put " .. name_of(m.species) .. " away"; break end
            jobs[#jobs + 1] = {op = "deposit", fp = PC.fingerprint(m), id = PC.ident and PC.ident(m), name = name_of(m.species)}
            partyCount, room = partyCount - 1, room - 1
        end
    end
    -- Withdrawals: in the team, not in the party - from the current box only.
    for _, m in ipairs(wantList) do
        if m.where == "box" then
            if m.box ~= curBox then
                notes[#notes + 1] = string.format("%s is in box %d, not the current box %d - move it there to have it in the team (changing boxes saves the game, so I leave that to you)",
                    name_of(m.species), m.box, curBox)
            elseif partyCount >= 6 then
                notes[#notes + 1] = "the party's full - " .. name_of(m.species) .. " stays in the box"
            else
                jobs[#jobs + 1] = {op = "withdraw", fp = PC.fingerprint(m), id = PC.ident and PC.ident(m), name = name_of(m.species)}
                partyCount = partyCount + 1
            end
        end
    end
    return jobs, M.party_order(team, wantKeys, hunting), notes
end

-- The order: the team's, by fingerprint - with the one being trained
-- (M.front) in front, so a Center visit doesn't undo the training
-- order.
-- M.chat_lead: chat's pick for the lead, a fingerprint; in the hunt's order only, and
-- behind the one being trained. play keeps it (Hunt.lead_options) only
-- while nothing of the bot's own needs the front, and takes it back then.
M.chat_lead = nil
function M.party_order(team, wantKeys, hunting)
    local order = {}
    -- (one put away in this same visit is left out by PC.order_party, which
    -- only orders what's in the party - 2026-11-13)
    local lead = M.front or (hunting and M.chat_lead) or nil
    if lead then order[1] = lead end
    for _, key in ipairs(Team.party_order(team, hunting)) do
        local m = wantKeys[key]
        if m and PC.fingerprint(m) ~= lead then order[#order + 1] = PC.fingerprint(m) end
    end
    return order
end

-- plan_moves with every box. Each box change saves the game, so as few as
-- it takes:
--   1. deposits into the current box while it has room;
--   2. withdrawals from the current box, while it's still current;
--   3. the rest of the deposits: the first box with room;
--   4. withdrawals from other boxes, box by box;
--   5. the box left current has room for a catch (the party full: the
--      catches go there).
function M.plan_with_boxes(wantKeys, wantList, team, party, curBox, boxCount, hunting, counts)
    local jobs, notes = {}, {}
    local cnt = {}
    for b = 1, 14 do cnt[b] = counts[b] end
    cnt[curBox] = boxCount
    local cur = curBox
    local function room_box()
        for b = 1, 14 do if b ~= cur and cnt[b] and cnt[b] < M.BOX_SIZE - M.BOX_MARGIN then return b end end
        for b = 1, 14 do if b ~= cur and cnt[b] and cnt[b] < M.BOX_SIZE then return b end end
        return nil
    end
    local function go(b, why)
        jobs[#jobs + 1] = {op = "box", box = b, name = "box " .. b, why = why}
        cur = b
    end
    local partyCount = #party
    -- (in the party, not in the team - never the last one)
    local deps = {}
    for _, m in ipairs(party) do if not wantKeys[m.key] and not m.egg then deps[#deps + 1] = m end end
    local function deposit(m)
        jobs[#jobs + 1] = {op = "deposit", fp = PC.fingerprint(m), id = PC.ident and PC.ident(m), name = name_of(m.species)}
        partyCount, cnt[cur] = partyCount - 1, cnt[cur] + 1
    end
    local byBox, boxes, taken = {}, {}, {}
    for _, m in ipairs(wantList) do
        if m.where == "box" and m.box then
            if not byBox[m.box] then byBox[m.box] = {}; boxes[#boxes + 1] = m.box end
            table.insert(byBox[m.box], m)
        end
    end
    local function withdraw_from(b)
        for _, m in ipairs(byBox[b] or {}) do
            if not taken[m] and partyCount < 6 and cnt[b] then
                if cur ~= b then go(b, "to take out " .. name_of(m.species)) end
                jobs[#jobs + 1] = {op = "withdraw", fp = PC.fingerprint(m), id = PC.ident and PC.ident(m), name = name_of(m.species)}
                partyCount, cnt[b] = partyCount + 1, cnt[b] - 1
                taken[m] = true
            end
        end
    end
    -- 1.
    local i = 1
    while deps[i] and partyCount > 1 and cnt[cur] < M.BOX_SIZE do deposit(deps[i]); i = i + 1 end
    -- 2.
    withdraw_from(cur)
    -- 3.
    while deps[i] and partyCount > 1 do
        if cnt[cur] >= M.BOX_SIZE then
            local b = room_box()
            if not b then notes[#notes + 1] = "every PC box is full - can't put " .. name_of(deps[i].species) .. " away"; break end
            go(b, "box " .. cur .. " is full")
        end
        deposit(deps[i]); i = i + 1
    end
    -- 4. (the one current now first, then by number)
    table.sort(boxes, function(a, b)
        if a == b then return false end
        if a == cur then return true end
        if b == cur then return false end
        return a < b
    end)
    for _, b in ipairs(boxes) do withdraw_from(b) end
    for _, b in ipairs(boxes) do
        for _, m in ipairs(byBox[b]) do
            if not taken[m] then notes[#notes + 1] = "the party's full - " .. name_of(m.species) .. " stays in box " .. b end
        end
    end
    -- 5.
    if cnt[cur] >= M.BOX_SIZE - M.BOX_MARGIN then
        local b = room_box()
        if b and (cnt[cur] >= M.BOX_SIZE or cnt[b] < M.BOX_SIZE - M.BOX_MARGIN) then
            go(b, cnt[cur] >= M.BOX_SIZE and ("box " .. cur .. " is full - room for the next catches")
                or ("box " .. cur .. " has " .. (M.BOX_SIZE - cnt[cur]) .. " place left - a box with room for the next catches"))
        elseif cnt[cur] >= M.BOX_SIZE then notes[#notes + 1] = "every PC box is full" end
    end
    return jobs, M.party_order(team, wantKeys, hunting), notes
end

-- At a Pokemon Center (map key): set the party to the team. opts: the
-- walker's (say...). nil, or why the walk must stop.
function M.manage(centerKey, opts)
    opts = opts or {}
    local say = opts.say or log
    if not C.readSram then return nil end
    local owned = C.for_team(M.starterLine)
    M.allOwned = owned
    local team = Team.pick(owned, M.current)
    if team.changed or not M.current then
        say("Team: " .. table.concat(team.why, " | ") .. ".")
    end
    M.current = team
    local party = C.party()
    local box, why = C.box(C.current_box())
    if not box then return nil end       -- (a new game's box before the first save)
    local jobs, order, notes = M.plan_moves(team, party, C.current_box(), #box, opts.hunting, M.box_counts())
    for _, n in ipairs(notes) do
        if not M.said[n] then M.said[n] = true; say("(" .. n .. ".)") end
    end
    -- Already right? (the lead - the only slot put in place)
    local inOrder = order[1] == nil or (party[1] ~= nil and PC.fingerprint(party[1]) == order[1])
    if #jobs == 0 and inOrder then return nil end
    if #jobs > 0 then
        -- To the PC (the tile the game runs the PC from), then the jobs.
        local m = World.map(centerKey)
        local spots = {}
        for y = 0, m.h * 2 - 1 do for x = 0, m.w * 2 - 1 do
            if World.coll(centerKey, x, y) == PC.PC_TILE then
                for _, s in ipairs(World.talk_spots(centerKey, x, y)) do spots[#spots + 1] = s end
            end
        end end
        if #spots == 0 then return nil end
        local list = {}
        for _, j in ipairs(jobs) do
            list[#list + 1] = (j.op == "deposit" and "put away " or j.op == "box" and "change to " or "take out ") .. j.name
        end
        say("To the PC: " .. table.concat(list, ", ") .. ".")
        local ok, stop = Walker.go({map = centerKey, tiles = spots}, opts)
        if not ok then return stop end
        PC.use_pc(jobs, {say = say})
    end
    if order[1] then PC.order_party({order[1]}, {say = say}) end
    return nil
end

-- How many are in each box, 1-14 (nil: it doesn't read right). Before the
-- game's first save the boxes in the cartridge aren't set up yet - the
-- first save (a box change is one) clears them: counted as empty.
local SAVED_ONCE = 0xD4B4             -- wSavedAtLeastOnce
function M.box_counts()
    local saved = State.read8(SAVED_ONCE) ~= 0
    local counts = {}
    for b = 1, 14 do
        local list = C.box(b)
        if list then counts[b] = #list elseif not saved then counts[b] = 0 end
    end
    return counts
end

-- The hunt's order check (data/hunt.lua, every few minutes): whether the
-- one that should lead (order[1]) is in the party but not in front. Not
-- there at all - in another box - nothing a party switch can do (the code
-- review, 2026-11-11: it opened the party menu every 10 minutes for nothing).
function M.lead_out_of_place(order, party)
    local want = order and order[1]
    if not want or not party or not party[1] then return false end
    if PC.fingerprint(party[1]) == want then return false end
    for _, m in ipairs(party) do if PC.fingerprint(m) == want then return true end end
    return false
end

-- The team's fighters (starter + specialists) in the party: {fingerprint, species, level}.
function M.fighters()
    if not M.current then return {} end
    local out = {}
    local party = C.party()
    local function add(t)
        if not t then return end
        for _, m in ipairs(party) do
            if PC.fingerprint(m) == PC.fingerprint(t) then out[#out + 1] = {fp = PC.fingerprint(m), species = m.species, level = m.level} end
        end
    end
    add(M.current.starter)
    for _, s in ipairs(M.current.specialists or {}) do add(s) end
    return out
end

return M
