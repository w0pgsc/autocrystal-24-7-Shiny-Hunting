-- items.lua (lives in modules/data/)
-- Picks up what lies about in the world, and what people give:
--   * item balls (178 in the game) and hidden items (85 - in Gen 2 facing
--     the spot and pressing A finds one, no Itemfinder needed);
--   * people who give an item (world_data's gifts, from their scripts - and
--     only once what their script checks first is done: the Nightmare man
--     wants Kenya's mail, the Rock Smash man Sudowoodo out of the way): a
--     TM, a held item (Quick Claw, Pink Bow, Mystic Water...), the weekday
--     siblings on their day (Tuscany on Tuesdays...), the night-only Curse;
--   * the department stores' TMs, one of each (Goldenrod 5F, Celadon 3F).
--
-- What's still there comes from the game's own flags: an item ball's object
-- is hidden once its flag is set, a hidden item's flag is set once it's
-- found, a gift's "got" flag once given. So nothing is looked for twice, and
-- a savestate loaded back is right at once.
--
--   * M.near(opts): on arriving in a map (the walker's hook) - everything on
--     it whose spot is at most M.NEAR_STEPS away; a TM however far on that
--     map.
--   * M.errand(opts): when the hunt rolls a new spot - the nearest TM lying
--     or given anywhere it can walk to; else a department store with a TM it
--     hasn't got, once the money's there (M.SHOP_MIN_MONEY).
-- An item only when there's room for it: the Items pocket holds 20 kinds,
-- the Balls pocket 12 (more of one it has always fits); TMs have a pocket of
-- their own; 3 kinds stay free in the Items pocket for the Mart's supplies
-- (M.ITEMS_KEEP_FREE). One it couldn't get (no room, no way there) is left
-- alone for M.SKIP_SECONDS; a person who gave nothing (not the day, not
-- the time, not yet in the story) for M.GIFT_RETRY.

local M = {}
local World, State, Walker, Story, D
local log = print

M.NEAR_STEPS = 40
M.COOLDOWN = 120        -- seconds before the same map is looked over again
M.SKIP_SECONDS = 1800
-- A TM with no way to it (an HM, the story - Union Cave before Falkner): not
-- searched for again for this long - each try searched every map, 0.7 s of
-- the bot standing still; the story moves slower.
M.NO_WAY_SECONDS = 3 * 3600
M.GIFT_RETRY = 6 * 3600
M.ITEMS_MAX, M.BALLS_MAX = 20, 12
-- (kinds kept free in the Items pocket for the bot's own supplies - a Mart
-- can't add a new kind of potion to a full pocket)
M.ITEMS_KEEP_FREE = 3
M.JUNK_FREE = 7         -- (kinds kept free before a never-used item is taken - has_room)
M.enabled = true
M.busy = false          -- (picking one up: no other look meanwhile)
M.found = 0             -- picked up since the start (for the log/tests)
M.mart = nil            -- data/mart.lua (play sets it): the department stores' TMs
-- Where the "left alone until" times are kept across restarts (play sets it:
-- modules/data/items_skipped.txt - a runtime file, never committed). nil: in
-- memory only (tests).
M.SKIP_FILE = nil
-- data/tms.lua (play sets it): which store TMs a fighter wants now. Each
-- store TM is bought once for the collection, and again only when wanted.
M.tms = nil
M.BOUGHT_FILE = nil     -- (TMs bought once, kept across restarts - a runtime file)

-- The department stores' TM counters (data/items/marts.asm: what each can
-- sell - Goldenrod's list grows with the story; the game's own list is read
-- once the menu is open). Bought: one of each it hasn't got, keeping
-- M.SHOP_KEEP; a visit at most every M.SHOP_RETRY.
M.SHOP_MIN_MONEY, M.SHOP_KEEP, M.SHOP_RETRY = 25000, 20000, 24 * 3600
M.SHOPS = {
    {map = "GoldenrodDeptStore5F", script = "GoldenrodDeptStore5FClerkScript", name = "Goldenrod Dept. Store",
        tms = {"TM_THUNDERPUNCH", "TM_FIRE_PUNCH", "TM_ICE_PUNCH", "TM_HEADBUTT", "TM_ROCK_SMASH"}},
    {map = "CeladonDeptStore3F", script = "CeladonDeptStore3FClerkScript", name = "Celadon Dept. Store",
        tms = {"TM_HIDDEN_POWER", "TM_SUNNY_DAY", "TM_PROTECT", "TM_RAIN_DANCE", "TM_SANDSTORM"}},
}

local A = {numItems = 0xD892, items = 0xD893, numBalls = 0xD8D7, balls = 0xD8D8, tmsHms = 0xD859,
    numKeyItems = 0xD8BC, keyItems = 0xD8BD}
local BALLS = {POKE_BALL = true, GREAT_BALL = true, ULTRA_BALL = true, MASTER_BALL = true, HEAVY_BALL = true,
    LEVEL_BALL = true, LURE_BALL = true, FAST_BALL = true, FRIEND_BALL = true, MOON_BALL = true, LOVE_BALL = true,
    PARK_BALL = true}
-- The Key Items pocket's (KEY_ITEM in data/items/attributes.asm; 25 at
-- most - MAX_KEY_ITEMS - one entry each, they don't stack)
local KEY_ITEMS = {BICYCLE = true, COIN_CASE = true, ITEMFINDER = true, OLD_ROD = true, GOOD_ROD = true, SUPER_ROD = true,
    RED_SCALE = true, SECRETPOTION = true, S_S_TICKET = true, MYSTERY_EGG = true, CLEAR_BELL = true, SILVER_WING = true,
    GS_BALL = true, BLUE_CARD = true, CARD_KEY = true, MACHINE_PART = true, EGG_TICKET = true, LOST_ITEM = true,
    BASEMENT_KEY = true, PASS = true, SQUIRTBOTTLE = true, RAINBOW_WING = true}
M.KEY_MAX = 25

local lastLook = {}     -- [map] = os.time()
local skipped = {}      -- [id] = os.time() (until then: left alone)
local noRoom = {}       -- [id] = the entry: left for no room in the bag
local shopped = {}      -- [shop map] = os.time()
local itemId, tmNum = nil, nil
local bought = {}       -- [TM name] = true: bought at least once

local function load_bought()
    bought = {}
    if not M.BOUGHT_FILE then return end
    local f = io.open(M.BOUGHT_FILE, "r")
    if not f then return end
    for line in f:lines() do if line ~= "" then bought[line] = true end end
    f:close()
end
local function save_bought()
    if not M.BOUGHT_FILE then return end
    local f = io.open(M.BOUGHT_FILE, "w")
    if not f then return end
    for name in pairs(bought) do f:write(name, "\n") end
    f:close()
end

-- Buy this store TM? Not while it has one; the first time always (every
-- TM collected), after that only when a fighter wants it (data/tms.lua).
function M.shop_wants(name)
    if M.tm_count(name) > 0 then return false end
    if not bought[name] then return true end
    local n = tmNum and tmNum[name]
    return n ~= nil and M.tms ~= nil and M.tms.wants(n)
end

local function save_skipped()
    if not M.SKIP_FILE then return end
    local f = io.open(M.SKIP_FILE, "w")
    if not f then return end
    local now = os.time()
    for id, t in pairs(skipped) do
        -- (only what's still being left alone)
        if now - t < M.GIFT_RETRY then f:write(id, "=", t, "\n") end
    end
    f:close()
end
local function load_skipped()
    if not M.SKIP_FILE then return end
    local f = io.open(M.SKIP_FILE, "r")
    if not f then return end
    for line in f:lines() do
        local id, t = line:match("^(.-)=(%d+)$")
        if id then skipped[id] = tonumber(t) end
    end
    f:close()
end

-- (what's kept about the TMs lying about - see M.tms_left, tm_candidates)
local tmMaps, tmMapsFor, candidates = nil, nil, nil

function M.setup(world, state, walker, story, battleData, logger)
    World, State, Walker, Story, D = world, state, walker, story, battleData
    log = logger or print
    itemId, tmNum = {}, {}
    for id, n in pairs(D and D.items or {}) do itemId[n] = id end
    for n, t in ipairs(D and D.tms or {}) do tmNum[t[2]] = n; itemId[t[2]] = t[1] end
    lastLook, skipped, shopped = {}, {}, {}
    candidates, tmMaps = nil, nil
    load_skipped()
    load_bought()
end

local function frames(n) for _ = 1, n do emu.frameadvance() end end
local function press(btn)
    for _ = 1, 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end

-- "TM_ROLLOUT" -> "TM Rollout", "SUPER_POTION" -> "Super Potion".
function M.nice(item)
    local s = tostring(item):gsub("^TM_", "TM "):gsub("^HM_", "HM "):gsub("_M$", ""):gsub("_", " ")
    return (s:lower():gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end):gsub("^Tm ", "TM "):gsub("^Hm ", "HM "))
end
function M.is_tm(item) return tostring(item):match("^TM_") ~= nil end

-- Which pocket an item goes in: "tm", "ball", "key" or "item".
-- (the Key Items: KEY_ITEM in data/items/attributes.asm - the Coin Case
-- among them, not the Items pocket; section 3's Game Corner, 2026-11-15)
function M.pocket(item)
    if M.is_tm(item) or tostring(item):match("^HM_") then return "tm" end
    if BALLS[item] then return "ball" end
    if KEY_ITEMS[item] then return "key" end
    return "item"
end

-- How many of a TM it has (its count in wTMsHMs).
function M.tm_count(item)
    local n = tmNum and tmNum[item]
    if not n then return 0 end
    return State.read8(A.tmsHms + n - 1)
end

-- How many of an item it has (any pocket).
function M.count_of(item)
    local p = M.pocket(item)
    if p == "tm" then return M.tm_count(item) end
    if p == "key" then
        -- (the Key Items pocket: ids only, no counts - wNumKeyItems, wKeyItems)
        local id, n = itemId and itemId[item], 0
        for i = 0, math.min(State.read8(A.numKeyItems), M.KEY_MAX) - 1 do
            if id and State.read8(A.keyItems + i) == id then n = n + 1 end
        end
        return n
    end
    local count, base = State.read8(A.numItems), A.items
    if p == "ball" then count, base = State.read8(A.numBalls), A.balls end
    local id = itemId and itemId[item]
    local n = 0
    for i = 0, math.min(count, 20) - 1 do
        if id and State.read8(base + 2 * i) == id then n = n + State.read8(base + 2 * i + 1) end
    end
    return n
end

-- Room for it in its pocket? (a kind already there always fits)
function M.has_room(item)
    local p = M.pocket(item)
    if p == "tm" then return true end
    if p == "key" then return State.read8(A.numKeyItems) < M.KEY_MAX end
    local count, base, max = State.read8(A.numItems), A.items, M.ITEMS_MAX - M.ITEMS_KEEP_FREE
    if p == "ball" then count, base, max = State.read8(A.numBalls), A.balls, M.BALLS_MAX end
    local id = itemId and itemId[item]
    for i = 0, count - 1 do
        if id and State.read8(base + 2 * i) == id and State.read8(base + 2 * i + 1) < 99 then return true end
    end
    -- (a new kind the bot never uses - M.junk, set by play from the Mart's
    -- ranks - only while M.JUNK_FREE kinds stay free: the last slots are
    -- for the useful ones. The stock-take run, 2026-12-08: after the Mart
    -- sold the Ethers it picked Nuggets, Calcium and a Max Elixer back up
    -- and left a Max Potion and a Moon Stone)
    if p ~= "ball" and M.junk and M.junk(item) then return count < M.ITEMS_MAX - M.JUNK_FREE end
    return count < max
end

-- The object with this script on a map: its index (1-based) and entry.
local function object(key, script)
    for i, o in ipairs((World.map(key) or {}).objs or {}) do if o[9] == script then return i, o end end
end

-- Is a person given by script there now (their hide-flag not set)?
local function shown(o, flag)
    local f = o[10]
    return f == nil or f == "" or f == "-1" or not flag(f)
end

-- A gift's window: the time of day and the weekday its script asks for.
function M.window_ok(time, day, block)
    if time and time ~= "" then
        local now = block or State.time_of_day and State.time_of_day() or nil
        if not now or now:upper() ~= time then return false end
    end
    if day and day ~= "" and M.today() ~= day then return false end
    return true
end
-- The weekday ("FRIDAY") - the GAME's own (wCurDay, 0 Sunday - 6 Saturday,
-- State.clock): its clock isn't the PC's. Until 2026-11-24 this
-- was the PC's weekday: on the real Thursday the game was at another day,
-- Arthur not on Route 36 ("couldn't talk to ArthurScript") - and on the
-- game's Thursday, a real Tuesday, the bot never asked him.
local DAYS = {[0] = "SUNDAY", "MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY", "SATURDAY"}
function M.today()
    local ok, day = pcall(function() return State.clock() end)
    if ok and type(day) == "number" then return DAYS[day % 7] end
    return os.date("%A"):upper()         -- (no game to ask: the offline tests)
end

-- What's still lying or given on a map: {{id, kind = "ball"/"hidden"/"gift",
-- x, y, item, flag, script, items}}.
function M.left_on(key, flag, block)
    local m = World.map(key)
    local out = {}
    if not m then return out end
    for _, o in ipairs(m.objs or {}) do
        local item, f = o[12], o[10]
        if o[7] == "ITEMBALL" and item and item ~= "" and f and f ~= "" and f ~= "-1" and not flag(f) then
            out[#out + 1] = {id = key .. ":ball:" .. o[9], kind = "ball", map = key, x = o[1], y = o[2], item = item, flag = f, script = o[9]}
        end
    end
    for _, h in ipairs(m.hidden or {}) do
        if not flag(h[4]) then
            out[#out + 1] = {id = key .. ":hidden:" .. h[1] .. "," .. h[2], kind = "hidden", map = key, x = h[1], y = h[2], item = h[3], flag = h[4]}
        end
    end
    for _, g in ipairs(m.gifts or {}) do
        local script, items, got, time, day, needs = g[1], g[2], g[3], g[4], g[5], g[6]
        local done = got ~= "" and flag(got)
        -- (what the story must have done first, from their script: the
        -- Nightmare man only once Kenya's been given - EVENT_GOT_KENYA)
        local ready = true
        for _, need in ipairs(needs or {}) do if not flag(need) then ready = false end end
        -- (no flag - a TM given each week, Return/Frustration: while it has one, no)
        if got == "" then for _, it in ipairs(items) do if M.is_tm(it) and M.tm_count(it) > 0 then done = true end end end
        local _, o = object(key, script)
        if not done and ready and o and shown(o, flag) and M.window_ok(time, day, block) then
            out[#out + 1] = {id = key .. ":gift:" .. script, kind = "gift", map = key, x = o[1], y = o[2], item = items[1], items = items,
                flag = got, script = script, time = time, day = day}
        end
    end
    return out
end

local function where_text(e)
    local m = World.map(e.map)
    local how = e.kind == "hidden" and "(hidden)" or e.kind == "gift" and "(given)" or "item ball"
    return string.format("%s %s", m and m.name or e.map, how)
end

local function has_tm_item(e)
    for _, it in ipairs(e.items or {e.item}) do if M.is_tm(it) then return true end end
    return false
end

-- Can it be walked to at all - one of its spots among the tiles the player
-- can get to (data/world.lua's flood of the whole world, kept per story
-- state)? An item behind water, a Cut tree or a later part of the story
-- needs no search to say "no way": each one searched every map it could,
-- a quarter of a minute of standing still when the hunt moved on (the
-- stream, 2026-12-21: four TMs as far off as the Ice Path, before Falkner).
-- true / false - or nil: the party has Whirlpool or Waterfall, which the
-- flood doesn't know (the search says) - or nil, true: not known without
-- making that flood first (in the background only: M.flood_ahead).
-- ctx: a table handed along over many items looked at in one go - where it
-- stands and what the flood says there are asked once, not per item (each
-- is a read of the game's RAM: not free on the stream's VPS).
local function reach_ctx(flag, ctx)
    if ctx.ready ~= nil then return end
    ctx.ready = false
    if not (World.reachable and World.HOME and World.key_of) then return end
    if (World.whirl_ok and World.whirl_ok()) or (World.falls_ok and World.falls_ok()) then return end
    local home = World.key_of(World.HOME.name)
    if not home then return end
    local w = State.where()
    local Budget = package.loaded["data.frame_budget"]
    ctx.o = {from = {{map = home, x = World.HOME.x, y = World.HOME.y}},
        surf = World.surf_ok and World.surf_ok() or nil, peek = not (Budget and Budget.worker)}
    -- (where it stands is itself somewhere the flood gets to - else the
    -- flood and the game disagree here, and only a search can say)
    local ok, here = pcall(World.reachable, w.map, flag, ctx.o)
    if not ok then return end
    if here == nil then ctx.later = true; return end
    if not here[w.x .. "," .. w.y] then return end
    ctx.ready, ctx.sets = true, {}
end
function M.reachable(e, flag, ctx)
    ctx = ctx or {}
    reach_ctx(flag, ctx)
    if not ctx.ready then return nil, ctx.later end
    local set = ctx.sets[e.map]
    if set == nil then
        local ok, found = pcall(World.reachable, e.map, flag, ctx.o)
        set = ok and found or false
        ctx.sets[e.map] = set
    end
    if not set then return nil end
    for _, t in ipairs(World.talk_spots(e.map, e.x, e.y)) do
        if set[t[1] .. "," .. t[2]] then return true end
    end
    return false
end
-- The flood behind M.reachable, in the background (data/warmup.lua) - once
-- per story state.
function M.flood_ahead()
    local Warmup = package.loaded["data.warmup"]
    if not (Warmup and Warmup.plan and World.reachable and World.HOME and World.key_of) then return end
    if Warmup.planning("items: where it can walk") then return end
    Warmup.plan("items: where it can walk", function()
        local home = World.key_of(World.HOME.name)
        World.reachable(home, State.flag_checker(World.data.flags), {
            from = {{map = home, x = World.HOME.x, y = World.HOME.y}},
            surf = World.surf_ok and World.surf_ok() or nil})
    end)
end

-- Steps from here (or `from`: {map, x, y} - a plan made ahead) to where
-- it's picked up from, and the last of them (nil: no way). near = true: only a nearby way counts
-- (the map and the ones next to it, a capped search) - an item out of reach
-- made the planner try every map in the game, half a second on Violet
-- City, the bot standing still after each Center visit. One the flood says can't be walked to: no search at all.
M.NEAR_SEARCH = 4000
function M.steps_to(e, flag, near, from, ctx)
    local spots = World.talk_spots(e.map, e.x, e.y)
    if #spots == 0 then return nil end
    if M.reachable(e, flag, ctx) == false then return nil end
    local start = from
    if not start then
        local w = State.where()
        start = {map = w.map, x = w.x, y = w.y, face = State.facing()}
    end
    local path = World.route(start, {map = e.map, tiles = spots},
        {flag = flag, surf = State.surfing and State.surfing() or nil, slack = near and 1 or nil, limit = near and M.NEAR_SEARCH or nil})
    if not path then return nil end
    return #path, path[#path]
end

-- What it has of a gift's items now (to see whether it was given).
local function holding(e)
    local n = 0
    for _, it in ipairs(e.items or {e.item}) do n = n + M.count_of(it) end
    return n
end

-- Has the game given it? (its flag - else more of its items than before)
local function given(e, before, flag)
    if e.flag and e.flag ~= "" then return flag(e.flag) end
    return holding(e) > before
end

-- Walk there, face it, A, the text to its end. true, or false and why.
M.PICK_TRIES = 3
function M.pick(e, opts)
    opts = opts or {}
    local flag = State.flag_checker(World.data.flags)
    local before = holding(e)
    if e.kind ~= "gift" and flag(e.flag) then return true end
    M.busy = true
    local ok, r1, r2 = pcall(function()
        local o = {}
        for k, v in pairs(opts) do o[k] = v end
        o.on_map = nil
        if e.kind == "gift" then
            -- (a person: Story's talk walks up, waits for them to stand still, A)
            local talked, whyNot = Story.talk_to(World.map(e.map).name, e.script, o)
            if not talked then return false, whyNot end
        else
            local went, whyNot = Walker.go_talk(e.map, e.x, e.y, o)
            if not went then return false, whyNot end
            -- (A until the item's script runs or its flag is set - up to
            -- M.PICK_TRIES presses, as walker.talk_to_nurse. An A sent while
            -- the last step or turn is finishing is lost: the item was left
            -- "the game didn't give it" for 30 minutes, a TM trip's walk
            -- wasted - audit, 2026-11-15)
            local running = State.real_script or State.script_running
            for _ = 1, M.PICK_TRIES do
                press("A")
                local started = false
                for _ = 1, 20 do
                    if (running and running()) or given(e, before, flag) then started = true; break end
                    emu.frameadvance()
                end
                if started or not running then break end
            end
        end
        if Story and Story.run_script then Story.run_script({say = opts.say}) end
        frames(10)
        if given(e, before, flag) then return true end
        return false, e.kind == "gift" and "nothing given (not the right time, or not yet in the story)" or "the game didn't give it"
    end)
    M.busy = false
    if not ok then return false, tostring(r1) end
    return r1, r2
end

local function try(e, opts, say, how)
    local flag = State.flag_checker(World.data.flags)
    local before = holding(e)
    local got, why = M.pick(e, opts)
    if got or given(e, before, flag) then
        M.found = M.found + 1
        local what = M.nice(e.item)
        if e.kind == "gift" and #(e.items or {}) > 1 then
            local t = {}
            for _, it in ipairs(e.items) do t[#t + 1] = M.nice(it) end
            what = table.concat(t, " / ")
        end
        say(string.format("%s %s (%s%s).", e.kind == "gift" and "Got" or "Picked up", what, where_text(e), how or ""))
        return true
    end
    skipped[e.id] = os.time() + (e.kind == "gift" and (M.GIFT_RETRY - M.SKIP_SECONDS) or 0)
    save_skipped()
    say(string.format("(%s at %s: %s - leaving it for now.)", M.nice(e.item), where_text(e), tostring(why)))
    return false
end

local function usable(e)
    local t = skipped[e.id]
    return not (t and os.time() - t < M.SKIP_SECONDS)
end

-- How far each item on a map is from a tile the bot arrives on (or stands
-- on when it looks): [item id @ map x,y] = steps, false for no way - for the
-- story state it was worked out in (surveyStamp). Looked up when it arrives;
-- worked out before it does where the walk there was planned ahead
-- (M.survey - data/walker.lua's pickup_ahead).
local surveyed, surveyStamp = {}, nil
local function survey_key(e, map, x, y) return e.id .. "@" .. tostring(map) .. " " .. x .. "," .. y end
local function survey_state()
    local stamp = World.route_stamp and World.route_stamp() or "-"
    if stamp ~= surveyStamp then surveyed, surveyStamp = {}, stamp end
end
-- Steps to e from (map, x, y) - kept; nil: no way. unknown = true: it can't
-- be said without the flood (not made yet) - asked for, said next time.
local function measured(e, flag, map, x, y)
    survey_state()
    local kept = surveyed
    local k = survey_key(e, map, x, y)
    local known = kept[k]
    if known ~= nil then return known or nil end
    local can, later = M.reachable(e, flag)
    if later then
        M.flood_ahead()
        return nil, true
    end
    local s = nil
    if can ~= false then
        local w = State.where()
        local from = {map = map, x = x, y = y, face = (w.map == map and w.x == x and w.y == y) and State.facing() or nil}
        s = M.steps_to(e, flag, not has_tm_item(e), from)
    end
    -- (that took frames in the background: the story may have moved on
    -- meanwhile - an answer for the old one isn't kept for the new)
    survey_state()
    if surveyed ~= kept then return s, s == nil end
    kept[k] = s or false
    return s
end
-- Planned ahead: what M.near will ask when the bot arrives at (map, x, y).
function M.survey(map, x, y)
    if not M.enabled then return end
    local flag = State.flag_checker(World.data.flags)
    for _, e in ipairs(M.left_on(map, flag)) do
        if usable(e) and (e.kind == "gift" or M.has_room(e.item)) then measured(e, flag, map, x, y) end
    end
end

-- On arriving in a map: what's close by (and any TM on it). Picked up
-- nearest first; true if anything was.
function M.near(opts)
    opts = opts or {}
    if not M.enabled or M.busy or (Walker and Walker.healing) then return false end
    local say = opts.say or log
    local w = State.where()
    local now = os.time()
    if lastLook[w.map] and now - lastLook[w.map] < M.COOLDOWN then return false end
    lastLook[w.map] = now
    local flag = State.flag_checker(World.data.flags)
    local list = M.left_on(w.map, flag)
    if #list == 0 then return false end
    local any = false
    for _ = 1, #list do
        local best, bestSteps = nil, nil
        w = State.where()
        for _, e in ipairs(M.left_on(w.map, flag)) do
            if usable(e) then
                if e.kind ~= "gift" and not M.has_room(e.item) then
                    skipped[e.id] = os.time()
                    noRoom[e.id] = e
                    say(string.format("(%s at %s: no room in the bag - leaving it.)", M.nice(e.item), where_text(e)))
                else
                    -- (a TM: from anywhere on the map, the full search; the
                    -- rest only nearby. No way at all: not looked for again
                    -- for M.SKIP_SECONDS)
                    local s, unknown = measured(e, flag, w.map, w.x, w.y)
                    if unknown then
                        -- (whether it can be walked to isn't known yet: again
                        -- in a moment, not on the spot)
                        lastLook[w.map] = now - M.COOLDOWN + 10
                    elseif s == nil then
                        skipped[e.id] = os.time() + (has_tm_item(e) and (M.NO_WAY_SECONDS - M.SKIP_SECONDS) or 0)
                    end
                    if s and (s <= M.NEAR_STEPS or has_tm_item(e)) and (not bestSteps or s < bestSteps) then best, bestSteps = e, s end
                end
            end
        end
        if not best then break end
        if try(best, opts, say, string.format(", %d steps off the way", bestSteps)) then any = true end
    end
    return any
end

-- After a Mart sold kinds out of the bag (Mart.on_sold): what was left for
-- no room is looked at again the next time the bot passes.
function M.room_made()
    local any = false
    for id in pairs(noRoom) do skipped[id] = nil; any = true end
    noRoom = {}
    if any then save_skipped() end
end

-- What lies waiting for room in the bag: new Items-pocket kinds left for
-- no room, still on the ground - not ones it never uses (M.junk), not a
-- kind it has meanwhile. {{item id, 1, name = "FULL_RESTORE"}, ...}: the
-- Mart sells kept kinds worth less to make room for them.
function M.waiting()
    local out, flag, seen = {}, nil, {}
    for _, e in pairs(noRoom) do
        local id = itemId and itemId[e.item]
        if id and not seen[id] and e.kind ~= "gift" and M.pocket(e.item) == "item" and not (M.junk and M.junk(e.item)) and M.count_of(e.item) == 0 then
            flag = flag or State.flag_checker(World.data.flags)
            if not (e.flag and e.flag ~= "" and flag(e.flag)) then seen[id] = true; out[#out + 1] = {id, 1, name = e.item} end
        end
    end
    table.sort(out, function(x, y) return x[1] < y[1] end)
    return out
end

-- The maps a TM lies or is given on at all - the map data's own, looked up
-- once: only those are asked what's still there (every map's every item
-- was some 700 reads of the game's RAM in one go - a hitch on the stream's
-- VPS each time the hunt looked for TMs).
local function tm_maps()
    if tmMaps and tmMapsFor == World.data.maps then return tmMaps end
    local out = {}
    for key, m in pairs(World.data.maps) do
        local any = false
        for _, o in ipairs(m.objs or {}) do
            if o[7] == "ITEMBALL" and o[12] and M.is_tm(o[12]) then any = true; break end
        end
        for _, h in ipairs(not any and m.hidden or {}) do
            if M.is_tm(h[3]) then any = true; break end
        end
        for _, g in ipairs(not any and m.gifts or {}) do
            for _, it in ipairs(g[2] or {}) do if M.is_tm(it) then any = true end end
        end
        if any then out[#out + 1] = key end
    end
    tmMaps, tmMapsFor = out, World.data.maps
    return out
end

-- Every TM still lying or given anywhere (right now): {entries}.
function M.tms_left(flag, block)
    local out = {}
    local Budget = package.loaded["data.frame_budget"]
    for i, key in ipairs(tm_maps()) do
        -- (a look at the clock every few maps: a background plan stops here
        -- for the frame)
        if Budget and i % 6 == 0 then Budget.check() end
        for _, e in ipairs(M.left_on(key, flag, block)) do if has_tm_item(e) then out[#out + 1] = e end end
    end
    return out
end

-- A trip for the nearest TM it can walk to (by map distance, then the
-- route): true if one was picked up.
M.TRIP_TRIES = 4
-- (kept for M.CANDIDATES_SECONDS in one story state: the plans made ahead
-- ask for the first, second, third... one after another. Whoever uses the
-- list checks usable(e) again - a skip made meanwhile.)
M.CANDIDATES_SECONDS = 5
local function tm_candidates(flag, block)
    local w = State.where()
    local stamp = World.route_stamp and World.route_stamp() or nil
    local now = os.time()
    local c = candidates
    if stamp and c and c.stamp == stamp and c.block == block and c.map == w.map and now >= c.at and now - c.at < M.CANDIDATES_SECONDS then
        return c.list, c.dist
    end
    local list = {}
    for _, e in ipairs(M.tms_left(flag, block)) do if usable(e) then list[#list + 1] = e end end
    local dist = {}
    if #list > 0 then
        dist = World.map_distances(w.map)
        table.sort(list, function(a, b)
            local da, db = dist[a.map] or math.huge, dist[b.map] or math.huge
            if da ~= db then return da < db end
            return a.id < b.id
        end)
    end
    candidates = stamp and {stamp = stamp, block = block, map = w.map, at = now, list = list, dist = dist} or nil
    return list, dist
end

-- Planned ahead: the way to the index-th TM a trip would try - only one it
-- can walk to at all (as tm_trip) - from `from` ({map, x, y}: the hunt's
-- spot; nil: from here), as M.steps_to asks it and as the walk there will.
-- Never mark an item skipped or start a pickup.
function M.warm_tm(block, index, from)
    if not M.enabled or M.busy then return end
    local flag = State.flag_checker(World.data.flags)
    local list, dist = tm_candidates(flag, block)
    local n, ctx = 0, {}
    local Budget = package.loaded["data.frame_budget"]
    for _, e in ipairs(list) do
        if Budget then Budget.check() end
        if dist[e.map] and usable(e) and M.reachable(e, flag, ctx) ~= false then
            n = n + 1
            if n == index then
                local s = M.steps_to(e, flag, nil, from, ctx)
                if s and Walker and Walker.warm_walk and e.kind ~= "gift" then
                    local start = from
                    if not start then
                        local w = State.where()
                        start = {map = w.map, x = w.x, y = w.y, face = State.facing()}
                    end
                    Walker.warm_walk(start, {map = e.map, tiles = World.talk_spots(e.map, e.x, e.y)}, M.walk_opts or {})
                end
                return s
            end
        end
    end
end

-- way_on(from), way_goal: where the bot goes after the trip (the hunt sets
-- them around its errand: the new spot) - planned while it walks to the TM.
-- trip_waits: the last trip left a TM out only because the flood wasn't
-- there yet - the hunt asks again next round.
M.way_on, M.way_goal, M.trip_waits = nil, nil, false
function M.tm_trip(opts)
    opts = opts or {}
    M.trip_waits = false
    if not M.enabled or M.busy then return false end
    local say = opts.say or log
    local flag = State.flag_checker(World.data.flags)
    local list, dist = tm_candidates(flag)
    local tried, ctx = 0, {}
    for _, e in ipairs(list) do
        if tried >= M.TRIP_TRIES then break end
        if dist[e.map] and usable(e) then
            -- (one it can't walk to - the flood says so without a search:
            -- left for later like any with no way, and no try spent on it;
            -- not known yet: the flood is asked for, this TM waits a round)
            local can, later = M.reachable(e, flag, ctx)
            if can == false then
                skipped[e.id] = os.time() + (M.NO_WAY_SECONDS - M.SKIP_SECONDS)
            elseif later then
                M.trip_waits = true
                M.flood_ahead()
            else
                tried = tried + 1
                local s, last = M.steps_to(e, flag, nil, nil, ctx)
                if s then
                    local Warmup, on = package.loaded["data.warmup"], M.way_on
                    if on and last and type(Warmup) == "table" and Warmup.plan then
                        Warmup.plan("errand: way on", function() on({map = last.map, x = last.x, y = last.y, face = last.dir}) end,
                            false, nil, M.way_goal)
                    end
                    say(string.format("Fetching %s (%s, %d steps).", M.nice(e.item), where_text(e), s))
                    return try(e, opts, say)
                end
                skipped[e.id] = os.time() + (M.NO_WAY_SECONDS - M.SKIP_SECONDS)      -- (no way there yet: an HM, the story)
            end
        end
    end
    return false
end

-- ---------------------------------------------------------------- shops
-- What to buy at a TM counter: one of each TM it hasn't got, cheapest
-- first, keeping M.SHOP_KEEP. A plan for data/mart.lua.
function M.tm_plan(have, money, sells)
    local list = {}
    for id, price in pairs(sells) do
        for n, t in ipairs(D.tms or {}) do
            if t[1] == id and n <= 50 and price > 0 and M.shop_wants(t[2]) then list[#list + 1] = {id, 1, price} end
        end
    end
    table.sort(list, function(a, b) if a[3] ~= b[3] then return a[3] < b[3] end return a[1] < b[1] end)
    local out, budget = {}, money - M.SHOP_KEEP
    for _, e in ipairs(list) do
        if budget >= e[3] then out[#out + 1] = e; budget = budget - e[3] end
    end
    return out
end

-- A department store worth a visit now: the shop and the TMs it may have
-- that it doesn't - or nil.
function M.shop_due()
    if not M.mart or State.money() < M.SHOP_MIN_MONEY then return nil end
    for _, sh in ipairs(M.SHOPS) do
        local key = World.key_of(sh.map)
        local t = shopped[sh.map]
        if key and not (t and os.time() - t < M.SHOP_RETRY) then
            local want = {}
            for _, tm in ipairs(sh.tms) do if M.shop_wants(tm) then want[#want + 1] = tm end end
            if #want > 0 then return sh, key, want end
        end
    end
    return nil
end

function M.shop_trip(opts)
    opts = opts or {}
    if not M.enabled or M.busy then return false end
    local say = opts.say or log
    local sh, key, want = M.shop_due()
    if not sh then return false end
    local flag = State.flag_checker(World.data.flags)
    local _, o = object(key, sh.script)
    if not o then return false end
    local e = {map = key, x = o[1], y = o[2]}
    local s = M.steps_to(e, flag)
    shopped[sh.map] = os.time()
    if not s then return false end
    local names = {}
    for _, tm in ipairs(want) do names[#names + 1] = M.nice(tm) end
    say(string.format("To the %s for TMs it may sell (%s) - %d steps, $%d.", sh.name, table.concat(names, ", "), s, State.money()))
    local before = {}
    for _, t in ipairs(D.tms or {}) do before[t[2]] = M.tm_count(t[2]) end
    local money0 = State.money()
    M.busy = true
    local ok, err = pcall(function()
        local o2 = {}
        for k, v in pairs(opts) do o2[k] = v end
        o2.on_map = nil
        local went = Walker.go_talk(key, o[1], o[2], o2)
        if went then M.mart.buy({say = say, plan = M.tm_plan}) end
    end)
    M.busy = false
    if not ok then say("(The TM shopping went wrong: " .. tostring(err) .. ")") end
    local bought = {}
    local got = {}
    for _, t in ipairs(D.tms or {}) do
        if M.tm_count(t[2]) > (before[t[2]] or 0) then got[#got + 1] = M.nice(t[2]); bought[t[2]] = true end
    end
    if #got > 0 then save_bought() end
    if #got > 0 then
        say(string.format("Bought %s at the %s for $%d.", table.concat(got, ", "), sh.name, money0 - State.money()))
        return true
    end
    return false
end

-- The hunt's errand: a TM to fetch, else a TM counter.
function M.errand(opts)
    if M.tm_trip(opts) then return true end
    return M.shop_trip(opts)
end

return M
