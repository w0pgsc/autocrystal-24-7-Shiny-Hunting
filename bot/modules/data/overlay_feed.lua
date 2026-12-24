-- overlay_feed.lua (lives in data/)
-- Keeps the stream overlay (overlay/scene.html, via overlay/overlay_relay.ps1)
-- up to date: the current encounter, the last few, recent shinies with their
-- DVs, what lives where you stand, the game's clock, the lifetime numbers -
-- and the bot's lines.
--
-- Fed from two places every module already goes through:
--   Gui.update_last_encounter -> M.note_encounter (each encounter shown)
--   launcher.lua's main loop  -> M.tick (clock, place, table, totals)
-- Modules can also talk to viewers directly: OverlayFeed.say("...").
-- Nothing here may stop or slow the bot: every call is cheap, and the
-- posts themselves go through data/overlay.lua's back-off.
--
-- No session numbers on purpose: the stream runs for months, so a session
-- (or its best DVs) means nothing to a viewer.

local Overlay = require("data.overlay")
-- (the rare timer's clock: hunting time where each species lives since it was last met)
local okRC, RareClock = pcall(require, "data.rare_clock")
if not okRC then RareClock = nil end

local M = {}

-- The launcher's window state (for the Auto-Catch species filter); set by launcher.lua.
M.hud = nil

local script_dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
-- Recent shinies WITH their DVs (shiny_history.txt keeps only when/which):
-- one per line, newest first: time|species|atk|def|spe|spc|item|nickname|namer
-- (OVERLAY_SHINIES_FILE: tests point it elsewhere - the real list must never get their pretend shinies)
local SHINIES_FILE = OVERLAY_SHINIES_FILE or (script_dir .. "overlay_shinies.txt")
local KEEP_SHINIES = 10
-- The current one plus the five before it (scene.html lists those five).
local KEEP_ENCOUNTERS = 6
local TICK_SECONDS = 5

local current, encounters, shinies = nil, {}, nil
local streak = {species = nil, count = 0}
-- Numbers each encounter, so the overlay can tell a new one from a repeat
-- (it slides the list along, and keeps each row's picture animating).
local nextId = 1
local dirty, lastPost = true, 0
-- When the log last got a line, and the phone as last read (for the quiet-time note).
local lastSaid, lastPhone = os.time(), nil

local function name_of(id)
    return (PokemonNames and PokemonNames[id]) or ("#" .. tostring(id))
end

local function load_shinies()
    shinies = {}
    local f = io.open(SHINIES_FILE, "r")
    if not f then return end
    for line in f:lines() do
        local t, s, a, d, sp, sc, item = line:match("^(%d+)|(%d+)|(%d+)|(%d+)|(%d+)|(%d+)|(.*)$")
        if t then
            local missed = item:match("|missed$")
            if missed then item = item:sub(1, -8) end
            local held, nickname, namer = item:match("^([^|]*)|([^|]*)|(.*)$")
            item = held or item
            shinies[#shinies + 1] = {time = tonumber(t), species = tonumber(s), atk = tonumber(a), def = tonumber(d),
                spe = tonumber(sp), spc = tonumber(sc), item = item ~= "" and item or nil,
                nickname = nickname or "", namer = namer or "", caught = not missed}
        end
    end
    f:close()
end

function M.shiny_entries()
    if not shinies then load_shinies() end
    return shinies
end

local function save_shinies()
    local f = io.open(SHINIES_FILE, "w")
    if not f then return end
    for _, m in ipairs(shinies) do
        f:write(string.format("%d|%d|%d|%d|%d|%d|%s|%s|%s\n", m.time, m.species, m.atk, m.def, m.spe, m.spc,
            (m.item or ""):gsub("[|\n]", " "), m.nickname, m.namer .. (m.caught == false and "|missed" or "")))
    end
    f:close()
end

function M.mark_missed(species)
    if shinies and shinies[1] and shinies[1].species == species then
        shinies[1].caught = false
        save_shinies()
    end
end

-- The shinies shown: ours (with DVs), topped up from shiny_history.txt for
-- ones from before this file existed (DVs unknown there).
local function recent_shinies()
    if shinies == nil then load_shinies() end
    local out = {}
    for _, m in ipairs(shinies) do
        if #out >= 3 then break end
        out[#out + 1] = m
    end
    if #out < 3 then
        local ok, History = pcall(require, "data.shiny_history")
        if ok and History then
            if not History.loaded then pcall(History.load) end
            for _, h in ipairs(History.entries or {}) do
                if #out >= 3 then break end
                local known = false
                for _, m in ipairs(out) do
                    if m.species == h.species and math.abs(m.time - h.time) < 120 then known = true break end
                end
                if h.species and not known then out[#out + 1] = {time = h.time, species = h.species, nickname = "", namer = ""} end
            end
        end
    end
    return out
end

-- Species the player is after: the Auto-Catch species filter (names or
-- numbers), as species numbers.
local function targets()
    local out = {}
    if M.targetList then
        for i = 1, math.min(#M.targetList, 12) do out[i] = M.targetList[i] end   -- (the page names 2, counts the rest)
        return out
    end
    if not (Gui and Gui.catch_species_filter and M.hud) then return out end
    local ok, tokens = pcall(Gui.catch_species_filter, M.hud)
    if not ok or tokens == nil then return out end
    for _, token in ipairs(tokens) do
        local id = tonumber(token)
        if not id then
            local lower = token:lower()
            for i = 1, 251 do
                if name_of(i):lower() == lower then id = i break end
            end
        end
        if id and id >= 1 and id <= 251 and #out < 5 then out[#out + 1] = id end
    end
    return out
end

-- The game's time of day: wTimeOfDay (0 morning, 1 day, 2 night).
local TIMES = {[0] = "MORN", [1] = "DAY", [2] = "NITE"}
local function time_of_day()
    local version, region = memory.readbyte(0x141), memory.readbyte(0x142)
    if region == 0x4A or region == 0x4B then return nil end
    local addr = (version == 0x54 and 0xD269) or ((version == 0x55 or version == 0x58) and 0xD157) or nil
    if not addr then return nil end
    local ok, v = pcall(function() return require("data.frame_search").wram(addr) end)
    return ok and TIMES[v] or nil
end

-- The Game Assistant (live_view.lua) already reads the game's encounter
-- tables and its clock; borrowed from it.
local function rows_of(rows)
    local list = {}
    for i = 1, math.min(#(rows or {}), 7) do
        local r = rows[i]
        list[i] = {species = r.species, odds = r.odds, low = r.low, high = r.high}
    end
    return list
end

-- Rows of {odds, species, level} (a tree table) as one row per species:
-- chances summed, level range, likeliest first.
local function per_species(slots)
    local rows, seen = {}, {}
    for _, s in ipairs(slots or {}) do
        local r = seen[s.species]
        if r == nil then
            r = {species = s.species, odds = 0, low = s.level, high = s.level}
            seen[s.species] = r
            rows[#rows + 1] = r
        end
        r.odds = r.odds + s.odds
        r.low, r.high = math.min(r.low, s.level), math.max(r.high, s.level)
    end
    table.sort(rows, function(a, b)
        if a.odds ~= b.odds then return a.odds > b.odds end
        return a.species < b.species
    end)
    return rows
end

-- Fishing (the Fishing module): the rod on Select, its table by day and by
-- night (morning fishes as day). No rod registered: an empty list.
local ROD_NAMES = {"OLD ROD", "GOOD ROD", "SUPER ROD"}
local function fishing()
    if not LiveView.fishing_tables then return nil end
    local ok, f = pcall(LiveView.fishing_tables)
    if not ok then return nil end
    local out = {kind = "fish", now = time_of_day(), list = {}}
    local rod = f and f.rod
    if rod then
        out.rod = ROD_NAMES[rod]
        local day, nite = rows_of(f.day[rod]), rows_of(f.nite and f.nite[rod] or f.day[rod])
        out.morn, out.day, out.nite = day, day, nite
        out.list = out.now == "NITE" and nite or day
    end
    return out
end

-- Headbutt (the Headbutt module): the tree it faces - its table and
-- "RARE"/"COMMON"/"WEAK" - or the map's common table until it faced one.
local function trees()
    local okReq, TreeOverlay = pcall(require, "data.tree_overlay")
    if not okReq or not TreeOverlay.facing_tree then return nil end
    local ok, kind, rows = pcall(TreeOverlay.facing_tree)
    if not ok then return nil end
    return {kind = "tree", tree = kind and kind:upper() or nil, list = rows_of(per_species(rows))}
end

-- What lives here: kind/list = what the running module meets right now -
-- the grass at this time of day or the water while surfing (Wild and the
-- rest), the rod's table (Fishing), the tree's (Headbutt) - plus, where it
-- changes with the clock, every time of day, so the overlay can switch.
-- The one-off Pokemon (a gift, a static, a prize) a soft-reset loop is after
-- right now: {species, resets}, set by data/soft_reset.lua while it runs -
-- the panel lists it under the wild ones with its resets. Any other time
-- they stay off it.
M.hunting = nil
local function statics_here()
    local h = M.hunting
    if not h or not h.species then return nil end
    return {{species = h.species, resets = h.resets or 0}}
end

local function here_wild()
    if not LiveView then return nil end
    local mode = ActiveModuleName
    if mode == "fishing" then
        local f = fishing()
        if f then return f end
    elseif mode == "headbutt" then
        local t = trees()
        if t then return t end
    end
    if LiveView.encounter_tables then
        local ok, t = pcall(LiveView.encounter_tables)
        if ok and t then
            local out = {morn = rows_of(t[0]), day = rows_of(t[1]), nite = rows_of(t[2]), water = rows_of(t.water),
                now = TIMES[t.now]}
            out.kind = t.surfing and "surf" or "walk"
            out.list = t.surfing and out.water or out[({[0] = "morn", [1] = "day", [2] = "nite"})[t.now] or "day"]
            return out
        end
    end
    if not LiveView.encounters_here then return nil end
    local ok, rows, kind = pcall(LiveView.encounters_here)
    if not ok or rows == nil then return nil end
    return {kind = kind, list = rows_of(rows)}
end

local function here()
    local h = here_wild()
    local st = statics_here()
    if st then
        h = h or {kind = "walk", list = {}}
        h.statics = st
    end
    return h
end

-- The phone: minutes until the game's next try at a call (CheckPhoneCall
-- rolls 50% each time its timer runs out - 20, 10, 5, then 3 minutes after
-- a call). wReceiveCallDelay_MinsRemaining is what was left at the last
-- check, wReceiveCallDelay_StartTime's minute when that was. Only when a
-- trainer's number is in the phone (Mom, the bike shop, Bill and Elm,
-- contacts 1-4, never call at random). English Crystal and Gold/Silver.
local PHONE = {
    crystal = {mins = 0xD465, start = 0xD466, list = 0xDC7C},
    gs = {mins = 0xD18C, start = 0xD18D, list = 0xD9C6},
}
-- The trainers whose numbers can be in the phone (constants/phone_constants.asm:
-- the contact numbers, 5 on; the gaps are unused numbers).
local CALLERS = {
    [5] = "JACK", [6] = "BEVERLY", [7] = "HUEY", [11] = "GAVEN", [12] = "BETH", [13] = "JOSE",
    [14] = "REENA", [15] = "JOEY", [16] = "WADE", [17] = "RALPH", [18] = "LIZ", [19] = "ANTHONY",
    [20] = "TODD", [21] = "GINA", [22] = "IRWIN", [23] = "ARNIE", [24] = "ALAN", [26] = "DANA",
    [27] = "CHAD", [28] = "DEREK", [29] = "TULLY", [30] = "BRENT", [31] = "TIFFANY", [32] = "VANCE",
    [33] = "WILTON", [34] = "KENJI", [35] = "PARRY", [36] = "ERIN",
}
local function phone(clockNow)
    local version, region = memory.readbyte(0x141), memory.readbyte(0x142)
    if region == 0x4A or region == 0x4B then return nil end
    local a = (version == 0x54 and PHONE.crystal) or ((version == 0x55 or version == 0x58) and PHONE.gs) or nil
    if not a or not clockNow then return nil end
    local ok, out = pcall(function()
        local wram = require("data.frame_search").wram
        local callers = {}
        for i = 0, 9 do
            local who = CALLERS[wram(a.list + i)]
            if who then callers[#callers + 1] = who end
        end
        if #callers == 0 then return nil end
        local left = wram(a.mins)
        local since = (clockNow.minutes - wram(a.start + 2)) % 60
        -- (no call comes on a map without phone service - a cave, a gym:
        -- data/phone_service.lua, Crystal's numbering; wMapGroup/wMapNumber)
        local noSignal = nil
        if a == PHONE.crystal then
            local okS, NoPhone = pcall(require, "data.phone_service")
            noSignal = okS and NoPhone[wram(0xDCB5) .. ":" .. wram(0xDCB6)] or nil
        end
        return {mins = math.max(0, left - since), callers = callers, noSignal = noSignal}
    end)
    return ok and out or nil
end

-- The chat window's fixed lines: what the bot is working towards and what
-- it does next (a planner sets these; nil hides them).
M.goal, M.next, M.phase = nil, nil, nil
function M.set_goal(text) M.goal = text; dirty = true end
-- The info bar's TARGET while nothing is hunted: what the bot does instead
-- ("EVERY SHINY CAUGHT - EVOLVING"); nil = the targets, or "ANY SHINY".
M.stage = nil
function M.set_stage(text)
    if text == M.stage then return end
    M.stage = text; dirty = true
end
-- The info bar's "MONEY FROM ...": the section's money source (sections.lua
-- money = {key, label}) and what each source brought over every session
-- (M.moneyBy {[key] = total}, the launcher keeps it; Joey's is M.joey). nil
-- source: "MONEY FROM JOEY", as before.
M.moneySource, M.moneyBy = nil, {}
function M.set_money_source(src)
    if type(src) ~= "table" or not src.key then src = nil end
    M.moneySource = src; dirty = true
end
local function money_line()
    local src = M.moneySource
    if not src then return nil end
    local amount = src.key == "joey" and (M.joey or 0) or (M.moneyBy[src.key] or 0)
    return {label = src.label or string.upper(src.key), amount = amount}
end
function M.set_next(text) M.next = text; dirty = true end
-- The info bar's TARGET: the species the hunt is after now (numbers); {} or
-- nil = "ANY SHINY". Set by the playthrough's hunt (data/hunt.lua).
function M.set_targets(ids)
    local key = table.concat(ids or {}, ",")
    if key == (M.targetKey or "") then return end
    M.targetKey = key
    M.targetList = (ids and #ids > 0) and ids or nil
    dirty = true
end
-- The encounter table's coloured icons: the species the playthrough needs
-- no more of (data/hunt.lua's done_species) - nil = the old stats file's
-- "caught shiny" list (the 1.2.0 hunting modes).
M.doneList = nil
function M.set_done(ids)
    local key = table.concat(ids or {}, ",")
    if ids and key == (M.doneKey or "") and M.doneList then return end
    M.doneKey = key
    M.doneList = ids
    dirty = true
end
-- The rare timer's area: the current section's maps ("group:number" keys)
-- and whether it surfs - a species counts as rare when it's never over 5%
-- in their tables (LiveView.rare_species). nil: no section yet - the
-- whole game's tables.
M.rareArea = nil
function M.set_rare_area(keys, surf) M.rareArea = {keys = keys or {}, surf = surf}; dirty = true end
-- The info bar's "CURRENT PHASE UNIQUE SHINIES 2/26" (a planner sets it).
function M.set_phase(caught, total) M.phase = {caught = caught, total = total}; dirty = true end
-- The encounter table's counts: each species the section catches, its forms
-- had / needed ({{species, have, need}, ...} - data/hunt.lua's needed).
-- nil: no counts (the 1.2.0 hunting modes) - the table marks targets with ▶.
M.neededList = nil
function M.set_needed(list)
    local parts = {}
    for _, e in ipairs(list or {}) do parts[#parts + 1] = e.species .. ":" .. e.have .. "/" .. e.need end
    local key = table.concat(parts, ",")
    if list and key == (M.neededKey or "") and M.neededList then return end
    M.neededKey = key
    M.neededList = list
    dirty = true
end

-- The SHINY DEX card: the section's every form, had / to evolve / needed
-- (data/hunt.lua's dex). Sent only when it changes.
M.dexList = nil
function M.set_dex(d)
    if type(d) ~= "table" then return end
    local parts = {tostring(d.leader or "")}
    for _, f in ipairs(d.forms or {}) do parts[#parts + 1] = tostring(f.species) .. ":" .. tostring(f.state) end
    local key = table.concat(parts, ",")
    if key == (M.dexKey or "") and M.dexList then return end
    M.dexKey = key
    M.dexList = d
    dirty = true
end

-- The big news, pinned at the top of the log in a box for PIN_HOURS. One at a time: a new
-- one takes the box unless the one there outranks it (a shiny over DVs) and
-- is still up. Kept in a file, so a restart doesn't drop it:
-- time|rank|species|text (OVERLAY_PIN_FILE: tests point it elsewhere).
M.PIN_HOURS = 8
local PIN_FILE = OVERLAY_PIN_FILE or (script_dir .. "overlay_pin.txt")
local pinned = false          -- (false: not read yet; nil: none)
local function load_pin()
    pinned = nil
    local f = io.open(PIN_FILE, "r")
    if not f then return end
    local t, r, sp, text = (f:read("l") or ""):match("^(%d+)|(%d+)|(%d*)|(.*)$")
    f:close()
    if t then pinned = {time = tonumber(t), rank = tonumber(r), species = tonumber(sp), text = text} end
end
local function pin_up()
    if pinned == false then load_pin() end
    if pinned and os.time() - pinned.time < M.PIN_HOURS * 3600 then return pinned end
    return nil
end
function M.pin(text, rank, species, time)
    rank = rank or 1
    local now = pin_up()
    if now and now.rank > rank then return false end
    pinned = {time = time or os.time(), rank = rank, species = tonumber(species), text = tostring(text):gsub("[\r\n]", " ")}
    local f = io.open(PIN_FILE, "w")
    if f then f:write(string.format("%d|%d|%s|%s\n", pinned.time, pinned.rank, pinned.species or "", pinned.text)); f:close() end
    dirty = true
    return true
end

function M.note_nickname(species, nickname, namer)
    local m = shinies and shinies[1]
    if not m or m.species ~= species then return end
    m.nickname, m.namer = nickname, namer or ""
    dirty = true
    save_shinies()
    local pin = pin_up()
    if pin and pin.species == species and pin.time >= m.time then
        local by = m.namer ~= "" and " by " .. m.namer or ""
        M.pin(pin.text .. " Named " .. nickname .. by, pin.rank, species, pin.time)
    end
end

-- The % of a species in what the bot meets here now (the encounter table
-- the overlay shows), or nil: not met here / not known.
function M.odds_here(species)
    local h = here()
    if not (h and h.list) then return nil end
    local sum = nil
    for _, r in ipairs(h.list) do if r.species == species then sum = (sum or 0) + (r.odds or 0) end end
    return sum
end
-- Every species' % there, {species = %} (the facts' "next shiny is most
-- likely" - data/shiny_facts.lua), or nil.
function M.here_odds()
    local h = here()
    if not (h and h.list) then return nil end
    local t, any = {}, false
    for _, r in ipairs(h.list) do
        if r.species then t[r.species] = (t[r.species] or 0) + (r.odds or 0); any = true end
    end
    return any and t or nil
end

local function clock()
    if not (LiveView and LiveView.game_clock) then return nil end
    local ok, day, hours, minutes = pcall(LiveView.game_clock)
    if not ok or day == nil then return nil end
    return {day = day, hours = hours, minutes = minutes}
end

local function rom_in()
    local ok, system = pcall(emu.getsystemid)
    return ok and system ~= nil and system ~= "NULL"
end

-- (a part of build_state, timed when M._parts is on)
-- (pause: set while a post is being built in its coroutine - post_now: a
-- frame may pass between two parts)
local pause = nil
local function part(name, fn)
    if pause then pause() end
    local P = AutocrystalProfiler
    if not (M._parts and P and P.wall) then return fn() end
    local a = P.wall()
    local r = fn()
    local b = P.wall()
    if a and b then M._parts[#M._parts + 1] = {name, b - a} end
    return r
end
M._part = part
-- The team card's party: read again every few
-- seconds; the last good one stays while the game shows no map.
M.PARTY_SECONDS = 5
local partyKept, partyAt = nil, nil
local function party_now(readable)
    local t = os.time()
    if readable and (not partyAt or t - partyAt >= M.PARTY_SECONDS) then
        partyAt = t
        local ok, list = pcall(function() return require("data.collection").party_brief() end)
        if ok and list and #list > 0 then partyKept = list end
    end
    return partyKept
end
local function build_state()
    local game = rom_in()
    -- (read again here too: the launcher looks every 30 frames, a reset
    -- in between would keep a title-screen clock - its map group is 0)
    local onMap = AutocrystalOnMap
    if game and onMap ~= nil then
        local ok, g = pcall(function() return require("data.frame_search").wram(0xDCB5) end)
        onMap = ok and g ~= 0
    end
    local held = game and onMap == false and M._lastReal or nil
    local now = held and held.clock or (game and clock() or nil)
    local tod = held and held.tod or (game and time_of_day() or nil)
    if game and onMap and now then M._lastReal = {clock = now, tod = tod} end
    local h = game and here() or nil
    local s = {
        location = AutocrystalCurrentLocation,
        time_of_day = tod,
        clock = now,
        phone = (function() lastPhone = game and phone(now) or nil; return lastPhone end)(),
        here = h,
        -- (the rare timer: the seconds of the species here - data/rare_clock.lua)
        rare_clock = (h and RareClock) and (function()
            if pause then pause() end
            local ok, rc = pcall(RareClock.for_list, h.list, RareClock.key(AutocrystalCurrentLocation, h))
            return ok and rc or nil
        end)() or nil,
        -- (and which species may be shown there: never over 5% anywhere in
        -- this section)
        rare_only = (h and LiveView and LiveView.rare_species) and part("rare_only", function()
            local ok, list = pcall(LiveView.rare_species, 5, M.rareArea)
            return ok and list or nil
        end) or nil,
        current = current,
        encounters = encounters,
        streak = streak.count >= 3 and {species = streak.species, n = streak.count} or nil,
        recent_shinies = part("shinies", recent_shinies),
        targets = part("targets", targets),
        pin = (function() local p = pin_up(); return p and {text = p.text, time = p.time, till = p.time + M.PIN_HOURS * 3600, rank = p.rank, species = p.species} or nil end)(),
        goal = M.goal,
        next = M.next,
        phase = M.phase,
        stage = M.stage,
        money = part("money", money_line),
        needed = M.neededList,
        dex = M.dexList,
        party = part("party", function() return party_now(game and onMap ~= false) end),
        runtime = M.runtime,      -- seconds the bot has run, all sessions (the launcher sets it)
        joey = M.joey,            -- money won from Joey's rematches, all sessions (the launcher sets it)
        berries = M.berries,      -- fruit trees picked, all sessions (the launcher sets it)
    }
    if Stats then
        s.total = Stats.totalEncounters
        s.shinies = Stats.totalShinies
        s.since_shiny = Stats.encountersSinceShiny
        -- Species caught shiny already (the encounter table colours their icons).
        if Stats.caughtSpecies and not M.doneList then
            local caught = {}
            for id in pairs(Stats.caughtSpecies) do caught[#caught + 1] = id end
            table.sort(caught)
            if #caught > 0 then s.caught = caught end
        end
        if Stats.session_encounters_per_hour then
            local ok, rate = pcall(Stats.session_encounters_per_hour)
            if ok and rate then s.per_hour = math.floor(rate + 0.5) end
        end
    end
    -- (the playthrough: the species it needs no more of)
    if M.doneList then s.caught = M.doneList end
    part("cards", function() pcall(M.cards, s) end)
    return s
end

-- The overlay's cards:
--   luck     the species most over the odds first: met / (8192 x (its
--            shinies + 1)) - 2.0 is twice the odds met without one
--   most     the most met, with their share of every encounter
--   history  the shinies, newest first, and how many encounters each
--            took (data/shiny_history.lua); history_stats over all kept
M.CARD_ROWS, M.HISTORY_ROWS, M.TARGET_ROWS = 12, 20, 4
function M.cards(s)
    local st = Stats
    if st and st.speciesEncounters then
        local rows, total = {}, 0
        for id, met in pairs(st.speciesEncounters) do
            if type(id) == "number" and met and met > 0 then
                total = total + met
                local sh = (st.speciesShinies and st.speciesShinies[id]) or 0
                rows[#rows + 1] = {species = id, met = met, shinies = sh, x = met / (8192 * (sh + 1))}
            end
        end
        table.sort(rows, function(a, b) if a.x ~= b.x then return a.x > b.x end; return a.species < b.species end)
        if pause then pause() end
        local luck = {}
        for i = 1, math.min(M.CARD_ROWS, #rows) do
            local r = rows[i]
            luck[i] = {species = r.species, met = r.met, shinies = r.shinies, x = math.floor(r.x * 10 + 0.5) / 10}
        end
        table.sort(rows, function(a, b) if a.met ~= b.met then return a.met > b.met end; return a.species < b.species end)
        local most = {}
        for i = 1, math.min(M.CARD_ROWS, #rows) do
            local r = rows[i]
            most[i] = {species = r.species, met = r.met, shinies = r.shinies,
                pct = total > 0 and math.floor(r.met * 1000 / total + 0.5) / 10 or 0}
        end
        if #rows > 0 then s.luck, s.most, s.most_total = luck, most, total end
        -- MOST MET: one list, the kind the bot is meeting now: soft resetting (M.softMode, the last
        -- encounter's) - the soft resets only, else the wild ones (grass,
        -- water, fishing, Headbutt). M.encounter_split: the launcher's counts
        -- ({species = met}, total; wild then static).
        if pause then pause() end
        if M.encounter_split then
            local okS, wild, wildTotal, static = pcall(function()
                local w, wt = M.encounter_split.wild()
                return w, wt, (M.encounter_split.static())
            end)
            if okS then
                local function ranked(t, tot)
                    local list = {}
                    for id, met in pairs(t) do
                        list[#list + 1] = {species = id, met = met, shinies = (st.speciesShinies and st.speciesShinies[id]) or 0,
                            pct = tot > 0 and math.floor(met * 1000 / tot + 0.5) / 10 or 0}
                    end
                    table.sort(list, function(a, b) if a.met ~= b.met then return a.met > b.met end; return a.species < b.species end)
                    for i = #list, M.CARD_ROWS + 1, -1 do list[i] = nil end
                    return list
                end
                if M.softMode then
                    local staticTotal = 0
                    for _, n in pairs(static) do staticTotal = staticTotal + n end
                    s.most, s.most_total = ranked(static, staticTotal), staticTotal
                else
                    s.most, s.most_total = ranked(wild, wildTotal), wildTotal
                end
            end
        end
        -- target_luck: the species the hunt is after now (s.targets), each
        -- met so far and its shinies - the shinies card's "TARGETS VS THE
        -- ODDS": the most over the odds first, at most
        -- TARGET_ROWS. The odds: met per shiny (none yet: met so far) over
        -- 8,192
        if type(s.targets) == "table" and #s.targets > 0 then
            local tl = {}
            for _, id in ipairs(s.targets) do
                if type(id) == "number" then
                    local met = st.speciesEncounters[id] or 0
                    local sh = (st.speciesShinies and st.speciesShinies[id]) or 0
                    tl[#tl + 1] = {species = id, met = met, shinies = sh, x = met / (8192 * math.max(1, sh))}
                end
            end
            table.sort(tl, function(a, b) if a.x ~= b.x then return a.x > b.x end; return a.species < b.species end)
            for i = #tl, M.TARGET_ROWS + 1, -1 do tl[i] = nil end
            for _, t in ipairs(tl) do t.x = nil end
            if #tl > 0 then s.target_luck = tl end
        end
    end
    if pause then pause() end
    local okH, H = pcall(require, "data.shiny_history")
    if okH and type(H) == "table" then
        if not H.loaded and H.load then pcall(H.load) end
        local hist, sum, n, best, worst = {}, 0, 0, nil, nil
        for i, e in ipairs(H.entries or {}) do
            if i <= M.HISTORY_ROWS then hist[#hist + 1] = {species = e.species, took = e.encounters, time = e.time} end
            local t = e.encounters or 0
            if t > 0 then
                sum, n = sum + t, n + 1
                best = (not best or t < best) and t or best
                worst = (not worst or t > worst) and t or worst
            end
        end
        if #hist > 0 then
            s.history = hist
            if n > 0 then s.history_stats = {count = n, avg = math.floor(sum / n + 0.5), best = best, worst = worst} end
        end
    end
end

-- A post, sliced over frames: a coroutine builds the state, then encodes it key by key, letting
-- a frame pass whenever it has worked M.SLICE seconds; the whole post goes
-- out when done - a few frames later, nothing to see on the overlay. Only
-- one at a time: a change meanwhile makes another one right after.
-- (Without coroutines - the offline tests - in one go, as before.)
M.SLICE = 0.003
local job, again = nil, false
local function post_now()
    local t0 = os.clock()
    local function maybe_yield()
        if os.clock() - t0 >= M.SLICE and coroutine.isyieldable() then coroutine.yield(); t0 = os.clock() end
    end
    pause = maybe_yield
    local okB, st = pcall(build_state)
    pause = nil
    if not okB then error(st, 0) end
    M.last_state = st       -- (data/chat.lua's info commands answer from it)
    maybe_yield()
    local keys = {}
    for k in pairs(st) do keys[#keys + 1] = k end
    table.sort(keys)
    local parts = {}
    for _, k in ipairs(keys) do
        parts[#parts + 1] = '"' .. k .. '":' .. Overlay.encode(st[k])
        maybe_yield()
    end
    Overlay.post_raw('{"state":{' .. table.concat(parts, ",") .. '}}')
end
-- (an encounter while a post is still being built: that one is dropped - its
-- later parts would show the new one before the battle does; `dirty` makes
-- the next post)
local function drop_unbuilt()
    if job and pause then job, pause, again = nil, nil, false end
end
local function step()
    if not job then return end
    local ok, err = coroutine.resume(job)
    if not ok then job = nil; pcall(print, "(overlay post: " .. tostring(err) .. ")"); return end
    if coroutine.status(job) == "dead" then
        job = nil
        if again then again = false; dirty = true end
    end
end
local function post()
    lastPost = os.time()
    dirty = false
    if job then again = true; return end
    if not (Overlay.encode and Overlay.post_raw) then Overlay.state(build_state()); return end
    job = coroutine.create(post_now)
    step()
end

-- From Gui.update_last_encounter: one encounter, as the panel shows it.
M.REVEAL_FRAMES = 140
local holdUntil = nil
local function frame_now() return (type(emu) == "table" and emu.framecount) and emu.framecount() or nil end
function M.note_encounter(species, atk, def, spe, spc, isShiny, itemName)
    drop_unbuilt()
    local f0 = frame_now()
    -- (a gift has no battle intro to wait for: shown the moment it's received)
    holdUntil = f0 and not AutocrystalGiftReceived and (f0 + M.REVEAL_FRAMES) or nil
    if type(species) ~= "number" or species < 1 or species > 251 then return end
    local item = (itemName and itemName ~= "(no item)" and itemName ~= "-") and itemName or nil

    -- (what the last encounter was - MOST MET shows that kind's list)
    M.softMode = AutocrystalSoftResetting and true or false
    local sole = species == 201
    if not sole then
        local okH, h = pcall(here)
        for _, e in ipairs(okH and h and h.list or {}) do
            if e.species == species and (tonumber(e.odds) or 0) >= 99 then sole = true end
        end
    end
    if AutocrystalSoftResetting or sole then
        streak.count, streak.species = 0, nil
    else
        streak.count = (species == streak.species) and streak.count + 1 or 1
        streak.species = species
    end

    current = {species = species, atk = atk, def = def, spe = spe, spc = spc, item = item, shiny = isShiny or nil,
        streak = streak.count}
    table.insert(encounters, 1, {id = nextId, species = species, atk = atk, def = def, spe = spe, spc = spc, item = item, shiny = isShiny or nil})
    nextId = nextId + 1
    while #encounters > KEEP_ENCOUNTERS do table.remove(encounters) end

    if isShiny then
        if shinies == nil then load_shinies() end
        table.insert(shinies, 1, {time = os.time(), species = species, atk = atk, def = def, spe = spe, spc = spc, item = item, nickname = "", namer = ""})
        while #shinies > KEEP_SHINIES do table.remove(shinies) end
        save_shinies()
        M.say(string.format("A SHINY %s! DVs %d/%d/%d/%d.", name_of(species):upper(), atk or 0, def or 0, spe or 0, spc or 0), true)
    end
    -- The rare timer's clock: the time since the last encounter to every
    -- species living here, this one back to 0 (data/rare_clock.lua).
    if RareClock and rom_in() then
        pcall(function()
            local h = here()
            RareClock.met(species, h and h.list, RareClock.key(AutocrystalCurrentLocation, h))
        end)
    end
    -- Nothing said for ordinary encounters: the chat is only for what
    -- matters (a shiny, a catch, trouble); the encounter list shows the rest.
    -- (posted by M.tick once REVEAL_FRAMES are over - not here, at once)
    dirty = true
end

-- A line for viewers, in the log.
function M.say(text, force)
    lastSaid = os.time()
    return Overlay.say(text, force)
end

-- When there's been nothing to say for a while, the log now and then
-- mentions the game's next try at a call: "JOEY might call in the next 3
-- minutes." (named when one trainer is in the phone). A rare one - every
-- CALL_NOTE_EVERY at most - and only a "might": the game rings at only half
-- of its tries.
local QUIET_SECONDS, CALL_NOTE_EVERY = 600, 3 * 3600
local lastCallNote = 0
local noSignalSaid = nil      -- (the no-signal place already said)
local function maybe_call_note()
    local now = os.time()
    if now - lastSaid < QUIET_SECONDS or now - lastCallNote < CALL_NOTE_EVERY then return end
    local p = lastPhone
    if not p then return end
    if p.noSignal then
        local where = AutocrystalCurrentLocation or "here"
        if noSignalSaid ~= where then
            noSignalSaid = where
            lastCallNote = now
            local who = #p.callers == 1 and (p.callers[1] .. "'s call") or "Phone calls"
            M.say(string.format("No phone signal in %s - %s comes once the bot leaves.", where, who))
        end
        return
    end
    noSignalSaid = nil
    if p.mins < 1 then return end
    local mins = p.mins == 1 and "minute" or (p.mins .. " minutes")
    local who = #p.callers == 1 and p.callers[1] or "Someone in the phone"
    lastCallNote = now
    M.say(string.format("%s might call in the next %s.", who, mins))
end

-- Every frame from launcher.lua's main loop: posts what changed, and the
-- clock-driven parts (game time, place, encounter table) every few seconds.
function M.tick(running)
    if not running then return end
    if job then step(); return end      -- (a post under way: its next slice)
    if holdUntil then
        local f = frame_now() or holdUntil
        if f < holdUntil and holdUntil - f <= M.REVEAL_FRAMES then return end
        holdUntil = nil
    end
    if dirty or os.time() - lastPost >= TICK_SECONDS then
        post()
        maybe_call_note()
    end
end

-- For tests.
function M._reset()
    current, encounters, shinies = nil, {}, nil
    streak = {species = nil, count = 0}
    dirty, lastPost = true, 0
    lastSaid, lastPhone, lastCallNote, noSignalSaid = os.time(), nil, 0, nil
    pinned = false
end
M._build_state = build_state
M._shinies_file = SHINIES_FILE
M._pin_file = PIN_FILE

return M
