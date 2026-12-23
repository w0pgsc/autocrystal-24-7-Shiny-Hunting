-- callers.lua (lives in modules/data/)
-- The phone book: which rematch trainers' numbers the bot keeps, getting
-- the ones it wants and deleting the rest. In general: keep only the
-- best-paying rematch trainer + a swarm caller while his swarm's species is
-- still needed.
--
-- Why only one money trainer (engine/phone/phone.asm):
-- the game makes about one random call every 27 minutes and picks the
-- caller from the registered trainers - more trainers share the calls, they
-- don't add up. A trainer is never picked on his own map, and nobody calls
-- in caves and gyms (data/phone_service.lua). nil, or why the hunt
--                         stops.
--
-- Each Pokegear screen is told apart by the game's own routine for it (ROM
-- hooks, the "Callers" hook group - on only while M.delete or M.call runs) and its
-- RAM (pokecrystal11.sym; Crystal 1.0 and 1.1 share them). Nothing is
-- written to RAM.

local M = {}

local Screen = require("data.screen")
-- (the same one play.lua set up and hooked - required after it)
local ButtonWait = require("data.button_wait")
local NoService = require("data.phone_service")
local State, World, Story
local log = print

local function rom(bank, addr) return bank == 0 and addr or bank * 0x4000 + (addr - 0x4000) end
local HOOKS = {
    startMenu = rom(0x04, 0x6669),    -- StartMenu.GetInput: the START menu (re)opens for input
    menuClosed = rom(0x04, 0x6662),   -- StartMenu.ReturnEnd2: it's closed again
    gear = rom(0x24, 0x4BA9),         -- PokeGear.loop: every frame while the Pokegear is open
    phone = rom(0x24, 0x5171),        -- PokegearPhone_Joypad: every frame the phone card takes input
    submenu = rom(0x24, 0x5398),      -- PokegearPhoneContactSubmenu.loop: CALL / DELETE / CANCEL
    askDelete = rom(0x24, 0x53F9),    -- PokegearPhoneContactSubmenu.Delete: "Delete this stored phone number?"
    -- (CALL - engine/pokegear/pokegear.asm, engine/phone/phone.asm)
    makeCall = rom(0x24, 0x51EB),     -- PokegearPhone_MakePhoneCall: CALL picked, the rings start
    noService = rom(0x24, 0x5234),    -- PokegearPhone_MakePhoneCall.no_service: "out of the service area"
    calleeScript = rom(0x24, 0x41D9), -- MakePhoneCallFromPokegear.GetPhoneScript: he answers (not on his map)
    outOfArea = rom(0x24, 0x41E7),    -- MakePhoneCallFromPokegear.OutOfArea: no answer
    finishCall = rom(0x24, 0x5256),   -- PokegearPhone_FinishPhoneCall: every frame the call's last text waits for A/B
    hangUp = rom(0x24, 0x42EB),       -- HangUp: "click... ..." (then back to "Whom do you want to call?")
}
local A = {
    menuY = 0xCFA9,                   -- wMenuCursorY (the START menu's row, 1-based)
    menuItems = 0xD03E,               -- wMenuItemsList: the START menu's entries (count, then ids)
    gearState = 0xCF63,               -- wJumptableIndex: the Pokegear's state (8 = the phone card's input)
    gearCard = 0xCF64,                -- wPokegearCard: 0 clock, 1 map, 2 phone, 3 radio
    phoneCursor = 0xC6D1,             -- wPokegearPhoneCursorPosition (0-3, the row on screen)
    phoneScroll = 0xC6D2,             -- wPokegearPhoneScrollPosition (0-6)
    phoneSelected = 0xC6D3,           -- wPokegearPhoneSelectedPerson: the id A opened the submenu for
    submenuCursor = 0xC6D4,           -- wPokegearPhoneSubmenuCursor: 0 CALL, 1 DELETE, 2 CANCEL
    phoneList = 0xDC7C,               -- wPhoneList: contact ids, 0 = empty, kept packed
    rematch = 0xDC4C,                 -- wDailyRematchFlags (4 bytes; wiped at midnight)
    weekly = 0xDC54,                  -- wDailyPhoneTimeOfDayFlags (4 bytes; wiped at midnight): his weekly call used
    visited = 0xDCA5,                 -- wVisitedSpawns: the fly points
}
local PHONE_SIZE = 10                 -- CONTACT_LIST_SIZE
local STARTMENU_POKEGEAR = 7          -- STARTMENUITEM_POKEGEAR (engine/menus/start_menu.asm)
local CARD_PHONE, CARD_RADIO = 2, 3
local STATE_PHONE = 8                 -- POKEGEARSTATE_PHONEJOYPAD
-- Fly points (SPAWN_* n = bit n of wVisitedSpawns; constants/map_data_constants.asm)
M.SPAWN = {goldenrod = 20, olivine = 21, ecruteak = 22}

-- About one random call every 27 game minutes (engine/overworld/time.asm:
-- 20 + 10/2 + 5/4 + 3/8... minutes, 50% each time), shared by the trainers.
M.CALLS_PER_HOUR = 60 / 27
-- With Big Mushrooms paying (data/item_farm.lua), a rematch trainer has to
-- earn more than this an hour to be kept: Joey's $95 isn't ("DELETE Joey's"),
-- Ralph's $444 after Goldenrod is ("UNLESS he's the best rematch trainer").
M.WORTH_WITH_MUSHROOMS = 200

-- One row per phone trainer the bot can reach before Whitney (engine/phone/scripts/*.asm, maps/*.asm,
-- data/trainers/parties.asm):
--   name, map + script: Story.talk_to's; home: his map's const (he isn't
--   picked as a caller while the bot is there);
--   ready: {byte, bit} of ENGINE_<X>_READY_FOR_REMATCH;
--   section: the first section (data/sections.lua order) he can be walked
--   to in; after: a fly point that has to be set first (Route 34 on);
--   p: {before, after} the Goldenrod fly point - the chance one of his calls
--   is a rematch (most are gated until Goldenrod: ralph.asm:28-29...);
--   stages: the rematch prize as fly points open (base reward x the level
--   of his last Pokemon x 4 - engine/battle/core.asm .give_money);
--   swarm: his calls start a swarm (species, the daily flag, the map);
--   noNumberOnSwarm: his map script checks the swarm before the number
--   (Route32.asm:175-176) - he won't ask on a swarm day;
--   weekly: phoning him in this window (day: 0 Sunday - 6 Saturday, the
--   game's VAR_WEEKDAY; time: checktime's MORN/DAY/NITE) sets his READY and
--   the week's flag {byte, bit} of wDailyPhoneTimeOfDayFlags (his callee
--   script, engine/phone/scripts/<name>.asm:6-11); use: the bot phones him
--   then;
--   never: never registered, and why.
M.TRAINERS = {
    [15] = {name = "Youngster Joey", map = "Route30", script = "TrainerYoungsterJoey", home = "ROUTE_30",
        ready = {0, 0x40}, section = 1, p = {2 / 3, 2 / 3},
        weekly = {day = 1, time = "DAY", flag = {0, 0x40}},
        stages = {{nil, 64}, {"goldenrod", 240}, {"olivine", 336}}},
    [16] = {name = "Bug Catcher Wade", map = "Route31", script = "TrainerBugCatcherWade1", home = "ROUTE_31",
        -- (1/4 on most days, 1/8 on bug-contest days: about 0.196 a call)
        ready = {0, 0x80}, section = 1, p = {0, 0.196},
        weekly = {day = 2, time = "NITE", flag = {0, 0x80}},
        stages = {{nil, 32}, {"goldenrod", 144}}},
    [17] = {name = "Fisher Ralph", map = "Route32", script = "TrainerFisherRalph1", home = "ROUTE_32",
        ready = {1, 0x01}, section = 2, p = {0, 1 / 2},
        weekly = {day = 3, time = "MORN", flag = {1, 0x01}, use = true},
        stages = {{nil, 400}, {"ecruteak", 680}},
        swarm = {species = 211, name = "Qwilfish", flag = {0xDC1E, 0x04}, map = "ROUTE_32", how = "fish"},
        noNumberOnSwarm = true},
    [18] = {name = "Picnicker Liz", map = "Route32", script = "TrainerPicnickerLiz1", home = "ROUTE_32",
        ready = {1, 0x02}, section = 2, p = {0, 3 / 16},
        weekly = {day = 4, time = "DAY", flag = {1, 0x02}},
        stages = {{nil, 180}}},
    [19] = {name = "Hiker Anthony", map = "Route33", script = "TrainerHikerAnthony", home = "ROUTE_33",
        ready = {1, 0x04}, section = 2, p = {0, 1 / 2},
        weekly = {day = 5, time = "NITE", flag = {1, 0x04}},
        stages = {{nil, 352}, {"olivine", 576}},
        swarm = {species = 206, name = "Dunsparce", flag = {0xDC20, 0x04}, map = "DARK_CAVE_VIOLET_ENTRANCE", how = "walk"},
        noNumberOnSwarm = true},
    [20] = {name = "Camper Todd", map = "Route34", script = "TrainerCamperTodd1", home = "ROUTE_34",
        ready = {1, 0x08}, section = 3, after = "goldenrod", p = {0, 1 / 2},
        weekly = {day = 6, time = "MORN", flag = {1, 0x08}},
        stages = {{nil, 280}}},
    [21] = {name = "Picnicker Gina", map = "Route34", script = "TrainerPicnickerGina1", home = "ROUTE_34",
        ready = {1, 0x10}, section = 3, after = "goldenrod", p = {0, 10 / 33},
        weekly = {day = 0, time = "DAY", flag = {1, 0x10}},
        stages = {{nil, 240}}},
    [22] = {name = "Juggler Irwin", map = "Route35", script = "TrainerJugglerIrwin", home = "ROUTE_35",
        never = "his calls are gossip only (irwin.asm)"},
    [23] = {name = "Bug Catcher Arnie", map = "Route35", script = "TrainerBugCatcherArnie", home = "ROUTE_35",
        ready = {1, 0x20}, section = 3, after = "goldenrod", p = {1 / 2, 1 / 2},
        weekly = {day = 2, time = "MORN", flag = {1, 0x20}},
        stages = {{nil, 240}},
        swarm = {species = 193, name = "Yanma", flag = {0xDC20, 0x08}, map = "ROUTE_35", how = "walk"},
        noNumberOnSwarm = true},
    -- (Route 36's west part, behind the Sudowoodo: from National Park)
    [24] = {name = "Schoolboy Alan", map = "Route36", script = "TrainerSchoolboyAlan1", home = "ROUTE_36",
        ready = {1, 0x40}, section = 3, after = "goldenrod", p = {1 / 3, 1 / 3},
        weekly = {day = 3, time = "DAY", flag = {1, 0x40}},
        stages = {{nil, 512}}},
    [5] = {name = "Schoolboy Jack", map = "NationalPark", script = "TrainerSchoolboyJack1", home = "NATIONAL_PARK",
        ready = {0, 0x01}, section = 3, after = "goldenrod", p = {1 / 4, 1 / 4},
        weekly = {day = 1, time = "MORN", flag = {0, 0x01}},
        stages = {{nil, 480}}},
    [6] = {name = "Pokefan Beverly", map = "NationalPark", script = "TrainerPokefanfBeverly1", home = "NATIONAL_PARK",
        never = "she only gives her number with a Marill in the party (NationalPark.asm:211)"},
}

M.TRIES = 3              -- tries for one trainer's number a session
M.RETRY_MINUTES = 30     -- between them
M.DELETE_TRIES = 2       -- tries to delete one number a session
M.CALL_TRIES = 3         -- tries for one weekly call a day
M.CALL_RETRY_MINUTES = 5 -- between them
M.WEEKLY_MARGIN = 3      -- game minutes the window must still have left (the call takes about one)
M.WEEKLY_FIGHT_TRIES = 3 -- walks to a weekly call's rematch a day
M.NO_ROUTE_WAIT = 60 * 60 -- seconds before a rematch with no way there is tried again
M.MAX_MAPS = 6            -- a rematch more maps away than this waits (too far for the money)

M.context = nil          -- () -> ctx for M.wanted (play sets it); nil: look_after does nothing
M.farming = nil          -- () -> true while money's wanted (Joey's pile: data/joey.lua state.farming) - rematches then
M.on_win = nil           -- (id, gained): after a rematch here (not Joey's - data/joey.lua has his)
M.state = {}             -- this session: tries, what's been said
M.last = nil             -- the last M.wanted set ({[id] = why})

-- Gold/Silver (pokegold engine/phone/scripts/trainers.asm): a rematch is
-- the event EVENT_<NAME>_READY_FOR_REMATCH (no daily flags); phoning a
-- trainer never gives one (no weekly windows); Joey, Ralph, Liz, Anthony,
-- Todd and Gina only want one after the Goldenrod fly point, 1 call in 2;
-- Wade 1 in 2 off bug-contest days, 1 in 4 on them; Arnie, Alan and Jack
-- 1 in 2 any time. Told by the event names in world_data (Crystal has none).
-- The swarm flags stay Crystal's (Gold's swarms aren't done yet).
M.GS_P = {[15] = {0, 1 / 2}, [16] = {0, (4 * 1 / 2 + 3 * 1 / 4) / 7}, [17] = {0, 1 / 2},
    [18] = {0, 1 / 2}, [19] = {0, 1 / 2}, [20] = {0, 1 / 2}, [21] = {0, 1 / 2},
    [23] = {1 / 2, 1 / 2}, [24] = {1 / 2, 1 / 2}, [5] = {1 / 2, 1 / 2}}
function M.use_gold_silver(flags)
    if not flags or not flags.EVENT_JOEY_READY_FOR_REMATCH then return false end
    for id, t in pairs(M.TRAINERS) do
        local last = t.name:match("(%a+)$")
        local ev = last and flags["EVENT_" .. last:upper() .. "_READY_FOR_REMATCH"]
        if t.ready and ev then t.ready = {event = ev} end
        t.weekly = nil
        if M.GS_P[id] then t.p = M.GS_P[id] end
    end
    return true
end

function M.setup(state, world, story, mem, logger)
    State, World, Story = state, world, story
    M._mem = mem          -- (its hook group switched on around M.delete and M.call)
    log = logger or print
    M.state = {}
    M.gold_silver = M.use_gold_silver(world and world.data and world.data.flags)
    if mem then
        for name, addr in pairs(HOOKS) do
            mem.RegisterROMHook(addr, function() M._H[name] = emu.framecount() end, "Callers " .. name, nil, "Callers")
        end
    end
end
M._H = {}                -- hook name -> the frame it last ran on

local function r(a) return State.read8(a) end

-- ------------------------------------------------------------ the phone list

-- The ids in the phone, in the game's order.
function M.list()
    local out = {}
    for i = 0, PHONE_SIZE - 1 do
        local id = r(A.phoneList + i)
        if id ~= 0 then out[#out + 1] = id end
    end
    return out
end

-- Where id is in wPhoneList (0-based), or nil.
function M.index(id)
    for i = 0, PHONE_SIZE - 1 do if r(A.phoneList + i) == id then return i end end
    return nil
end

function M.registered(id) return M.index(id) ~= nil end
function M.full() return #M.list() >= PHONE_SIZE end

-- He wants a rematch (his call set the flag; gone at midnight).
function M.ready(id)
    local t = M.TRAINERS[id]
    if not t or not t.ready then return false end
    if t.ready.event then return State.flag(t.ready.event) end
    return r(A.rematch + t.ready[1]) & t.ready[2] ~= 0
end

-- His swarm is on today.
function M.swarm_on(id)
    local t = M.TRAINERS[id]
    if not t or not t.swarm then return false end
    return r(t.swarm.flag[1]) & t.swarm.flag[2] ~= 0
end

-- The fly points that change the money: {goldenrod = bool, ...}.
function M.gates()
    local g = {}
    for name, n in pairs(M.SPAWN) do g[name] = (r(A.visited + n // 8) >> (n % 8)) & 1 == 1 end
    return g
end

-- ------------------------------------------------------------ the weekly call

-- His weekly call's been used this week (the flag his callee script sets;
-- gone at midnight with the READY - the same day can't come twice).
function M.weekly_used(id)
    local t = M.TRAINERS[id]
    if not t or not t.weekly then return false end
    return r(A.weekly + t.weekly.flag[1]) & t.weekly.flag[2] ~= 0
end

-- The game's clock: weekday (0 Sunday - 6 Saturday: GetWeekday, wCurDay
-- mod 7), hour, minute, and the time of day as checktime sees it
-- (wTimeOfDay: "MORN"/"DAY"/"NITE").
function M.clock()
    if not State.clock then return nil end
    local day, h, m = State.clock()
    return {weekday = (day or 0) % 7, day = day, hour = h or 0, minute = m or 0,
        time = State.time_of_day and State.time_of_day() or nil}
end

-- The game minutes until the time of day changes (MORN 04:00-09:59, DAY
-- 10:00-17:59, NITE 18:00-03:59: constants/misc_constants.asm).
local function minutes_left(c)
    local now = c.hour * 60 + c.minute
    local ends = c.time == "MORN" and 10 * 60 or c.time == "DAY" and 18 * 60 or 4 * 60
    local left = ends - now
    if left <= 0 then left = left + 24 * 60 end
    return left
end

-- Is a call to id now his weekly rematch? His window (the game's weekday +
-- time of day, a few minutes of it left), the week's flag and READY not set,
-- and his own calls don't roll rematches yet (Ralph: before the Goldenrod
-- fly point - after it the call would set the flag that blocks those for
-- the day, ralph.asm:32-33; Joey's always do: never phoned). Only the ones
-- marked use. ctx: gates (else read), clock (else M.clock()). true, or
-- false and why not.
function M.weekly(id, ctx)
    ctx = ctx or {}
    local t = M.TRAINERS[id]
    if not t or not t.weekly or t.never then return false, "no weekly call" end
    local w = t.weekly
    if not w.use then return false, "not used" end
    local gates = ctx.gates or M.gates()
    local p = t.p and ((gates.goldenrod and t.p[2]) or t.p[1]) or 0
    if p > 0 then return false, "his own calls give rematches now" end
    local c = ctx.clock or M.clock()
    if not c then return false, "no game clock" end
    if c.weekday ~= w.day or c.time ~= w.time then return false, "not his window" end
    if minutes_left(c) < M.WEEKLY_MARGIN then return false, "his window is about to end" end
    if M.weekly_used(id) then return false, "this week's call is used" end
    if M.ready(id) then return false, "he already wants a rematch" end
    return true
end

-- The map here: its key ("group:number"), its const (World), whether a
-- call can be made from it (phone service) and whether it's id's home map
-- (the game says "just talk to him" there - phone.asm's
-- MakePhoneCallFromPokegear).
function M.call_spot(id)
    local key = State.where().map
    local m = World and World.map and World.map(key) or nil
    local t = M.TRAINERS[id]
    return {key = key, const = m and m.const or nil, service = not NoService[key],
        home = t ~= nil and m ~= nil and m.const == t.home}
end

-- ------------------------------------------------------------ the money

-- His rematch prize now: the last stage whose fly point is set.
function M.payout(t, gates)
    local pay = 0
    for _, s in ipairs(t.stages or {}) do
        if s[1] == nil or (gates and gates[s[1]]) then pay = s[2] end
    end
    return pay
end

-- Money an hour from him alone: calls an hour x P(rematch) x the prize.
function M.per_hour(t, gates)
    if t.never or not t.p then return 0 end
    local p = (gates and gates.goldenrod) and t.p[2] or t.p[1]
    return M.CALLS_PER_HOUR * p * M.payout(t, gates)
end

-- He can be walked to and registered now.
function M.reachable(id, ctx)
    local t = M.TRAINERS[id]
    if not t or t.never then return false end
    local gates = ctx.gates or {}
    if ctx.section and t.section and t.section > ctx.section then return false end
    if t.after and not gates[t.after] then return false end
    if ctx.can_reach and ctx.can_reach(id, t) == false then return false end
    return true
end

-- The set of ids the rule wants now: {[id] = why}, and the money trainer's
-- id (or nil). ctx:
--   section       the current section's index (data/sections.lua); nil: no check
--   gates         the fly points (M.gates()); nil: read from the game
--   mushrooms     true while the Big Mushroom money is in use (data/item_farm.lua)
--   swarm_needed  function(species, id) -> true while that swarm's species
--                 is still needed (no shiny of it yet) - else no swarm callers
--   can_reach     optional function(id, t) -> false to leave one out
function M.wanted(ctx)
    ctx = ctx or {}
    if not ctx.gates then ctx = setmetatable({gates = M.gates()}, {__index = ctx}) end
    local want = {}
    -- the best-paying rematch trainer
    local best, bestHour = nil, 0
    for id, t in pairs(M.TRAINERS) do
        if M.reachable(id, ctx) then
            local h = M.per_hour(t, ctx.gates)
            if h > bestHour or (h == bestHour and best and h > 0 and id < best) then best, bestHour = id, h end
        end
    end
    if best and ctx.mushrooms and bestHour < M.WORTH_WITH_MUSHROOMS then best = nil end
    if best then
        want[best] = string.format("the best rematch money now, about $%d an hour", math.floor(bestHour + 0.5))
    end
    -- swarm callers, while their species is still needed
    for id, t in pairs(M.TRAINERS) do
        if t.swarm and M.reachable(id, ctx) and ctx.swarm_needed and ctx.swarm_needed(t.swarm.species, id) then
            local why = "his calls start the " .. t.swarm.name .. " swarm"
            want[id] = want[id] and (want[id] .. "; " .. why) or why
        end
    end
    return want, best
end

-- Whether id is wanted (the last M.wanted, else M.context's now) - for
-- data/joey.lua's M.enabled.
function M.wants(id)
    local want = M.last
    if not want and M.context then
        local ok, ctx = pcall(M.context)
        if ok and ctx then want = M.wanted(ctx) end
    end
    if not want then return true end     -- (no plan yet: as before)
    return want[id] ~= nil
end

-- ------------------------------------------------------------ driving it

local function frames(n) for _ = 1, n do emu.frameadvance() end end
local function press(btn, hold)
    for _ = 1, hold or 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end
local function recent(name, within)
    local f = M._H[name]
    if f == nil then return false end
    local d = emu.framecount() - f
    return d >= 0 and d <= (within or 3)
end
local function wait_for(cond, n)
    for _ = 1, n do
        if cond() then return true end
        emu.frameadvance()
    end
    return cond()
end
local function start_open() return (M._H.startMenu or -1) > (M._H.menuClosed or -1) end
local function in_gear() return recent("gear") or recent("phone") or recent("submenu") end

-- Out of the Pokegear and the START menu: B until nothing's open (B is NO
-- in the YES/NO, CANCEL in the submenu, and leaves the Pokegear - never
-- picks anything). true once closed.
local function back_out()
    for _ = 1, 16 do
        if in_gear() or start_open() or Screen.yes_no_waiting() then
            press("B")
            frames(20)
        else
            -- (between screens nothing runs for a moment: closed only if it stays so)
            local quiet = true
            for _ = 1, 40 do
                frames(1)
                if in_gear() or start_open() or Screen.yes_no_waiting() then quiet = false; break end
            end
            if quiet then return true end
        end
    end
    return not (in_gear() or start_open())
end

local function name_of(id) local t = M.TRAINERS[id]; return t and t.name or ("contact " .. tostring(id)) end

-- To id's CALL / DELETE / CANCEL box: START, POKeGEAR, Right to the phone
-- card (past the Map card if it's owned; Left back from the Radio), Down to
-- him, A. Standing in the overworld (no battle, no script; the caller
-- checked). true, or false and why (backed out of everything).
local function open_contact(id)
    local function fail(why) back_out(); return false, why end
    -- standing still first (a step into grass mid-menu starts a battle)
    for _ = 1, 120 do
        if not State.moving or not State.moving() then break end
        frames(1)
    end
    for k in pairs(M._H) do M._H[k] = nil end
    -- START, POKeGEAR
    press("Start")
    if not wait_for(function() return recent("startMenu", 600) end, 120) then
        return fail(State.script_running() and "a script started (a phone call?)" or "the START menu didn't open")
    end
    frames(10)
    local row = nil
    local count = r(A.menuItems)
    if count >= 1 and count <= 10 then
        for k = 1, count do if r(A.menuItems + k) == STARTMENU_POKEGEAR then row = k end end
    end
    if not row then return fail("no POKeGEAR in the START menu") end
    for _ = 1, 12 do
        local cy = r(A.menuY)
        if cy == row then break end
        press(cy < row and "Down" or "Up")
        frames(4)
    end
    if r(A.menuY) ~= row then return fail("couldn't get the cursor onto POKeGEAR") end
    press("A")
    -- (the Clock card quits on A held into it - the press above is let go
    -- long before the Pokegear has loaded)
    if not wait_for(function() return recent("gear") end, 300) then return fail("the Pokegear didn't open") end
    -- the phone card
    for _ = 1, 8 do
        if wait_for(function() return recent("phone") end, 40) then break end
        local card = r(A.gearCard)
        if card == CARD_RADIO then press("Left")
        elseif card < CARD_PHONE then press("Right") end
    end
    if not (recent("phone") and r(A.gearState) == STATE_PHONE and r(A.gearCard) == CARD_PHONE) then
        return fail("couldn't get to the phone card")
    end
    -- the contact: Down/Up until scroll + cursor is his place in the list
    local i = M.index(id)
    for _ = 1, 24 do
        local at = r(A.phoneScroll) + r(A.phoneCursor)
        if at == i then break end
        press(at < i and "Down" or "Up")
        frames(6)
    end
    if r(A.phoneScroll) + r(A.phoneCursor) ~= i or r(A.phoneList + i) ~= id then
        return fail("couldn't get the cursor onto " .. name_of(id))
    end
    frames(4)
    press("A")
    if not wait_for(function() return recent("submenu") end, 60) or r(A.phoneSelected) ~= id then
        return fail("the CALL / DELETE / CANCEL box didn't open for " .. name_of(id))
    end
    return true
end

-- The box's cursor onto row (0 CALL, 1 DELETE; it takes presses as they
-- start: one at a time). true once there.
local function submenu_to(row)
    for _ = 1, 6 do
        local c = r(A.submenuCursor)
        if c == row then break end
        press(c < row and "Down" or "Up")
        frames(6)
    end
    return r(A.submenuCursor) == row
end

-- Delete id's number: to his box (open_contact), DELETE, YES to "Delete
-- this stored phone number?", then B out of the Pokegear and the START
-- menu. Call it standing in the overworld (no battle, no script). true, or
-- false and why.
function M.delete(id, opts)
    opts = opts or {}
    if not M.registered(id) then return true end
    if not M.TRAINERS[id] then return false, "only trainers' numbers are deleted here (Mom's and Elm's can't be)" end
    if State.in_battle() then return false, "in a battle" end
    if State.script_running() then return false, "a script is running" end
    local function fail(why) back_out(); return false, why end
    local opened, whyNot = open_contact(id)
    if not opened then return false, whyNot end
    -- DELETE
    if not submenu_to(1) then return fail("couldn't get the cursor onto DELETE") end
    press("A")
    -- "Delete this stored phone number?" YES/NO - the cursor starts on YES
    if not wait_for(function() return recent("askDelete", 600) and Screen.yes_no_waiting() end, 300) then
        return fail("the \"Delete this stored phone number?\" question didn't come")
    end
    Screen.answer(true, press)
    wait_for(function() return not M.registered(id) end, 120)
    frames(20)
    local gone = not M.registered(id)
    back_out()
    if not gone then return false, "the number was still there after YES" end
    return true
end

local CALL_FRAMES = 60 * 90   -- the rings, his text and the hang-up take about 20 seconds

-- Open the contact and choose CALL. Press A at text arrows. Hang-up
-- accepts A or B. Use B to leave the contact list, Pokegear and START
-- menu so we don't reopen the contact. Not from a map without phone service or
-- from his own (the game says "just talk to him" there: nothing happens).
-- Standing in the overworld (no battle, no script). true once he answered
-- (what he said: his flags - M.ready), or false and why.
function M.call(id, opts)
    opts = opts or {}
    if not M.TRAINERS[id] then return false, "only trainers are phoned here" end
    if not M.registered(id) then return false, name_of(id) .. "'s number isn't in the phone" end
    if State.in_battle() then return false, "in a battle" end
    if State.script_running() then return false, "a script is running" end
    local spot = M.call_spot(id)
    if not spot.service then return false, "no phone service here" end
    if spot.home then return false, "on his own map (the game says \"just talk to him\")" end
    local function fail(why) back_out(); return false, why end
    local opened, whyNot = open_contact(id)
    if not opened then return false, whyNot end
    if not submenu_to(0) then return fail("couldn't get the cursor onto CALL") end
    press("A")
    if not wait_for(function() return recent("makeCall", 600) end, 60) then return fail("the call didn't start") end
    -- (the whole call runs inside one Pokegear step: the Pokegear's own
    -- hooks are quiet until it's back on the phone card)
    local n, lastB, ended = 0, 0, false
    while n < CALL_FRAMES do
        local over = M._H.hangUp or M._H.noService
        if over and (recent("phone") or emu.framecount() - over > 300) then ended = true; break end
        if recent("finishCall") then
            press("B"); frames(4); n = n + 9
        elseif ButtonWait.advance_text and ButtonWait.advance_text(Screen, true) then
            n = n + 1
        elseif ButtonWait.waiting() then
            n = n + ButtonWait.advance(press, "B")
        elseif not ButtonWait.available() and n - lastB >= 6 then
            -- (no ButtonWait hooks in this ROM: a B now and then - nothing
            -- in a call takes it as anything but "go on")
            press("B"); lastB = n; n = n + 5
        else
            frames(1); n = n + 1
        end
    end
    local answered, noService, outOfArea = M._H.calleeScript ~= nil, M._H.noService ~= nil, M._H.outOfArea ~= nil
    frames(10)
    local closed = back_out()
    if noService then return false, "no phone service here (\"You're out of the service area.\")" end
    if outOfArea then return false, "\"That number is out of the area.\"" end
    if not answered then
        return false, ended and "he didn't answer (his own map? \"just talk to him\")" or "the call didn't go through"
    end
    if not ended then return false, "the call didn't end in time" end
    if not closed then return false, "the call was made but the menus didn't close" end
    return true
end

local SERIOUS = {shiny = true, whiteout = true, data = true, stopped = true}

-- Get id's number: walk to him and talk, YES to his number (story.lua's
-- answer: YES while wCurCaller is him). Not beaten yet: that talk is the
-- battle, so he's talked to again (data/joey.lua, seen in the game
-- 2026-11-08). true, or false and why.
function M.register(id, opts)
    opts = opts or {}
    local t = M.TRAINERS[id]
    if not t then return false, "no phone trainer " .. tostring(id) end
    if t.never then return false, t.never end
    if M.registered(id) then return true end
    if M.full() then return false, "the phone is full" end
    if t.noNumberOnSwarm and M.swarm_on(id) then return false, "swarm day" end
    local function talk()
        Story.acceptNumber = id
        local ok, why = Story.talk_to(t.map, t.script, opts)
        Story.acceptNumber = false
        return ok, why
    end
    local ok, why = talk()
    if not ok and SERIOUS[why] then return false, why end
    -- (no way there, or stuck on it: a second try now walks the same way -
    -- the later retry, M.RETRY_MINUTES, is the one; the Route 35 replay)
    local w = tostring(why or "")
    if not ok and (w == "stuck" or w:find("^no route")) then return false, why end
    if not M.registered(id) then
        ok, why = talk()
        if not ok and SERIOUS[why] then return false, why end
    end
    if M.registered(id) then return true end
    return false, why or "he didn't ask"
end

-- A rematch with id (registered, his flag set): walk there and talk. Not
-- Joey's (data/joey.lua). nil, or why the hunt must stop; and the money won.
function M.rematch(id, opts)
    local t = M.TRAINERS[id]
    local before = State.money()
    Story.acceptNumber = id
    local ok, why = Story.talk_to(t.map, t.script, opts or {})
    Story.acceptNumber = false
    if not ok and SERIOUS[why] then return why, 0 end
    local gained = State.money() - before
    if gained > 0 and M.on_win then pcall(M.on_win, id, gained) end
    return nil, gained, why
end

-- ------------------------------------------------------------ the round

local function today() return os.date("%Y-%m-%d") end

local function due(rec, tries)
    if not rec then return true end
    if rec.n >= tries then return false end
    return os.time() - (rec.at or 0) >= M.RETRY_MINUTES * 60
end

-- What the plan is, said when it changes.
local function plan_text(want, have)
    local keep, add, drop = {}, {}, {}
    local ids = {}
    for id in pairs(want) do ids[#ids + 1] = id end
    table.sort(ids)
    local isIn = {}
    for _, id in ipairs(have) do isIn[id] = true end
    for _, id in ipairs(ids) do
        local s = name_of(id) .. " (" .. want[id] .. ")"
        if isIn[id] then keep[#keep + 1] = s else add[#add + 1] = s end
    end
    for _, id in ipairs(have) do
        if M.TRAINERS[id] and not want[id] then drop[#drop + 1] = name_of(id) end
    end
    local parts = {}
    if #keep > 0 then parts[#parts + 1] = "keeping " .. table.concat(keep, ", ") end
    if #add > 0 then parts[#parts + 1] = "getting " .. table.concat(add, ", ") end
    if #drop > 0 then parts[#parts + 1] = "deleting " .. table.concat(drop, ", ") end
    if #parts == 0 then return "no rematch trainers wanted" end
    return table.concat(parts, "; ")
end

local DAYS = {[0] = "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"}
local TIMES = {MORN = "morning", DAY = "day", NITE = "night"}
local function window_text(t) return DAYS[t.weekly.day] .. " " .. TIMES[t.weekly.time] end

-- The ids, in order (pairs' order changes from run to run).
local function sorted(set)
    local ids = {}
    for id in pairs(set) do ids[#ids + 1] = id end
    table.sort(ids)
    return ids
end

-- A wanted, registered trainer whose weekly call is due now (M.weekly),
-- wherever the bot is: his id and home map const, or nil - for the hunt
-- (a map with phone service that isn't his is where the call can be made).
function M.weekly_due(ctx)
    ctx = ctx or {}
    local gates = ctx.gates or M.gates()
    local want = M.wanted(setmetatable({gates = gates}, {__index = ctx}))
    for _, id in ipairs(sorted(want)) do
        if M.registered(id) and M.weekly(id, {gates = gates, clock = ctx.clock}) then return id, M.TRAINERS[id].home end
    end
    return nil
end

-- A weekly call's rematch waiting: his READY with the week's flag (only his
-- callee script sets that flag, and midnight wipes both).
local function weekly_ready(id)
    local t = M.TRAINERS[id]
    return t and t.weekly and t.weekly.use and M.ready(id) and M.weekly_used(id)
end

-- One step towards M.wanted: a wanted trainer's weekly call made when it's
-- due (M.weekly; from a map with phone service that isn't his - else not
-- this round), else a missing number got (swarm callers first), else an
-- unwanted trainer's deleted (first, if the phone is full), else a wanted
-- trainer's rematch while M.farming() says money's wanted - or the one his
-- weekly call set up, whatever the money. Never in a battle or a script.
-- opts: the walker's (say, catch...), opts.ctx: a ctx instead of
-- M.context(), opts.clock: the game's clock instead of M.clock() (tests).
-- nil (hunt on), or why the hunt must stop.
function M.look_after(opts)
    opts = opts or {}
    local say = opts.say or log
    if State.in_battle() or State.script_running() then return nil end
    local ctx = opts.ctx
    if not ctx and M.context then
        local ok, c = pcall(M.context)
        if ok then ctx = c else say("(The phone plan's context failed: " .. tostring(c) .. ".)") end
    end
    if not ctx then return nil end
    local want = M.wanted(ctx)
    M.last = want
    local have = M.list()
    local text = plan_text(want, have)
    if text ~= M.state.planSaid then
        M.state.planSaid = text
        say("Phone plan: " .. text .. ".")
    end
    M.state.tries = M.state.tries or {}
    M.state.deletes = M.state.deletes or {}
    M.state.calls = M.state.calls or {}
    M.state.fights = M.state.fights or {}
    -- a weekly call due
    local gates = ctx.gates or M.gates()
    for _, id in ipairs(sorted(want)) do
        local t = M.TRAINERS[id]
        if M.registered(id) and M.weekly(id, {gates = gates, clock = opts.clock}) then
            local spot = M.call_spot(id)
            local rec = M.state.calls[id]
            if not rec or rec.day ~= today() then rec = {day = today(), n = 0, at = 0}; M.state.calls[id] = rec end
            if not spot.service or spot.home then
                if rec.waitSaid ~= spot.key then
                    rec.waitSaid = spot.key
                    say(string.format("(%s's %s call waits for a map with phone service that isn't %s.)", t.name, window_text(t), t.map))
                end
            elseif rec.n < M.CALL_TRIES and os.time() - rec.at >= M.CALL_RETRY_MINUTES * 60 then
                rec.n, rec.at = rec.n + 1, os.time()
                say(string.format("Phoning %s - %s, his rematch for the week ($%d).", t.name, window_text(t), M.payout(t, gates)))
                local ok, why = M.call(id, opts)
                if ok and M.ready(id) then
                    say(string.format("%s wants a rematch on %s (his flag checked in the game).", t.name, t.map))
                elseif ok then
                    say(string.format("(%s answered but wants no rematch - %s.)", t.name, M.weekly_used(id) and "the week's call was used" or "not his window after all?"))
                elseif rec.n < M.CALL_TRIES then
                    say(string.format("(Couldn't phone %s: %s - trying again in %d minutes.)", t.name, tostring(why), M.CALL_RETRY_MINUTES))
                else
                    say(string.format("(Couldn't phone %s after %d tries: %s - not again today.)", t.name, M.CALL_TRIES, tostring(why)))
                end
                return nil
            end
        end
    end
    -- the unwanted numbers
    local extra = {}
    for _, id in ipairs(have) do
        if M.TRAINERS[id] and not want[id] and (M.state.deletes[id] or 0) < M.DELETE_TRIES then extra[#extra + 1] = id end
    end
    local function delete_one()
        local id = extra[1]
        M.state.deletes[id] = (M.state.deletes[id] or 0) + 1
        say("Deleting " .. name_of(id) .. "'s number in the Pokegear - not wanted now.")
        local ok, why = M.delete(id, opts)
        if ok then say(name_of(id) .. "'s number is deleted (checked in the game's phone list).")
        else say("(Couldn't delete " .. name_of(id) .. "'s number: " .. tostring(why) .. ".)") end
        return nil
    end
    -- the missing ones (swarm callers first: they're why the rule wants them)
    local missing = {}
    for id in pairs(want) do
        if not M.registered(id) and due(M.state.tries[id], M.TRIES) then missing[#missing + 1] = id end
    end
    table.sort(missing, function(a, b)
        local sa, sb = M.TRAINERS[a].swarm ~= nil, M.TRAINERS[b].swarm ~= nil
        if sa ~= sb then return sa end
        return a < b
    end)
    for _, id in ipairs(missing) do
        local t = M.TRAINERS[id]
        if t.noNumberOnSwarm and M.swarm_on(id) then
            if M.state.swarmSaid ~= today() .. ":" .. id then
                M.state.swarmSaid = today() .. ":" .. id
                say(string.format("(%s won't give his number on a %s swarm day - trying again tomorrow.)", t.name, t.swarm.name))
            end
        elseif M.full() then
            if #extra > 0 then return delete_one() end
            if not M.state.fullSaid then
                M.state.fullSaid = true
                say("(The phone is full - no room for " .. t.name .. "'s number.)")
            end
        else
            local rec = M.state.tries[id] or {n = 0}
            rec.n, rec.at = rec.n + 1, os.time()
            M.state.tries[id] = rec
            say(string.format("Getting %s's number on %s - %s.", t.name, t.map, want[id]))
            local ok, why = M.register(id, opts)
            if not ok and SERIOUS[why] then return why end
            if ok then
                say(t.name .. "'s number is in the phone (checked in the game's phone list).")
            elseif rec.n < M.TRIES then
                say(string.format("(Couldn't get %s's number: %s - trying again in %d minutes.)", t.name, tostring(why), M.RETRY_MINUTES))
            else
                say(string.format("(Couldn't get %s's number after %d tries: %s - not again this session.)", t.name, M.TRIES, tostring(why)))
            end
            return nil
        end
    end
    if #extra > 0 then return delete_one() end
    -- a wanted trainer's rematch (not Joey's: data/joey.lua does his) - and
    -- one a weekly call set up, money wanted or not (a few walks a day)
    local farming = M.farming and M.farming()
    for _, id in ipairs(sorted(want)) do
        if id ~= 15 and M.registered(id) and M.ready(id) then
            local t = M.TRAINERS[id]
            local weeklyOne = weekly_ready(id)
            local rec = M.state.fights[id]
            if not rec or rec.day ~= today() then rec = {day = today(), n = 0, noRouteAt = rec and rec.noRouteAt}; M.state.fights[id] = rec end
            -- (no way to him from here - Kanto before Snorlax, Route 32 out of
            -- reach: not tried again for M.NO_ROUTE_WAIT; the Gold run,
            -- 2026-12-13, walked off to Ralph every 40 s for half an hour)
            local blocked = rec.noRouteAt and os.time() - rec.noRouteAt < M.NO_ROUTE_WAIT
            -- (too far for what he pays: more than M.MAX_MAPS maps away - Ralph
            -- from Mt. Silver was 15 maps, 1,250 steps there and back for $760,
            -- every 15 minutes; the Gold run, 2026-12-13. Not again for
            -- M.NO_ROUTE_WAIT - he's taken when the hunt is nearer)
            if not blocked and not weeklyOne and World and World.map_distances and World.key_of then
                local okD, far = pcall(function()
                    local here = State.where().map
                    local there = World.key_of(t.map)
                    local dist = there and World.map_distances(here)[there]
                    return dist ~= nil and dist > M.MAX_MAPS, dist
                end)
                if okD and far then
                    rec.noRouteAt = os.time()
                    say(string.format("(%s wants a rematch, but %s is more than %d maps away - later, when the hunt is nearer.)", t.name, t.map, M.MAX_MAPS))
                    blocked = true
                end
            end
            if not blocked and (farming or (weeklyOne and rec.n < M.WEEKLY_FIGHT_TRIES)) then
                if not farming then rec.n = rec.n + 1 end
                say(string.format("%s wants a rematch%s - off to %s. ($%d)", t.name, weeklyOne and (" (his " .. window_text(t) .. " call)") or "", t.map, State.money()))
                local stop, gained, why = M.rematch(id, opts)
                if stop then return stop end
                if gained > 0 then say(string.format("Beat %s again: +$%d ($%d now).", t.name, gained, State.money()))
                else
                    say("(" .. t.name .. "'s rematch didn't happen: " .. tostring(why) .. ".)")
                    if tostring(why):find("no route", 1, true) or tostring(why):find("no way", 1, true) then
                        rec.noRouteAt = os.time()
                        say(string.format("(No way to %s from here - not again for %d minutes.)", t.name, M.NO_ROUTE_WAIT // 60))
                    end
                end
                return nil
            end
        end
    end
    return nil
end

-- Its ROM hooks only while it's in use (the "Callers" hook group -
-- data/memory.lua; the speed check, 2026-11-11: always-on hooks slowed
-- BizHawk's core ~10x). Wrapped here, before anything keeps its own copy.
for _, name in ipairs({"delete", "call"}) do
    local f = M[name]
    M[name] = function(...)
        local mem = M._mem
        if mem and mem.WithHookGroup then return mem.WithHookGroup("Callers", f, ...) end
        return f(...)
    end
end

return M
