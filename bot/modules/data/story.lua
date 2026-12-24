-- story.lua (lives in modules/data/)
-- Plays the story: a list of steps (data/story_steps.lua), each with the
-- event flag that says it's done and what to do for it - walk somewhere,
-- talk to someone, train. Done steps are skipped, so it picks up wherever
-- the save is.
--
-- Cutscenes and talks are run by M.run_script, which the walker also uses
-- for any script that starts on the way (a scene trigger, a phone call):
--   * text: A;
--   * YES/NO: answered by M.ANSWERS (the words in the box - "nickname" NO,
--     "Daylight Saving" NO, TOTODILE YES...); anything else NO, and the
--     screen goes in the log;
--   * Mom's "What day is it?": today's day from the PC's clock;
--   * the rival's name: START, then A on END - an empty name, so the game
--     gives him its default (SILVER).
-- Battles that start in a script go to the walker (data/fighter.lua).
--
-- Each menu is recognised by the game's own routine for it (ROM hooks).

local M = {}

local Screen = require("data.screen")
local World, State, ButtonWait, Walker, D
local log = print

local function rom(bank, addr) return bank == 0 and addr or bank * 0x4000 + (addr - 0x4000) end
-- (pokecrystal11.sym; English Crystal 1.0 and 1.1 share them)
local HOOKS = {
    yesNo = rom(0x00, 0x1DD2),        -- PlaceYesNoBox (YesNoBox falls into it)
    day = rom(0x24, 0x496A),          -- SetDayOfWeek.loop2: "What day is it?", every frame
    naming = rom(0x04, 0x5915),       -- NamingScreenJoypadLoop: every frame on the naming screen
}
local A = {
    tempDay = 0xD002,                 -- wTempDayOfWeek: the day the menu shows (0 Sunday)
    partyCount = 0xDCD7, party = 0xDCDF, partyLen = 0x30,
}

-- YES/NO: the first pattern found in the box's text (lower case) wins.
M.ANSWERS = {
    {"nickname", false},                 -- "Give a nickname to...?"
    {"you received?", false},            -- ...its last two lines: "the TOTODILE you / received?"
    {"know how to use", true},           -- Mom: "do you know how to use the PHONE?"
    {"daylight", false},                 -- Mom: "Is it Daylight Saving Time now?" - no
    {"is that ok", true},                -- "...(no DST), is that OK?"
    {"is it?", true},                    -- "SUNDAY, is it?"
    -- trainers asking for your phone number: NO - except Youngster Joey
    -- (data/joey.lua sets acceptNumber while it talks to him: his
    -- rematches pay for balls) and the trainer data/callers.lua is
    -- registering (acceptNumber = his phone id - M.answer below)
    {"number", function() return M.acceptNumber == true end},
    -- (the Day-Care's "Want me to / raise a POKéMON?" and "Should I raise a
    -- / POKéMON for you?" (data/text/common_1.asm) would hit Elm's "raise a"
    -- below - NO: section 3 talks to the Day-Care man for the Odd Egg, and
    -- nothing is left there yet; breeding comes later)
    {"want me to raise a", false},
    {"should i raise a", false},
    {"raise a", true},                   -- Elm: "I'd like you to raise a POKéMON" (says it till you do)
    {"recently caught", true},
    {"need your help", true},            -- ...and if it was NO: "But... Please, I need your help!"
    {"totodile", true},                  -- the starter
    {"cyndaquil", false},
    {"chikorita", false},
    {"catch", false},                    -- Route 29: "show you how to catch POKéMON?" - no tutorial
    {"heal your", true},                 -- Elm's healing machine
    {"money", false},                    -- Mom: "save your money?" - no
    {"egg", true},                       -- Elm's aide in Violet: "take the POKéMON EGG?"
    {"want this", false},                -- Route 32's Slowpoke Tail seller: "just ¥1,000,000! / You'll want this!"
    -- The rods' Fishing Gurus: YES.
    {"my rods", true},                   -- Old Rod, Route 32: "Would you like one / of my RODS?"
    {"face the sea", true},              -- Good Rod, Olivine: "Would you like to face the sea and fish?"
    {"i know i'm right", true},          -- Super Rod, Route 12: "So? I know I'm / right."
    -- The S.S. Aqua (Kanto, 2026-12-07): "Will you be board- / ing today?" -
    -- YES for the first trip only (Vermilion's port sets FIRST_TIME on
    -- arrival); a later walk past the gangway says NO.
    {"ing today?", function() return M._flag_on ~= nil and not M._flag_on("EVENT_FAST_SHIP_FIRST_TIME") end},
    -- (Headbutt: data/field_hunt.lua answers "Want to HEADBUTT it?" itself;
    -- here too, in case a script shows it)
    {"headbutt", true},
    -- Cut (section 3: Ilex Forest's tree at 8,25, every crossing): "This
    -- tree can be / CUT!", then a new box "Want to use CUT?" - YES
    -- (data/text/common_2.asm _AskCutText; the "This tree can be CUT!" one
    -- alone asks nothing)
    {"use cut", true},
    -- The Bike Shop's clerk (maps/GoldenrodBikeShop.asm): "Could you ride a
    -- / BICYCLE and adver- / tise for me?" - the box shows the last two
    -- lines, broken after "adver-", so not "advertise" - YES
    {"tise for me", true},
    -- The Radio Card quiz: take it, then YES, YES, NO, YES, NO - a wrong
    -- answer ends it. Each matches what its box shows at the question.
    {"take the quiz", true},                 -- "Would you like to / take the quiz?"
    {"appears only in the morning", true},   -- Q1 "that appears only / in the morning?"
    {"berry at a mart", true},               -- Q2 "Is this statement correct?" ... "You can't buy a / BERRY at a MART."
    {"the move flash", false},               -- Q3 "Does HM01 contain / the move FLASH?" (it's Cut)
    {"who uses bird", true},                 -- Q4 "...VIOLET GYM LEADER" ... "who uses bird / POKéMON?"
    {"on their reels", false},               -- Q5 "have CHARMANDER / on their reels?"
    -- Gold/Silver's quiz asks other questions (pokegold maps/RadioTower1F.asm:
    -- YES, YES, NO, YES, NO; the Gold run, 2026-12-13, answered NO to Q1)
    {"be displayed on a", true},             -- Q1 "Can the TOWN MAP / be displayed on a / #GEAR?"
    {"female only", true},                   -- Q2 "Can NIDORINA be / female only?"
    {"use aprikorn", false},                 -- Q3 "# BALL crafts- / man, use APRIKORN?"
    {"learn any tm move", true},             -- Q4 "MAGIKARP won't / learn any TM move?"
    {"host of the show", false},             -- Q5 "Is MARIE the co- / host of the show?"
    -- Section 4 (docs/section4_draft.md): the Sudowoodo ("It's a weird tree. /
    -- Use SQUIRTBOTTLE?" - soft_reset.lua's static puts it first too), Rock
    -- Smash ("Want to use ROCK / SMASH?", common_2.asm) and the Itemfinder man
    -- in Ecruteak ("Am I right, or am / I right?").
    {"squirtbottle", true},
    {"smash?", true},
    {"i right?", true},
    -- Section 5 (docs/section5_draft.md): the Good Rod ("face the sea and /
    -- fish?" - "face the sea" above takes it too) and Strength ("Want to use
    -- / STRENGTH?").
    {"fish?", true},
    {"strength?", true},
    -- Section 6: Jasmine at the Lighthouse top, "...Will / that medicine cure /
    -- AMPHY?" (OlivineLighthouse6F.asm JasmineCureAmphyText) - YES.
    {"amphy?", true},
    -- Section 7: Lance at the Lake of Rage, "...could you help me /
    -- investigate?" and again "Are you / going to help me?" - YES.
    {"investigate?", true},
    {"help me?", true},
    -- Section 8: the Underground switches ("It's OFF. / Turn it ON?" - never
    -- off), Whirlpool ("Want to use / WHIRLPOOL?"), Waterfall (section 9).
    {"turn it off?", false},
    {"turn it on?", true},
    {"whirlpool?", true},
    {"waterfall?", true},
    -- Section 9: the Indigo Center's Teleport Guy ("Would you like to / go
    -- home now?") - never: NO, or the bot lands in New Bark.
    {"go home now?", false},
}
-- Menus answered by the question on screen (section 8: the Dragon Shrine's
-- test, DragonShrine.asm - five 3-item menus, cursor on the first; a wrong
-- answer only repeats the question). {words, n}: n Downs, then A. Checked
-- in run_script when a menu waits and the box shows one of these.
M.MENU_ANSWERS = {
    -- (only what the box still shows when the menu opens - the last two
    -- lines: Q4's "What is most" had scrolled off and the bot stalled
    -- there, 2026-12-06; and no item names - Q3's "Weak person" took Q5's
    -- old "weak")
    {"which is more", 1},            -- Q5 "Which is more / important?" (Tough / Both / Weak) - Both
    {"to you?", 0},                  -- Q1 "What are #MON / to you?" - Pal
    {"win battles?", 0},             -- Q2 "...helps you to / win battles?" - Strategy
    {"wish to battle?", 2},          -- Q3 "trainer do you / wish to battle?" - Anybody
    {"important for", 0},            -- Q4 "important for / raising #MON?" - Love
}
M.unknown = {}    -- questions answered NO for want of a rule, for the log
-- acceptNumber: true = YES to everything (Joey, data/joey.lua); a phone id
-- = YES to that trainer only (data/callers.lua); false/nil = the rules.
M.acceptNumber = nil
M.CUR_CALLER = 0xDBF9   -- wCurCaller: the phone trainer whose script runs (pokecrystal11.sym)

local H = {}

function M.setup(world, state, buttonWait, mem, walker, battleData, logger)
    World, State, ButtonWait, Walker, D = world, state, buttonWait, walker, battleData
    M._mem = mem          -- (its hook group switched on around the entry points below)
    log = logger or print
    M.sceneOn = {}
    if World and World.SCENE_IF then
        local function rival_open(k) return function() return State.read8(M.RIVAL_AZALEA_SCENE) ~= 1 or M.sceneOn["AzaleaTown:" .. k] == true end end
        World.SCENE_IF.AzaleaTown = {["5,10"] = rival_open("5,10"), ["5,11"] = rival_open("5,11")}
    end
    if mem then
        for name, addr in pairs(HOOKS) do
            mem.RegisterROMHook(addr, function() H[name] = emu.framecount() end, "Story " .. name, nil, "Story")
        end
    end
end

local function r(a) return State.read8(a) end
local function frames(n) for _ = 1, n do emu.frameadvance() end end
local function press(btn, hold)
    for _ = 1, hold or 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end
-- (a hook time ahead of now: a savestate was loaded since - not recent)
local function recent(name, within)
    if H[name] == nil then return false end
    local d = emu.framecount() - H[name]
    return d >= 0 and d <= (within or 2)
end

-- The screen's text (all 18 rows), for the questions and the log.
function M.screen_text() return Screen.text() end

-- YES or NO for the box on screen: true / false, and the rule's pattern.
-- (the rows are joined with spaces first: the box breaks lines anywhere -
-- "that I recently / caught.")
function M.answer(text)
    -- Talking to Joey (data/joey.lua): YES to whatever he asks - the box
    -- shows only the question's last lines ("so I think it'd be / a good
    -- motivator."), "number" was in the text before: seen in the game,
    -- 2026-11-08. His only questions: the number, "battle again, OK?".
    if M.acceptNumber == true then return true, "joey" end
    local t = text:lower():gsub(" / ", " ")
    -- The trainer data/callers.lua is registering: YES while the
    -- game's wCurCaller (DBF9) is him - every phone trainer's script loads
    -- it first thing ("loadvar VAR_CALLERID, PHONE_..." - maps/Route32.asm),
    -- so another trainer asking on the way gets NO. The box shows only the
    -- question's last lines (Joey's, above), so not by the word "number";
    -- but a question with a NO rule of its own stays NO (DBF9 is left over
    -- from his last call or talk until someone else's).
    -- (Gold/Silver's trainer scripts don't loadvar VAR_CALLERID first -
    -- pokegold maps/Route32.asm - so wCurCaller isn't him there: the number
    -- question while M.acceptNumber is set is taken as his. Told by Gold's
    -- rematch events in world_data, which Crystal's has none of. The Gold
    -- run, 2026-12-13: "Couldn't get Fisher Ralph's number after 3 tries")
    local gsCaller = type(M.acceptNumber) == "number" and World and World.data and World.data.flags
        and World.data.flags.EVENT_JOEY_READY_FOR_REMATCH ~= nil
    if type(M.acceptNumber) == "number" and State and (gsCaller or State.read8(M.CUR_CALLER) == M.acceptNumber) then
        for _, a in ipairs(M.ANSWERS) do
            if a[1] ~= "number" and a[2] == false and t:find(a[1], 1, true) then return false, a[1] end
        end
        return true, "caller " .. M.acceptNumber
    end
    for _, a in ipairs(M.ANSWERS) do
        if t:find(a[1], 1, true) then
            local v = a[2]
            if type(v) == "function" then v = v() == true end
            return v, a[1]
        end
    end
    return false, nil
end

-- Today, 0 Sunday - 6 Saturday, from the PC's clock.
function M.today() return (os.date("*t").wday or 1) - 1 end

-- Run the script under way to its end: text with A, the questions per
-- M.ANSWERS, the day menu, the naming screen. Returns "battle" if one
-- starts (the walker fights it, then calls this again), else nil.
function M.run_script(opts)
    opts = opts or {}
    local say = opts.say or log
    local n, idle = 0, 0
    local handled = false
    local menuFor = Screen.watch()
    -- (quiet: frames in a row a script ran with nothing here to answer)
    local quiet = 0
    while n < 60 * 60 * 3 do
        local wasQuiet = quiet
        quiet = 0
        -- (the caller's own end: data/soft_reset.lua - a gift in the party,
        -- not shiny: the rest of the giver's talk isn't waited out)
        if opts.stop and opts.stop() then return "stop" end
        if State.in_battle() then return "battle" end
        -- (a scene's own end flag - Lance beaten: the cutscene, the Hall of
        -- Fame and the credits are the credits action's, which says how it's
        -- going; waited out here the guard took it for a stall, 2026-12-06)
        if M.script_until and M._flag_on and M._flag_on(M.script_until) then return "until" end
        -- (a YES/NO: the box's hook, or one seen on screen waiting for input)
        if recent("yesNo", 30) or Screen.yes_no_waiting() then
            H.yesNo = nil
            Screen.wait_yes_no(300)        -- (answer once it takes input)
            local text = M.screen_text()
            -- (a shiny given or hatched: the chat's name - data/nickname.lua)
            if require("data.nickname").answer_question(text, press, frames, say) then
                H.naming, H.yesNo = nil, nil
                n = n + 600
            else
                local yes, rule = M.answer(text)
                if not rule then
                    M.unknown[#M.unknown + 1] = text
                    say("(A question I have no rule for - NO: " .. text .. ")")
                end
                Screen.answer(yes, press)
                n = n + 15
            end
            handled = true
        elseif recent("day") then
            -- "What day is it?": Up/Down to today, then A (the "..., is it?" YES/NO follows)
            local want = M.today()
            for _ = 1, 10 do
                local now = r(A.tempDay)
                if now == want then break end
                press(((want - now) % 7 <= 3) and "Up" or "Down")
                frames(6)
            end
            say(string.format("Mom asks the day - %s.", os.date("%A")))
            press("A")
            frames(10)
            n = n + 60
            handled = true
        elseif recent("naming") then
            -- The rival's name: an empty one - START (the cursor to END), A.
            frames(20)
            press("Start"); frames(10)
            press("A"); frames(30)
            say("A naming screen: left empty, so the game uses its own name (the rival: SILVER).")
            n = n + 60
            handled = true
        elseif Screen.menu_waiting() and (function()
                -- (a menu answered by its question - M.MENU_ANSWERS)
                local t = M.screen_text():lower()
                for _, a in ipairs(M.MENU_ANSWERS) do
                    if t:find(a[1], 1, true) then
                        frames(10)
                        for _ = 1, a[2] do press("Down"); frames(8) end
                        press("A"); frames(20)
                        say(string.format("(Answered the menu: %s - item %d.)", a[1], a[2] + 1))
                        return true
                    end
                end
                return false
            end)() then
            n = n + 40
            handled = true
        elseif ButtonWait.advance_text and ButtonWait.advance_text(Screen) then
            n, idle, handled = n + 1, 0, true
        elseif ButtonWait.waiting() then
            n = n + ButtonWait.advance(press, "A")
            idle = 0
            handled = true
        elseif menuFor(Screen.menu_waiting()) > 600 then
            -- (watchdog: some other menu waiting 10 seconds in a script -
            -- nothing here knows it: back out, and say what it was)
            say("(A menu was left waiting - " .. M.screen_text() .. " - pressing B.)")
            press("B")
            n = n + 10
            handled = true
        else
            emu.frameadvance()
            n = n + 1
            if not State.script_running() then
                idle = idle + 1
                if idle > (handled and 30 or 4) then break end
            else
                idle = 0
                -- (a script standing still 30 s with no text, question or
                -- menu seen: something left open nothing here knows - the
                -- Gold run, 2026-12-16: after a field potion in switch-
                -- training the walker sat in here 10 game minutes. B backs
                -- out of any menu; on a plain cutscene it does nothing)
                quiet = wasQuiet + 1
                if quiet >= 1800 then
                    quiet = 0
                    say("(A script stood still 30 s with nothing to answer - " .. M.screen_text() .. " - pressing B.)")
                    press("B")
                    n = n + 10
                end
            end
        end
    end
    return nil
end

-- ------------------------------------------------------------ steps

local function flag_on(name)
    local n = World.data.flags[name]
    if n == nil then error("no event flag called " .. tostring(name)) end
    return State.flag(n)
end
M._flag_on = flag_on      -- (for run_script, above this)

local function lead_level()
    local n = math.min(r(A.partyCount), 6)
    local best = 0
    for i = 0, n - 1 do
        local base = A.party + i * A.partyLen
        if r(0xDCD8 + i) ~= 0xFD then return r(base + 31) end
    end
    return best
end
M.lead_level = lead_level
-- The highest level in the party (no eggs): the training step's check while
-- no team is picked yet - early on that's the starter anyway; later, a
-- low-level trainee left in front made the start's summary say "14 of the
-- 15 checkpoints".
local function top_level()
    local n = math.min(r(A.partyCount), 6)
    local best = 0
    for i = 0, n - 1 do
        if r(0xDCD8 + i) ~= 0xFD then best = math.max(best, r(A.party + i * A.partyLen + 31)) end
    end
    return best
end

-- The team side (set by story_run): data/teamer.lua, data/pc.lua,
-- data/collection.lua, species names.
M.teamer, M.pc, M.collection, M.names = nil, nil, nil, {}
function M.use_team(teamer, pc, collection, names)
    M.teamer, M.pc, M.collection, M.names = teamer, pc, collection, names or {}
end

-- A party member's level by fingerprint (nil if not in the party).
local function level_of(fp)
    for _, m in ipairs(M.collection.party()) do if M.pc.fingerprint(m) == fp then return m.level end end
    return nil
end

-- The team's lowest fighter level in the party (no team: the highest level
-- there, as the training checks it) - a lost fight's retraining starts here.
local function lowest_fighter_level()
    local low = nil
    for _, f in ipairs(M.teamer and M.teamer.fighters() or {}) do
        local lv = M.collection and level_of(f.fp)
        if lv and (not low or lv < low) then low = lv end
    end
    return low or top_level()
end

-- Anything owned that knows a sleep move (a catcher).
local function has_sleeper()
    if not M.collection then return false end
    for _, m in ipairs(M.collection.all()) do
        for _, mv in ipairs(m.moves or {}) do
            if D.moves[mv] and D.moves[mv][2] == "EFFECT_SLEEP" and not m.egg then return true end
        end
    end
    return false
end

-- M.bigFights is set by story_run.
M.bigFights = nil
M.MARGIN = 2
-- Levels added after a whiteout in a story step (a gym leader, the rival):
-- M.WHITEOUT_LEVELS more each time, back to 0 once the step is done.
M.bonus = 0
M.WHITEOUT_LEVELS = 2
-- Whited out this many times on one step: stop (a loop is a bug).
M.WHITEOUT_TRIES = 5
M.RIVAL_AZALEA_SCENE = 0xD990      -- wAzaleaTownSceneID
M.sceneOn = {}                     -- ["Map:x,y"] = true: a gated scene tile the story walks onto now
function M.next_big_fight()
    for _, f in ipairs(M.bigFights or {}) do
        local n = World.data.flags[f.beaten]
        local p = f.passed and World.data.flags[f.passed]
        if n and not State.flag(n) and not (p and State.flag(p)) then
            local top = D.trainers and D.trainers[f.trainer]
            if top then return f, top + M.MARGIN + (M.bonus or 0), top end
        end
    end
    return nil
end
-- A level from a step: a number, or "next" (the rule above).
function M.target_level(lv)
    -- (a fixed level goes up by the whiteouts' bonus too: the League's
    -- "train to 52" stayed 52 after each loss to Lance, and the bot walked
    -- straight back in - "2 more levels ... then that step again" never
    -- trained; the Gold run, 2026-12-13)
    if lv ~= "next" then return type(lv) == "number" and lv + (M.bonus or 0) or lv end
    local _, target = M.next_big_fight()
    return target or 100
end

-- A move's id by its name ("CUT", "FURY_CUTTER"), or the id itself.
local function move_id(name)
    if type(name) == "number" then return name end
    local want = (tostring(name):upper():gsub(" ", "_"))
    for id, mv in pairs(D.moves or {}) do if mv[1] == want then return id end end
    return nil
end

-- Whether a Pokemon owned (not an egg) knows this move - party or box: true
-- from M.knows(name) if set (an extra check of play's), the party's moves in
-- RAM (bytes 2-5 of each 48-byte party mon, as lead_level reads its level),
-- or M.collection.all()'s moves (boxes too). (review, 2026-11-15: party only,
-- the HM slave left in the box by teamer's cap - the Odd Egg's room - made
-- the done Cut step undone, and teach_hm then fails "the HM slave isn't in
-- the party": the story stopped though Cut was taught long ago)
M.knows = nil
local function party_ram_knows(id)
    local n = math.min(r(A.partyCount), 6)
    for i = 0, n - 1 do
        if r(0xDCD8 + i) ~= 0xFD then
            local base = A.party + i * A.partyLen
            for k = 2, 5 do if r(base + k) == id then return true end end
        end
    end
    return false
end
function M.owned_knows(name)
    if M.knows and M.knows(name) == true then return true end
    local id = move_id(name)
    if not id then error("no move called " .. tostring(name)) end
    if party_ram_knows(id) then return true end
    if not M.collection then return false end
    for _, m in ipairs(M.collection.all()) do
        if not m.egg then
            -- (collection.lua's moves are ids; an {id, pp} pair taken too)
            for _, mv in ipairs(m.moves or {}) do
                if (type(mv) == "table" and mv[1] or mv) == id then return true end
            end
        end
    end
    return false
end

-- Whether a step is done: done = "EVENT_..." (that flag set), or a table
-- {balls = true} (a Poke Ball in the bag), {level = n} (the team's
-- fighters - or the lead, without a team - at n+), {sleeper = true}
-- (something owned knows a sleep move), {flypoint = n}, {bit = {addr,
-- mask}} (a RAM bit), {knows = "CUT"} (a Pokemon owned, party or box,
-- knows that move).
-- Red (Mt. Silver): his script ends in the credits and a reset to the
-- title, with no save - nothing in the game says he's beaten. This file
-- does, by the save's trainer ID (wPlayerID D47B, 2 bytes). (2026-12-07)
-- (the record itself is goals.lua's - M.red_beaten there, the same file)
-- Each line is "ID:play minutes" (wGameTimeHours D4C4, 2 bytes big-endian,
-- wGameTimeMinutes D4C6), read once back in the game after his credits -
-- the save's own play time. Red counts as beaten only for a save of that
-- ID at that play time or later: an older save of the same game (a test
-- restarted from an earlier state, a backup) fights him again. A line
-- with no time (the 12-07 format) counts for nothing. (2026-12-14)
M.RED_FILE = (script_dir or "") .. "play_red_beaten.txt"
local function player_id() return State.read8(0xD47B) * 256 + State.read8(0xD47C) end
local function play_minutes() return (State.read8(0xD4C4) * 256 + State.read8(0xD4C5)) * 60 + State.read8(0xD4C6) end
function M.red_beaten()
    local f = io.open(M.RED_FILE, "r")
    if not f then return false end
    local t = f:read("*a") or ""
    f:close()
    local id, now = player_id(), play_minutes()
    for i, m in t:gmatch("(%d+):(%d+)") do
        if tonumber(i) == id and tonumber(m) <= now then return true end
    end
    return false
end
local function remember_red()
    local f = io.open(M.RED_FILE, "a")
    if f then f:write(string.format("%d:%d\n", player_id(), play_minutes())); f:close() end
end

function M.is_done(step)
    local d = step.done
    if d == nil then return false end
    -- (passed: done for good once the story is past that flag - a training
    -- step's "next" target moves up after each big fight: Route 31's
    -- training for Li would train for Falkner, then Bugsy...)
    if step.passed and flag_on(step.passed) then return true end
    if type(d) == "string" then return flag_on(d) end
    -- (a map's scene variable: {scene = {addr, value}, flag = "EVENT_..."}
    -- done once the flag is set and the scene isn't that value - the Azalea
    -- rival's battle scene, 1, till he's fought)
    if d.scene then
        if d.flag and not flag_on(d.flag) then return false end
        return State.read8(d.scene[1]) ~= d.scene[2]
    end
    if d.balls then local _, total = State.balls(); return total > 0 end
    if d.aideBalls then return flag_on("EVENT_GAVE_MYSTERY_EGG_TO_ELM") and State.read8(0xD987) ~= 6 end
    if d.sleeper then return has_sleeper() end
    -- (a fly point: SPAWN_* n, bit n of wVisitedSpawns (DCA5) - set by the
    -- town's MAPCALLBACK_NEWMAP as you walk in; SPAWN_VIOLET 16)
    if d.flypoint then return (State.read8(0xDCA5 + d.flypoint // 8) >> (d.flypoint % 8)) & 1 == 1 end
    -- (a RAM bit, read only: {bit = {addr, mask}} - the Radio Card is
    -- wPokegearFlags (D957) bit 1, set by the quiz's "setflag
    -- ENGINE_RADIO_CARD"; not an event flag)
    if d.bit then return State.read8(d.bit[1]) & d.bit[2] ~= 0 end
    -- (a flag cleared after another was set: {clear = F, after = G} - Misty
    -- back in her gym, EVENT_TRAINERS_IN_CERULEAN_GYM cleared by the Route
    -- 25 date, once the Cerulean Gym grunt has run off)
    if d.clear then return (d.after == nil or flag_on(d.after)) and not flag_on(d.clear) end
    -- (Red beaten: no flag survives his credits - M.red_beaten's record)
    if d.redBeaten then return M.red_beaten() end
    -- (a move some Pokemon owned knows, eggs aside, in the box too:
    -- {knows = "CUT"} - the HM slave taught Cut)
    if d.knows then return M.owned_knows(d.knows) end
    if d.roles then return M.role_next == nil or M.role_next() == nil end
    if d.owns then
        if not M.collection then return false end
        local want = {}
        for _, n in ipairs(d.owns) do want[n:upper()] = true end
        for _, m in ipairs(M.collection.all()) do
            if not m.egg and want[tostring(M.names[m.species] or ""):upper()] then return true end
        end
        return false
    end
    if d.level then
        local want = M.target_level(d.level)
        local fighters = M.teamer and M.teamer.fighters() or {}
        if #fighters == 0 then return top_level() >= want end
        for _, f in ipairs(fighters) do if (level_of(f.fp) or 0) < want then return false end end
        return true
    end
    return false
end

local function key(name)
    local k = World.key_of(name)
    if not k then error("no map called " .. tostring(name)) end
    return k
end

-- The person/thing with this script on that map: its index (1-based, the
-- map's object order) and data.
local function find_object(mapKey, script)
    for i, o in ipairs(World.map(mapKey).objs) do
        if o[9] == script then return i, o end
    end
    return nil
end

local SERIOUS = {shiny = true, whiteout = true, data = true, battle = true, stopped = true}

-- Walk up to someone and talk: A, then their script to its end (battles
-- fought). Where they stand now if they're on screen (people walk).
local function talk(mapKey, script, opts)
    local idx, o = find_object(mapKey, script)
    if not idx then return false, "no " .. script .. " on " .. World.map(mapKey).name end
    for attempt = 1, 4 do
        if opts.done and opts.done() then return true end
        local x, y = o[1], o[2]
        if State.where().map == mapKey then
            local lx, ly, shown = State.object_pos(idx)
            if lx and shown then x, y = lx, ly end
        end
        local ok, why = Walker.go_talk(mapKey, x, y, opts)
        if not ok then
            if opts.done and opts.done() then return true end
            return false, why
        end
        -- (they may have walked off while we came: talk only if still there)
        local lx, ly = State.object_pos(idx)
        if lx == x and ly == y or attempt == 4 then
            press("A")
            frames(20)
            if State.script_running() or State.in_battle() then
                local stop = Walker.interruptions(opts)
                if stop then return false, stop end
                return true
            end
        end
        frames(30)
    end
    return false, "couldn't talk to " .. script
end

-- Two tiles next to each other where wild ones appear - tall grass, or
-- the floor of a cave or tower (Sprout Tower) - nearest `near`.
-- Two tiles next to each other where wild ones appear - world.lua's shared
-- picker: nobody standing there, reachable, nearest `near` (else us / the
-- map's entrances).
local function pace_spot(mapKey, near)
    local w = State.where()
    local flag = State.flag_checker(World.data.flags)
    return World.pace_pair(mapKey, {map = w.map, x = w.x, y = w.y, face = State.facing()}, flag, near)
end

-- Pace on g until done() (or n paces). nil when done, or why it stopped.
local function pace(mapKey, g, o, done, n)
    -- (1.2's walking pattern: a loop round the edge of the grass patch)
    -- (a new loop each round in a big patch)
    local pacer = require("data.walk_loop").pacer(World, mapKey, g, State.flag_checker(World.data.flags))
    for p = 1, n or 5000 do
        if done() then return nil end
        local w = State.where()
        local t = pacer:next(w.map == mapKey and w.x or nil, w.map == mapKey and w.y or nil)
        local ok, why = Walker.go({map = mapKey, x = t[1], y = t[2], pacing = true,
            -- (on into the tile after without a stop: no turn on the spot at every corner)
            then_dir = pacer.peek and pacer.way(t, pacer:peek(t[1], t[2])) or nil}, o)
        if not ok and tostring(why):match("^no route") and not pacer.pairOnly then
            pacer:fallback()       -- (a loop tile out of reach: the two tiles)
            ok = true
        end
        if not ok then return why end
    end
    return "paced a long time without getting there"
end

-- Fight wild Pokemon on a map until the team's fighters (starter +
-- specialists, data/teamer.lua) are at `level` - each in turn put in front
-- and trained; without a team, the lead. Then the team's order again.
local function train(mapKey, level, near, opts, say)
    local g = pace_spot(mapKey, near)
    if not g then return false, "nowhere on " .. World.map(mapKey).name .. " for wild Pokemon" end
    local o = {}
    for k, v in pairs(opts) do o[k] = v end
    o.fight_wild = true
    local fighters = M.teamer and M.teamer.fighters() or {}
    -- (no team: the highest level, as is_done checks it. One fighter - the
    -- starter alone, before the specialists - goes through the loop below:
    -- put in front and trained by its own level, as is_done checks it; a
    -- catcher left in front was the "lead" here once - the map, 2026-11-14)
    if #fighters == 0 then
        say(string.format("Training on %s (%d,%d) until the lead is Lv %d (now %d).", World.map(mapKey).name, g[1], g[2], level, top_level()))
        local why = pace(mapKey, g, o, function() return top_level() >= level end)
        if why then return false, why end
        return true
    end
    o.trainee = true
    for _, f in ipairs(fighters) do
        local lv = level_of(f.fp)
        if lv and lv < level then
            say(string.format("Training %s (Lv %d) to Lv %d on %s - putting it in front.", M.names[f.species] or "#" .. f.species, lv, level, World.map(mapKey).name))
            M.teamer.front = f.fp       -- (a Center visit keeps it in front)
            o.trainee = f.fp
            local why = pace(mapKey, g, o, function()
                local now = level_of(f.fp)
                if now == nil or now >= level then return true end
                -- (in front - a Center trip may have put the team's order back)
                local first = M.collection.party()[1]
                if not first or M.pc.fingerprint(first) ~= f.fp then M.pc.order_party({f.fp}, {say = say}) end
                return false
            end)
            if why then M.teamer.front = nil; return false, why end
        end
    end
    -- The team's own order again.
    M.teamer.front = nil
    if M.teamer.current then
        local _, order = M.teamer.plan_moves(M.teamer.current, M.collection.party(), M.collection.current_box(), 0, false)
        if order[1] then M.pc.order_party({order[1]}, {say = say}) end
    end
    return true
end

-- Train the catcher (and the trapper). M.role_next() (play): the next trainee {fp, species,
-- level, target, why}, {center = why} for a Center visit (the new catcher
-- is named there), or nil when they're all where they should be.
M.role_next = nil
local function train_roles(mapKey, near, opts, say)
    if not M.role_next then return true end
    local g = pace_spot(mapKey, near)
    if not g then return false, "nowhere on " .. World.map(mapKey).name .. " for wild Pokemon" end
    local o = {}
    for k, v in pairs(opts) do o[k] = v end
    o.fight_wild = true
    o.trainee = true
    local trained, lastCenter = false, nil
    for _ = 1, 30 do
        local t = M.role_next()
        if not t then break end
        if t.center then
            -- (the same one again after a visit: the Center didn't change it - on)
            if t.center == lastCenter then say("(" .. t.center .. " - still, after a Center visit. Going on.)"); break end
            lastCenter = t.center
            say(t.center .. ".")
            local w = State.where()
            local c = Walker.nearest_center({map = w.map, x = w.x, y = w.y, face = State.facing()}, State.flag_checker(World.data.flags))
            if not c then return false, "no Pokemon Center to walk to" end
            local stop = Walker.heal_at(c, {}, o, say)
            if stop then return false, stop end
        else
            trained = true
            say(string.format("Training %s (Lv %d) to Lv %d on %s - %s.", M.names[t.species] or "#" .. t.species, t.level, t.target,
                World.map(mapKey).name, t.why or "the catcher"))
            if M.teamer then M.teamer.front = t.fp end
            o.trainee = type(t.fp) == "string" and t.fp or true     -- (who - as in train() above)
            local why = pace(mapKey, g, o, function()
                local n = M.role_next()
                if not n or n.center or n.fp ~= t.fp then return true end
                local first = M.collection and M.collection.party()[1]
                if first and M.pc and M.pc.fingerprint(first) ~= t.fp then M.pc.order_party({t.fp}, {say = say}) end
                return false
            end)
            if why then if M.teamer then M.teamer.front = nil end; return false, why end
        end
    end
    if M.teamer then
        M.teamer.front = nil
        if trained and M.teamer.current then
            local _, order = M.teamer.plan_moves(M.teamer.current, M.collection.party(), M.collection.current_box(), 0, false)
            if order[1] then M.pc.order_party({order[1]}, {say = say}) end
        end
    end
    return true
end

-- Catch one of these species on a map (wild, not shiny): pace there with
-- catching on for them. Only at the given times of day ({"NITE"}); at
-- another time: nothing now (an optional step is tried again next run).
local function catch_some(mapKey, a, opts, say, done)
    if a.times then
        local now, ok = State.time_of_day(), false
        for _, t in ipairs(a.times) do if t == now then ok = true end end
        if not ok then
            local WHEN = {MORN = "in the morning", DAY = "during the day", NITE = "at night"}
            local when = {}
            for _, t in ipairs(a.times) do when[#when + 1] = WHEN[t] or t end
            say(string.format("%s only come%s out %s here - catching one as soon as it's time.", table.concat(a.species, " and "),
                #a.species > 1 and "" or "s", table.concat(when, " and ")))
            M._notNow = true
            return true
        end
    end
    local want = {}
    for _, n in ipairs(a.species) do
        for id, nm in pairs(M.names) do if type(id) == "number" and nm:upper() == n:upper() then want[id] = true end end
    end
    local g = pace_spot(mapKey, a.near)
    if not g then return false, "nowhere on " .. World.map(mapKey).name .. " for wild Pokemon" end
    say(string.format("Looking for a %s on %s to catch.", table.concat(a.species, " or "), World.map(mapKey).name))
    local o = {}
    for k, v in pairs(opts) do o[k] = v end
    o.catch = true
    o.catch_species = want
    -- (a.shinyWay: caught as a shiny would be - the catcher's sleep move,
    -- then balls - not balls at full HP: the
    -- trapper's Gastly, whom the starter's Normal moves can't touch)
    if a.shinyWay then o.shinyRoutine = true end
    local function over()
        if done() then return true end
        if a.times then
            local now, ok = State.time_of_day(), false
            for _, t in ipairs(a.times) do if t == now then ok = true end end
            if not ok then return true end
        end
        return false
    end
    o.done = over
    -- (and one is enough: no more of them once one's caught, even in the
    -- middle of a walk - as the hunt does for its role catches)
    local onCaught = opts.on_caught
    o.on_caught = function(sp, lv, caught)
        -- (only the step's own species ends its list - another one the
        -- testing switch caught on the way (Walker.extra_catch) doesn't, and
        -- tells the overlay as a shiny would; review, 2026-11-14)
        if caught and want[sp] then o.catch_species = nil end
        if onCaught then onCaught(sp, lv, caught)
        elseif not want[sp] and opts.on_shiny then opts.on_shiny(sp, lv, caught) end
    end
    local why = pace(mapKey, g, o, over, a.paces or 400)
    if why and why ~= "paced a long time without getting there" then return false, why end
    return true
end

-- A Ruins of Alph puzzle (data/unown_puzzle.lua): stand under the stone
-- slab (x, y, facing up), A, solve it - the floor gives way, down into the
-- Inner Chamber ("There is a strange presence here...").
M.puzzle = nil      -- data/unown_puzzle.lua (tests set a stand-in)
local function unown_puzzle(mapKey, x, y, opts, say)
    local Puzzle = M.puzzle or require("data.unown_puzzle")
    if Puzzle.setup and not M.puzzle then Puzzle.setup(State, say) end
    local ok, why = Walker.go({map = mapKey, tiles = {{x, y, "Up"}}}, opts)
    if not ok then return false, why end
    local up = false
    for _ = 1, 3 do
        press("A")
        for _ = 1, 180 do
            if Puzzle.on_screen() then up = true; break end
            emu.frameadvance()
        end
        if up then break end
    end
    if not up then return false, "the puzzle didn't open" end
    frames(30)
    say("The stone puzzle: putting its 16 pieces in place.")
    local solved, why2 = Puzzle.solve(say)
    if not solved then
        Puzzle.quit()
        frames(60)
        return false, "the puzzle: " .. tostring(why2)
    end
    say("Solved the puzzle - the floor gives way.")
    -- (the fall, then the Inner Chamber's text)
    for _ = 1, 4 do
        frames(60)
        M.run_script({say = say})
    end
    return true
end

-- Heal at the nearest Pokemon Center (the walker's visit: the nurse, the
-- Mart, then the team's PC moves - data/teamer.lua). free: party slots to
-- leave empty (Elm's aide's egg needs one - the game says "party full").
local function heal(opts, say, free)
    local w = State.where()
    local c = Walker.nearest_center({map = w.map, x = w.x, y = w.y, face = State.facing()}, State.flag_checker(World.data.flags))
    if not c then return false, "no Pokemon Center to walk to" end
    if M.teamer then M.teamer.free = free end
    local o = {}
    for k, v in pairs(opts) do o[k] = v end
    o.done = nil
    local stop = Walker.heal_at(c, {}, o, say)
    if M.teamer then M.teamer.free = nil end
    if stop then return false, stop end
    if free and M.collection and #M.collection.party() > 6 - free then
        return false, string.format("still %d in the party - no room", #M.collection.party())
    end
    return true
end

-- A one-time gift soft-reset until it's shiny: a real save, the gift, its DVs, a real soft reset if not.
-- Set by play: M.soft_reset (the module), M.gift_opts() -> its options.
M.soft_reset, M.gift_opts = nil, nil
-- Section 3's routines, set by play (other modules'):
--   M.farfetchd(opts) -> ok, why: data/farfetchd.lua's run - herds Ilex
--     Forest's Farfetch'd back (opts: the walker's, plus map = the map's
--     NAME ("IlexForest", as farfetchd.run's World.key_of wants), mapKey =
--     its World key, mapName, say, done = the step's done check);
--   M.teach_hm(moveName, opts) -> ok, why: tms.lua's - teaches that HM to
--     the HM slave (opts: the walker's, plus say).
M.farfetchd, M.teach_hm = nil, nil
-- before_step(opts) -> nil, or why to stop: run before each story step that
-- isn't done yet (play: data/joey.lua's restock - balls). nil: nothing.
M.before_step = nil

-- The walker's options with the step's done check (stop once it's done -
-- on the way, a trainer who spotted us).
local function with_done(opts, step)
    if not (step and step.done ~= nil) then return opts end
    local o = {}
    for k, v in pairs(opts) do o[k] = v end
    o.done = function() return M.is_done(step) end
    return o
end

-- Whether it's one of these times of day now ({"NITE"}, {"MORN", "DAY"}),
-- and the time now.
local function time_ok(times)
    local now = State.time_of_day()
    for _, t in ipairs(times) do if t == now then return true, now end end
    return false, now
end

-- {strength = {map, {{x, y, dir}, ...}}} (docs/section5_draft.md piece B):
-- boulder pushes in order - for each, stand on x,y, and if a boulder is on
-- the tile ahead (live objects): Strength on first (A at it, "Want to use /
-- STRENGTH?" YES - wBikeFlags bit 0, cleared on every map load), then walk
-- into it: it moves one tile, the player stays. A push whose boulder isn't
-- there is skipped (pushed already). true, or false and why.
M.STRENGTH_FLAGS = 0xDBF5
local function strength(a, opts, say)
    local mapName, pushes = a.strength[1], a.strength[2]
    local mk = key(mapName)
    -- (the walks between pushes stay on the map - out and back in puts every
    -- boulder back: the Gold run's Ice Path B1F, 2026-12-13. The first walk
    -- in may come from anywhere)
    local stay = {}
    for k2, v2 in pairs(opts) do stay[k2] = v2 end
    stay.slack = 0
    for _, p in ipairs(pushes) do
        local x, y, dir = p[1], p[2], p[3]
        local v = World.DIRS[dir]
        local bk = (x + v.dx) .. "," .. (y + v.dy)
        local visits = 0
        ::resume_push::
        visits = visits + 1
        if visits > 4 then return false, "repeated interruptions at " .. bk end
        local w0 = State.where()
        local ok, why = Walker.go({map = mk, tiles = {{x, y, dir}}}, (w0 and w0.map == mk) and stay or opts)
        if not ok then return false, "to the boulder at " .. bk .. ": " .. tostring(why) end
        if State.people()[bk] then
            for try = 1, 3 do
                -- A wild encounter can start just after landing or turning.
                -- Let go() handle it at this stance. Restarting the whole
                -- sequence can strand us behind the rock we just moved.
                if State.settle() then goto resume_push end
                if (State.read8(M.STRENGTH_FLAGS) & 1) == 0 then
                    Walker.face(dir)
                    press("A")
                    local r = M.run_script({say = say})
                    if r == "battle" then return false, "a battle at the boulder" end
                end
                Walker.face(dir)
                for _ = 1, 20 do
                    if State.in_battle() then break end
                    joypad.set({[dir] = true}); emu.frameadvance()
                end
                for _ = 1, 60 do if not State.moving() then break end; emu.frameadvance() end
                frames(30)
                if State.in_battle() then goto resume_push end
                if not State.people()[bk] then break end
                if try == 3 then
                    -- (what was there: the Strength flag, where we stand and face,
                    -- the party's moves - the stock-take run, 2026-12-13: Ice Path
                    -- B1F's 8,9 boulder "didn't move" three times)
                    local w = State.where()
                    local mons = {}
                    for _, m in ipairs(M.collection and M.collection.party() or {}) do
                        mons[#mons + 1] = tostring(m.species) .. ":" .. table.concat(m.moves or {}, "/")
                    end
                    log(string.format("(strength) flags %d, at %s,%s facing %s, party %s", State.read8(M.STRENGTH_FLAGS),
                        tostring(w.x), tostring(w.y), tostring(State.facing()), table.concat(mons, " ")))
                    return false, "the boulder at " .. bk .. " didn't move"
                end
            end
            say(string.format("Pushed the boulder at %s %s.", bk, dir:lower()))
        end
    end
    return true
end

-- {read = {map, x, y, face}}: stand there facing that way and press A - a
-- bg_event the data doesn't list (the Hideout's camera switch and password
-- doors, docs/section7_draft.md piece C). The step's done flag tells.
local function read(a, opts, say)
    local mk = key(a.read[1])
    local x, y, face = a.read[2], a.read[3], a.read[4]
    local ok, why = Walker.go({map = mk, tiles = {{x, y, face}}}, opts)
    if not ok then return false, "to " .. a.read[1] .. " " .. x .. "," .. y .. ": " .. tostring(why) end
    Walker.face(face)
    frames(10)
    press("A")
    local r = M.run_script({say = say})
    if r == "battle" then return false, "battle" end
    return true
end

-- {ice = {map, {{dir, x, y}, ...}, {entryX, entryY}}}: an ice floor (Pryce's
-- gym, docs/section7_draft.md piece A) - each press slides till something
-- stops it; the list says where each must end. Picked up wherever the player
-- stands in it (after a trainer's battle, a heal): from the entry, or the
-- move after the one ending here. A trainer seeing us at a stop: the battle
-- through the walker, then on. true, or false and why.
local function ice(a, opts, say)
    local mk, moves, entry = key(a.ice[1]), a.ice[2], a.ice[3]
    local function here() local w = State.where(); return w.map, w.x, w.y end
    local m0, x0, y0 = here()
    if m0 ~= mk then
        local ok, why = Walker.go({map = mk, tiles = {{entry[1], entry[2]}}}, opts)
        if not ok then return false, "into " .. a.ice[1] .. ": " .. tostring(why) end
        m0, x0, y0 = here()
    end
    local start
    if x0 == entry[1] and y0 == entry[2] then start = 1 end
    for i, mv in ipairs(moves) do if mv[2] == x0 and mv[3] == y0 then start = i + 1 end end
    if not start then
        -- (elsewhere on the map - another floor part: walk to the entry first)
        local ok, why = Walker.go({map = mk, tiles = {{entry[1], entry[2]}}}, opts)
        if not ok then return false, string.format("at %d,%d, not on the planned slides, and no way to %d,%d: %s", x0, y0, entry[1], entry[2], tostring(why)) end
        start = 1
    end
    for i = start, #moves do
        local dir, tx, ty = moves[i][1], moves[i][2], moves[i][3]
        for _ = 1, 60 do if not State.moving() then break end; emu.frameadvance() end
        -- (held till the slide starts: a short tap facing another way only
        -- turns on the spot - after Roxanne's battle, facing Up, "Left" did
        -- nothing twice, 2026-12-06)
        for f = 1, 24 do
            joypad.set({[dir] = true}); emu.frameadvance()
            if f >= 3 and State.moving() then break end
        end
        local still = 0
        for _ = 1, 600 do
            emu.frameadvance()
            if State.in_battle() or State.script_running() then break end
            if not State.moving() then still = still + 1 else still = 0 end
            if still >= 8 then break end
        end
        if State.in_battle() or State.script_running() then
            local stop = Walker.interruptions and Walker.interruptions(opts)
            if stop then return false, stop end
        end
        local m1, x1, y1 = here()
        if m1 ~= mk or x1 ~= tx or y1 ~= ty then
            return false, string.format("slid %s to %d,%d, not %d,%d", dir, x1, y1, tx, ty)
        end
    end
    return true
end

-- {path = {map, {{x, y}, ...}}}: walked leg by leg in straight lines, a
-- step at a time - where the planner can't see the live layout (the
-- Underground switch room's doors, docs/section8_draft.md piece D2).
-- Battles on the way (trainers' sight) are fought through the walker, then
-- on from where we stand. Ends when the last tile is reached or the map
-- changes (a door at the end). true, or false and why.
local function path(a, opts, say)
    local mk, legs = key(a.path[1]), a.path[2]
    for _, wp in ipairs(legs) do
        local stuck = 0
        while true do
            local w = State.where()
            if w.map ~= mk then return true end
            if w.x == wp[1] and w.y == wp[2] then break end
            local dir
            if w.x ~= wp[1] and w.y ~= wp[2] then return false, string.format("off the path at %d,%d (next %d,%d)", w.x, w.y, wp[1], wp[2]) end
            if w.x < wp[1] then dir = "Right" elseif w.x > wp[1] then dir = "Left"
            elseif w.y < wp[2] then dir = "Down" else dir = "Up" end
            for _ = 1, 60 do if not State.moving() then break end; emu.frameadvance() end
            for _ = 1, 16 do joypad.set({[dir] = true}); emu.frameadvance() end
            for _ = 1, 30 do if not State.moving() then break end; emu.frameadvance() end
            if State.in_battle() or State.script_running() then
                local stop = Walker.interruptions and Walker.interruptions(opts)
                if stop then return false, stop end
            end
            local w2 = State.where()
            if w2.map == w.map and w2.x == w.x and w2.y == w.y then
                stuck = stuck + 1
                if stuck >= 6 then return false, string.format("blocked going %s at %d,%d", dir, w.x, w.y) end
            else
                stuck = 0
            end
        end
    end
    return true
end

local function act(a, opts, say, step)
    if a.path then
        return path(a, opts, say)
    elseif a.read then
        return read(a, opts, say)
    elseif a.ice then
        return ice(a, opts, say)
    elseif a.strength then
        return strength(a, opts, say)
    elseif a.farfetchd then
        if not M.farfetchd then return false, "no Farfetch'd herding routine (story.farfetchd isn't set)" end
        local o = {}
        for k, v in pairs(with_done(opts, step)) do o[k] = v end
        -- (the name, not the key: farfetchd.run does World.key_of(opts.map),
        -- which only knows names - the key "3:52" failed every run; review,
        -- 2026-11-15)
        o.map, o.mapKey, o.mapName, o.say = a.farfetchd, key(a.farfetchd), a.farfetchd, say
        local ok, why = M.farfetchd(o)
        if ok then return true end
        return false, why or "the Farfetch'd herding didn't get there"
    elseif a.teachHm then
        if not M.teach_hm then return false, "no routine to teach " .. tostring(a.teachHm) .. " (story.teach_hm isn't set)" end
        local o = {}
        for k, v in pairs(opts) do o[k] = v end
        o.say = say
        local ok, why = M.teach_hm(a.teachHm, o)
        if ok then return true end
        return false, why or ("couldn't teach " .. tostring(a.teachHm))
    elseif a.teachTm then
        -- (a field TM - Rock Smash, section 4 - to whoever can learn it:
        -- data/tms.lua teach_field_tm, set by play as M.teach_tm)
        if not M.teach_tm then return false, "no routine to teach " .. tostring(a.teachTm) .. " (story.teach_tm isn't set)" end
        local o = {}
        for k, v in pairs(opts) do o[k] = v end
        o.say = say
        local ok, why = M.teach_tm(a.teachTm, o)
        if ok then return true end
        return false, why or ("couldn't teach " .. tostring(a.teachTm))
    elseif a.gift then
        local SR = M.soft_reset
        local spec = SR and SR.GIFTS[a.gift]
        if not spec then return false, "no soft-reset routine for " .. tostring(a.gift) end
        local o = M.gift_opts and M.gift_opts(a.gift) or {}
        o.say = o.say or say
        o.walk = o.walk or opts
        o.should_stop = o.should_stop or opts.should_stop
        local ok, info = SR.gift_until_shiny(spec, o)
        if ok then return true end
        if info == "stopped" then return false, "stopped" end
        -- (a shiny gift in the party that won't save: stop and pause - play
        -- says it's all yours, save it by hand; review, 2026-11-15)
        if tostring(info):match("^SHINY") then say("(" .. tostring(info) .. ")"); return false, "shiny" end
        return false, "gift: " .. tostring(info)
    elseif a.static then
        -- (a one-time wild battle - the Sudowoodo: soft-reset at it till a
        -- shiny, caught - data/soft_reset.lua static_until_shiny)
        local SR = M.soft_reset
        local spec = SR and SR.STATICS and SR.STATICS[a.static]
        if not spec then return false, "no soft-reset routine for the static " .. tostring(a.static) end
        local o = M.gift_opts and M.gift_opts(a.static) or {}
        o.say = o.say or say
        o.walk = o.walk or opts
        o.should_stop = o.should_stop or opts.should_stop
        local ok, info = SR.static_until_shiny(spec, o)
        if ok then return true end
        if info == "stopped" then return false, "stopped" end
        if tostring(info):match("^SHINY") then say("(" .. tostring(info) .. ")"); return false, "shiny" end
        return false, "static: " .. tostring(info)
    elseif a.shop then
        -- ({shop = {town, extra stock}} - play's M.shop. A shop that doesn't
        -- work out is no failure: the fights go on with what's in the bag.)
        if not M.shop then return false, "no shopping routine (story.shop isn't set)" end
        local o = {}
        for k, v in pairs(opts) do o[k] = v end
        o.say = say
        local okS, ok, why = pcall(M.shop, a.shop[1], a.shop[2], o)
        if not okS then say("(Shopping went wrong: " .. tostring(ok) .. " - going on.)")
        elseif not ok then say("(Couldn't shop: " .. tostring(why) .. " - going on.)") end
        return true
    elseif a.itemHeal then
        -- (between the Elite Four's rooms: Revives, potions and cures from
        -- the Pack - play's M.item_heal, data/bag.lua heal_party. Nothing
        -- left to use is no failure: the next fight goes on as it is.)
        if not M.item_heal then return false, "no routine to heal from the Pack (story.item_heal isn't set)" end
        local okH, n = pcall(M.item_heal, {say = say})
        if not okH then say("(Healing from the Pack went wrong: " .. tostring(n) .. " - going on.)") end
        return true
    elseif a.credits then
        -- (after Lance: the cutscene, the Hall of Fame (it saves the game),
        -- the credits - A at "THE END" - then the game resets to the title:
        -- CONTINUE back in through soft_reset.ensure_game. Done once the
        -- player stands on a map again outside the League, no script -
        -- docs/section9_draft.md piece F)
        local SR = M.soft_reset
        if not (SR and SR.ensure_game) then return false, "no title-screen routine (story.soft_reset isn't set)" end
        say("Lance is beaten - pressing through the Hall of Fame and the credits.")
        local hof, lance = key("HallOfFame"), key("LancesRoom")
        for i = 1, 900 do
            if opts.should_stop and opts.should_stop() then return false, "stopped" end
            if flag_on("EVENT_BEAT_ELITE_FOUR") then
                local w = State.where()
                if w and w.map and w.map ~= hof and w.map ~= lance and not State.script_running()
                    and not State.in_battle() and SR.ensure_game({say = say}) then
                    say("Back in the game after the credits.")
                    return true
                end
            end
            press("A")
            frames(60)
            -- (a line now and then: the guard counts a quiet log as a stall)
            if i % 30 == 0 then say(string.format("(Still pressing through the Hall of Fame / credits - %d s.)", i)) end
        end
        return false, "the credits didn't end back in the game (15 minutes)"
    elseif a.red then
        -- (Red, Mt. Silver's top: his battle, then his script's own end - the
        -- fade, his leaving (disappear sets EVENT_RED_IN_MT_SILVER), the
        -- credits, the reset. Won: the record, then A through the credits
        -- and CONTINUE. Lost: a whiteout like any leader's.)
        local SR = M.soft_reset
        if not (SR and SR.through_credits) then return false, "no title-screen routine (story.soft_reset isn't set)" end
        M.script_until = "EVENT_RED_IN_MT_SILVER"
        local okT, ok, why = pcall(talk, key("SilverCaveRoom3"), "Red", with_done(opts, step))
        M.script_until = nil
        if not okT then error(ok, 0) end
        if not flag_on("EVENT_RED_IN_MT_SILVER") then return false, why or "Red is still there" end
        say("RED IS BEATEN - the last fight of the game. Pressing through the credits.")
        local room3 = key("SilverCaveRoom3")
        local okC, whyC = SR.through_credits({say = say, should_stop = opts.should_stop, back_in_game = function()
            local w = State.where()
            return w and w.map and w.map ~= room3 and not State.script_running() and not State.in_battle()
        end})
        -- (written now: back in the game, the play time is the save's -
        -- see remember_red; credits that didn't finish still write it)
        remember_red()
        if okC then say("Back in the game after Red's credits.") end
        return okC, whyC
    elseif a.heal then
        return heal(opts, say, nil)
    elseif a.room then
        -- (a.room free slots: nothing to do with room already)
        if M.collection and #M.collection.party() <= 6 - a.room then return true end
        say(string.format("Making room in the party (%d free slot%s) at a Pokemon Center.", a.room, a.room == 1 and "" or "s"))
        return heal(opts, say, a.room)
    elseif a.scene then
        -- (onto a scene trigger's tile on purpose - a gated one, open for
        -- this walk only: the Azalea rival)
        local k = a.scene[1] .. ":" .. a.scene[2] .. "," .. a.scene[3]
        M.sceneOn[k] = true
        local o = opts
        local untilFlag = a.scene[4]       -- (done once this flag is set - Lance beaten)
        if (step and step.done ~= nil) or untilFlag then
            o = {}
            for kk, v in pairs(opts) do o[kk] = v end
            o.done = function()
                if untilFlag and flag_on(untilFlag) then return true end
                return step ~= nil and step.done ~= nil and M.is_done(step)
            end
        end
        if untilFlag and flag_on(untilFlag) then M.sceneOn[k] = nil; return true end
        M.script_until = untilFlag
        local okG, ok, why = pcall(Walker.go, {map = key(a.scene[1]), x = a.scene[2], y = a.scene[3]}, o)
        M.script_until = nil
        M.sceneOn[k] = nil
        if not okG then error(ok, 0) end
        if untilFlag and flag_on(untilFlag) then return true end
        return ok, why
    elseif a.puzzle then
        return unown_puzzle(key(a.puzzle[1]), a.puzzle[2], a.puzzle[3], opts, say)
    elseif a.roles then
        return train_roles(key(a.roles.map), a.roles.near, opts, say)
    elseif a.catch then
        return catch_some(key(a.catch.map), a.catch, opts, say, function() return M.is_done(step) end)
    elseif a.smash then
        -- (Rock Smash on the rock faced now - data/field_hunt.lua's own
        -- try; the planner keeps a smashable rock as a wall, so the way on
        -- is a path action after this. Gold/Silver's Burned Tower 1F: the
        -- rocks at 4,3 and 16,13 are the only ways to the hole down to the
        -- beasts - the Gold run, 2026-12-13: "no way there")
        local okF, FH = pcall(require, "data.field_hunt")
        if not okF or not FH.rocksmash_try then return false, "no Rock Smash routine" end
        if type(a.smash) == "string" and Walker.face then Walker.face(a.smash) end
        for _ = 1, 4 do
            local r, why = FH.rocksmash_try({})
            if r == "no rocksmash" then return false, "nobody in the party knows Rock Smash" end
            if r == "encounter" then
                local stop = Walker.interruptions and Walker.interruptions(opts)
                if stop then return false, stop end
            elseif r == "no rock" then
                return true
            elseif why == nil then
                return true
            end
        end
        return false, "the rock didn't break"
    elseif a.go then
        -- (done on the way - Violet's fly point as we walk in: stop there)
        local o = opts
        if step and step.done ~= nil then
            o = {}
            for k, v in pairs(opts) do o[k] = v end
            o.done = function() return M.is_done(step) end
        end
        return Walker.go({map = key(a.go[1]), x = a.go[2], y = a.go[3], face = a.go[4]}, o)
    elseif a.talk then
        -- (only at these times of day: Route 34's Officer Keith fights at
        -- night only - by day he just talks and sets nothing. At another
        -- time: not now - the step's other actions too; an optional step
        -- is tried again next run)
        if a.talk.times then
            local ok, now = time_ok(a.talk.times)
            if not ok then return false, string.format("only at %s - it's %s now", table.concat(a.talk.times, "/"), tostring(now)) end
        end
        -- (done on the way - a trainer who spotted us, beaten: stop walking)
        return talk(key(a.talk[1]), a.talk[2], with_done(opts, step))
    elseif a.train then
        local lv = M.target_level(a.train.level)
        if a.train.level == "next" then
            local f, _, top = M.next_big_fight()
            if f then say(string.format("Training target: Lv %d - the next big fight is %s (top Pokemon Lv %d) +%d.", lv, f.name, top, M.MARGIN)) end
        end
        return train(key(a.train.map), lv, a.train.near, opts, say)
    elseif a.wait then
        frames(a.wait)
        return true
    end
    return false, "a step with nothing to do"
end

-- Play the steps in order, skipping the done ones. opts: the walker's
-- (say, flags...). Returns true when all are done, or false and why.
-- Where an action walks to, for the walks planned ahead - nil: not known
-- beforehand (a gift's ball, a boulder).
local function goal_of(a, from)
    if a.go then return {map = key(a.go[1]), x = a.go[2], y = a.go[3]} end
    if a.talk then
        local mk = key(a.talk[1])
        local _, o = find_object(mk, a.talk[2])
        return o and {map = mk, tiles = World.talk_spots(mk, o[1], o[2])}
    end
    if a.puzzle then return {map = key(a.puzzle[1]), tiles = {{a.puzzle[2], a.puzzle[3], "Up"}}} end
    local wild = a.train or a.roles or a.catch
    if type(wild) == "table" and wild.map and World.pace_pair then
        local mk = key(wild.map)
        local g = World.pace_pair(mk, from, State.flag_checker(World.data.flags), wild.near)
        return g and {map = mk, x = g[1], y = g[2]}
    end
end
-- The walks of the story, planned in the background (data/warmup.lua)
-- while the one before them or its talk goes on: from here to this
-- action's place, from there to the next two actions', and to the Center
-- nearest each. Again whenever the story moves on (a flag set - an item
-- picked up, a trainer beaten): the way is asked for anew then.
M.AHEAD = 2
local AHEAD_JOB = "story: the walks ahead"
local function plan_ahead(steps, i, n, opts)
    local ok, Warmup = pcall(require, "data.warmup")
    if not (ok and type(Warmup) == "table" and Warmup.register and Walker.warm_walk and World.route_stamp) then return end
    local list = {}
    for k = i, #steps do
        local s = steps[k]
        if k == i or not (s.testOnly and opts.shinyOnly) then
            for j, a in ipairs(s.actions) do
                if k > i or j >= n then list[#list + 1] = {a = a, step = s, now = k == i} end
            end
        end
        if #list > 12 then break end
    end
    -- (each state of the story once: a soft reset goes through the same two
    -- every time, and even walks known already took most of a frame)
    local planned, current = {}, nil
    local function key_now()
        local w = State.where()
        if not (w and w.map and World.data.maps[w.map]) then return end
        local stamp = World.route_stamp()
        return stamp and stamp .. "|" .. i .. "|" .. n
    end
    Warmup.register(AHEAD_JOB, function()
        current = key_now()
        local w = State.where()
        local from, walks = {map = w.map, x = w.x, y = w.y, face = State.facing()}, 0
        for _, e in ipairs(list) do
            if walks > M.AHEAD then break end
            local okG, goal
            if e.now or not M.is_done(e.step) then okG, goal = pcall(goal_of, e.a, from) end
            if okG and goal then
                walks = walks + 1
                local path = Walker.warm_walk(from, goal, opts)
                local last = path and path[#path]
                if last then from = {map = last.map, x = last.x, y = last.y, face = last.dir} end
                if Walker.warm_errands then Walker.warm_errands(from, opts) end
            end
        end
        if current then planned[current] = true end
    end, function(catching)
        if catching then return end
        local now = key_now()
        if now and not planned[now] then return now end
    end, true)
end

local run_steps
function M.run(steps, opts)
    local out = table.pack(pcall(run_steps, steps, opts))
    local Warmup = package.loaded["data.warmup"]
    if type(Warmup) == "table" and Warmup.unregister then Warmup.unregister(AHEAD_JOB) end
    if not out[1] then error(out[2], 0) end
    return table.unpack(out, 2, out.n)
end
run_steps = function(steps, opts)
    local say = opts.say or log
    opts.script = function() return M.run_script({say = say}) end
    -- (only story progress counts as "past it": an event flag or a map's
    -- scene - not "knows a move" or "has balls", which can come early: the
    -- Gold evolve test, 2026-12-14, taught Whirlpool the moment HM06 came, so
    -- "Teach Whirlpool" read done and the switch room's walk to the
    -- Warehouse (no done of its own) was skipped - "no way there")
    local function progress(d)
        return type(d) == "string" or (type(d) == "table" and (d.scene ~= nil or d.flypoint ~= nil))
    end
    local function later_done(i)
        for k = i + 1, #steps do
            local d = steps[k].done
            if d ~= nil and progress(d) and M.is_done(steps[k]) then return true end
        end
        return false
    end
    for i, step in ipairs(steps) do
        if opts.should_stop and opts.should_stop() then return false, "stopped" end
        if step.testOnly and opts.shinyOnly then
            -- (catching a regular Pokemon: only when testing, never on the stream)
        elseif not M.is_done(step) and not (step.done == nil and later_done(i)) then
            -- (balls first, if they're low and the money's there - M.before_step,
            -- set by play: Joey.restock)
            if M.before_step then
                local okB, stopB = pcall(M.before_step, opts)
                if not okB then say("(Stocking up before the step went wrong: " .. tostring(stopB) .. ")")
                elseif stopB and SERIOUS[stopB] then return false, stopB end
            end
            say(string.format("Story %d/%d: %s.", i, #steps, step.name))
            M._notNow = nil
            M.bonus = 0
            local limit, try = 3, 0
            while try < limit do
                try = try + 1
                local failed = nil
                for n, a in ipairs(step.actions) do
                    -- (a.skipIf: a flag that makes this action needless - an
                    -- Elite Four member beaten; a.skipIn: maps it can't be
                    -- done from - training from inside the walled-in E4
                    -- rooms, 2026-12-06)
                    local skip = a.skipIf and flag_on(a.skipIf)
                    if not skip and a.skipIn then
                        local w = State.where()
                        local here = w and w.map and World.data.maps[w.map] and World.data.maps[w.map].name
                        for _, nm in ipairs(a.skipIn) do if nm == here then skip = true end end
                    end
                    if not skip then
                        pcall(plan_ahead, steps, i, n, opts)
                        local ok, why = act(a, opts, say, step)
                        if not ok then failed = why; break end
                    end
                end
                if failed == nil and (M.is_done(step) or step.done == nil) then break end
                -- (an optional one lost - a Route 32 trainer: not now either,
                -- the Center healed us; tried again next run - review, 2026-11-14)
                if step.optional and (not (failed and SERIOUS[failed]) or failed == "whiteout") then
                    -- (one that can wait: not now - it's tried again next run)
                    if M._notNow and not failed then
                        say("(Not done yet: " .. step.name .. " - not its time of day; tried again next run.)")
                    else
                        say("Not done yet: " .. step.name .. (failed and (" (" .. tostring(failed) .. ")") or "") .. " - going on, it's tried again next run.")
                    end
                    break
                end
                if failed and failed ~= "whiteout" and SERIOUS[failed] then return false, failed end
                if failed == "whiteout" then
                    -- (a lost fight - a gym leader, the rival: the step's
                    -- training goes M.WHITEOUT_LEVELS higher each time, then
                    -- the fight again; up to M.WHITEOUT_TRIES whiteouts. A
                    -- step with no training of its own - a Rocket in the
                    -- well - trains first, on the map of the last training
                    -- step before it, its fighters 2 levels over the lowest
                    -- of them each time; with none before it, just again.
                    -- Review, 2026-11-14: it fought the same fight 5 times
                    -- at the same levels, the money halved each time.)
                    local trains, prev = false, nil
                    for _, a in ipairs(step.actions) do if a.train then trains = true end end
                    if not trains then
                        for k = i - 1, 1, -1 do
                            for _, a in ipairs(steps[k].actions or {}) do if a.train and not prev then prev = a.train end end
                            if prev then break end
                        end
                    end
                    if trains then
                        limit = math.max(limit, M.WHITEOUT_TRIES)
                        M.bonus = (M.bonus or 0) + M.WHITEOUT_LEVELS
                        local _, target = M.next_big_fight()
                        say(string.format("Whited out - back at a Pokemon Center. %d more levels for it%s, then that step again.",
                            M.WHITEOUT_LEVELS, target and string.format(" (training to Lv %d)", target) or ""))
                    elseif prev then
                        limit = math.max(limit, M.WHITEOUT_TRIES)
                        local lv = lowest_fighter_level() + M.WHITEOUT_LEVELS
                        say(string.format("Whited out - back at a Pokemon Center. Training to Lv %d on %s first, then that step again.",
                            lv, tostring(prev.map)))
                        local okT, whyT = train(key(prev.map), lv, prev.near, opts, say)
                        if not okT and SERIOUS[whyT] then M.bonus = 0; return false, whyT end
                    else
                        say("Whited out - back at a Pokemon Center. Trying that step again.")
                    end
                elseif failed then
                    say("(That didn't work: " .. tostring(failed) .. " - trying again.)")
                else
                    say("(Did all of it, but the game doesn't have it as done yet - again.)")
                end
                if try >= limit then M.bonus = 0; return false, "step " .. i .. " (" .. step.name .. ") didn't get done" end
            end
            M.bonus = 0
            if step.done ~= nil and M.is_done(step) then say("Done: " .. step.name .. ".") end
        end
    end
    return true
end

-- Talk to someone by map name and script (data/joey.lua: Joey on Route 30).
function M.talk_to(mapName, script, opts)
    return talk(key(mapName), script, opts)
end

-- Walk up to someone and face them - no A.
function M.walk_up_to(mapName, script, opts)
    local mapKey = key(mapName)
    local idx, o = find_object(mapKey, script)
    if not idx then return false, "no " .. script .. " on " .. World.map(mapKey).name end
    local x, y = o[1], o[2]
    if State.where().map == mapKey then
        local lx, ly, shown = State.object_pos(idx)
        if lx and shown then x, y = lx, ly end
    end
    return Walker.go_talk(mapKey, x, y, opts)
end


-- Its ROM hooks only while it's in use (the "Story" hook group - data/memory.lua;
-- the speed check, 2026-11-11: always-on hooks slowed BizHawk's core ~10x).
-- Wrapped here, before anything keeps its own copy of these.
for _, name in ipairs({"run_script"}) do
    local f = M[name]
    M[name] = function(...)
        local mem = M._mem
        if mem and mem.WithHookGroup then return mem.WithHookGroup("Story", f, ...) end
        return f(...)
    end
end

return M
