-- contest.lua (lives in modules/data/)
-- The Bug-Catching Contest in National Park: a trip on each contest day for
-- a shiny Scyther and a shiny Pinsir - the only place either lives (5% each,
-- Lv 13-14: data/wild/bug_contest_mons.asm). The section 3 plan's piece M (docs/section3_draft.md).
--
-- How the game runs it (pret/pokecrystal, checked 2026-11-15):
--   * the officer in Route 35's gate (2,1) and the one in Route 36's gate
--     (0,3) both run it (Route35/36OfficerScriptContest): VAR_WEEKDAY Tue,
--     Thu or Sat, any hour, once a day - ENGINE_DAILY_BUG_CONTEST (wDailyFlags1
--     DC1E bit 1) is set as the results end. "Would you like to give it a
--     try?" YES; with more than one Pokemon "You'll have to use X, the first
--     #MON ... Is that OK with you?" YES. Only the first one goes in
--     (ContestDropOffMons sets wPartyCount to 1): not an egg, not fainted, and
--     with 6 in the party the PC box needs room. 20 Park Balls
--     (wParkBallsRemaining DC79), 20 minutes on the real-time clock - battles
--     count too (wBugContestMinsRemaining D46C), the timer flag
--     ENGINE_BUG_CONTEST_TIMER (wStatusFlags2 D84D bit 2) on throughout.
--   * NationalParkBugContest (3:16): any time of day, 20% a grass step (40%
--     in super tall grass). The battle menu is ContestBattleMenu (FIGHT /
--     PKMN / PARKBALL×nn / RUN): PARKBALL throws one at once - there is no
--     Pack - and RUN always works (TryToRunAwayFromBattle).
--   * a catch goes into wContestMon (DF9C, a party struct: the wild one's DVs
--     copied - GeneratePartyMonStats). A second catch: "You already caught a
--     X." and the STOCK / THIS screen, "Switch #MON?" - YES takes the new one,
--     NO keeps the stock (the new one is let go).
--   * it ends when time's up ("BEEEP! Time's up!"), with the last Park Ball
--     ("The Contest is over!"), or walking out through a gate: "Do you want to
--     finish now?" YES. Then Route 36's gate: the judging, a prize (Sun Stone,
--     Everstone, Gold Berry, else a Berry), the party back, the caught one
--     given (to the party or the PC box; "Give a nickname" NO).
--
-- Who goes in: the catcher, put in front first (M.lead / M.order_party, set by play). Only the
-- first Pokemon enters and nothing can be switched in, so it does the catch
-- alone: Sleep Powder (75%, the best sleep move on the team) and its weak
-- hits (data/moveset.lua's catcher locks) to weaken without knocking it out -
-- what it does in every hunt. The starter would knock a Scyther out; the
-- trapper's Mean Look isn't needed (neither of them runs away).
--
-- Inside the park the walking is done here, not by data/walker.lua: the
-- walker's battle handling waits for LoadBattleMenu, which the contest never
-- runs, and would throw from the Pack. Each encounter: a needed shiny ->
-- data/fighter.lua catches it (opts.contest: Park Balls from the contest
-- menu); anything else -> RUN. Quit once one is caught (YES to "finish now?"
-- in the nearest gate), or when the balls or the time run out. Any trouble:
-- leave the contest cleanly - out through a gate, or standing still till the
-- time is up (no steps, no encounters) - and go back to the hunt.
--
-- Contests back to back. The day's contest only
-- counts as done once its results end (ENGINE_DAILY_BUG_CONTEST is set
-- there, and when a contest is quit), and the game can't be saved during
-- one (the START menu has QUIT where SAVE is). So, the way the gifts are
-- reset (data/soft_reset.lua): a real save at the officer, a round, and when
-- the game ends it with nothing caught, the game's own reset - back at the
-- officer, the contest open again. Round after round for M.RESET_HOURS of
-- the day (6 hours: about 15 rounds), then back to the hunt; still never a
-- gym's blocker. A round with a catch is played to its end - the judging,
-- the Pokemon given - and saved at once, so no later reset can take it. No
-- savestates, nothing written to RAM.
-- Only button presses and RAM reads.

local M = {}

local Screen = require("data.screen")
local State, World, Walker, Fighter, ButtonWait, Mem
local log = print

local function rom(bank, addr) return bank == 0 and addr or bank * 0x4000 + (addr - 0x4000) end
-- (pokecrystal11.sym)
M.GROUP = "Contest"                      -- the hook group: on only during a trip
local CONTEST_MENU = rom(0x09, 0x4F13)   -- ContestBattleMenu
M.ADDR = {
    day = 0xD4CB,               -- wCurDay: the weekday is it mod 7 (GetWeekday)
    dailyFlags1 = 0xDC1E,       -- bit 1: ENGINE_DAILY_BUG_CONTEST
    statusFlags2 = 0xD84D,      -- bit 2: ENGINE_BUG_CONTEST_TIMER
    minsLeft = 0xD46C,          -- wBugContestMinsRemaining
    parkBalls = 0xDC79,         -- wParkBallsRemaining
    contestMon = 0xDF9C,        -- wContestMon: species; DVs at +21/+22; level DFBB (+31)
    enemySpecies = 0xD206, enemyDVs = 0xD20C, enemyLevel = 0xD213,
    menuY = 0xCFA9, menuX = 0xCFAA,
}
local A = M.ADDR
M.DAILY_BIT, M.TIMER_BIT = 1, 2
M.CONTEST_DAYS = {[2] = "Tuesday", [4] = "Thursday", [6] = "Saturday"}
M.DAY_NAMES = {[0] = "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"}
M.MAP = "3:16"                  -- NationalParkBugContest
-- The officers, where to talk to them from and where a walk out of the park
-- lands. Route 35's officer (2,1): from 3,1 or 2,2 - his script then walks
-- us RIGHT, UP, UP into the park (just UP when we face LEFT), so not from
-- 1,1 behind him. Route 36's (0,3): from 0,4 (the carpet: only Left warps)
-- or 0,2 - 1,3 is the counter. Out of the park: the bottom carpet (10,47 /
-- 11,47, Down) lands on Route 35's 3,1, the east one (33,18 / 33,19, Right)
-- on Route 36's 0,4 (world.lua's moves, 2026-11-15).
M.GATES = {
    {key = "10:15", name = "Route 35's gate", spots = {{3, 1, "Left"}, {2, 2, "Up"}}, exit = {3, 1}},
    {key = "10:17", name = "Route 36's gate", spots = {{0, 4, "Up"}, {0, 2, "Down"}}, exit = {0, 4}},
}
-- The contest-only ones (Scyther's line: Scizor is a trade evolution, but
-- a shiny one would count).
M.TARGETS = {[123] = {[123] = true, [212] = true}, [127] = {[127] = true}}
M.MAX_TRIES = 2                 -- trips a day that didn't get to the end (then not again till tomorrow)
M.LEAD_HP = 0.5                 -- the one going in, at least this share of its HP (else a Center first, M.heal)
M.CONTEST_FRAMES = 24 * 3600    -- the contest's 20 minutes and a margin, at 1x: then leave whatever the clock says
M.MAX_PLANS = 12                -- plans per walk inside the park
M.CACHE_FRAMES = 3600           -- M.targets() kept this long (it reads every box and plan)
M.JITTER = 64                   -- after each battle: 1-64 random frames standing (walker.lua's M.JITTER)
-- Contests back to back by a save and the game's own reset (the header):
M.RESET_HOURS = 6               -- hours of a contest day spent on rounds; 0: one plain contest a day, no reset
M.ROUND_FRAMES = 23 * 3600      -- one round by round numbers: the 20 minutes, the talk, the reset
M.HOUR_FRAMES = 3600 * 60       -- an hour at 1x
M.KEEP_SAVE_TRIES = 3           -- tries to save right after a catch

-- Set by play (all optional):
M.soft = nil        -- data/soft_reset.lua: save_game(opts), soft_reset(opts) - without it, one plain contest a day
M.needed = nil      -- needed(species) -> true: a shiny of it is still wanted (Goals.shiny_needed)
M.owned = nil       -- owned() -> {{species, shiny}, ...} (Collection.all)
M.all_shiny = false -- the testing switch (Collection.ALL_SHINY): a regular Scyther/Pinsir is caught too
M.open = nil        -- open() -> true once the contest is in reach (default: EVENT_GOT_HM01_CUT)
M.lead = nil        -- lead() -> the fingerprint of the one to go in with (the catcher)
M.order_party = nil -- order_party(fp) -> true: put it in front (PC.order_party)
M.heal = nil        -- heal() -> heal the party at a Center (the lead too low to go in)
M.on_encounter = nil    -- (species, level, atk, def, spe, spc DVs, shiny) - the stream overlay
M.on_catch_result = nil -- ({species, level, shiny, outcome, balls}) - Discord, as walker's
M.should_stop = nil     -- the launcher's Stop
M.on_shiny = nil        -- (species, level, caught) after a trip with a catch (walkOpts.on_shiny: the overlay)
M.trip_opts = nil       -- the opts M.side_trip gives M.trip ({say, walk, should_stop})

M.tries = {}        -- [wCurDay] = trips started that day
-- (the reset rounds of ONE day - wCurDay comes round again after 140 days,
-- so it's started afresh whenever the day differs. In memory only: after a
-- restart of the bot the day's hours start again.)
M.spent = {day = nil, frames = 0, rounds = 0}
M.last = nil        -- the last trip: {result, why, encounters, caught, rounds}
local H = {}        -- the hook's frame
local cache = nil
-- (review, 2026-11-15: inside the park the party is the one Pokemon -
-- ContestDropOffMons sets wPartyCount to 1 - so what's owned and needed is
-- worked out once before the officer and kept for the whole trip:
-- {owned = {...}, needed = {[species] = bool}})
local snap = nil
-- (what the park has - data/wild/bug_contest_mons.asm: Caterpie, Metapod,
-- Butterfree, Weedle, Kakuna, Beedrill, Venonat, Paras, Scyther, Pinsir)
M.CONTEST_SPECIES = {10, 11, 12, 13, 14, 15, 48, 46, 123, 127}

function M.setup(state, world, walker, fighter, buttonWait, mem, logger)
    State, World, Walker, Fighter, ButtonWait, Mem = state, world, walker, fighter, buttonWait, mem
    log = logger or print
    if mem then
        mem.RegisterROMHook(CONTEST_MENU, function() H.menu = emu.framecount() end, "Contest battleMenu", nil, M.GROUP)
    end
end

local function r(a) return State.read8(a) end
local function frames(n) for _ = 1, n do emu.frameadvance() end end
local function press(btn, hold)
    for _ = 1, hold or 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end
local function real_script()
    if State.real_script then return State.real_script() end
    return State.script_running()
end
local function is_shiny(a, b)
    return (a & 15) == 10 and (b >> 4) == 10 and (b & 15) == 10 and ((a >> 4) & 2) == 2
end
local function name_of(sp)
    if Fighter and Fighter.species_name then return Fighter.species_name(sp) end
    return "#" .. tostring(sp)
end

-- ------------------------------------------------------------ the checks

function M.weekday() return r(A.day) % 7 end
function M.done_today() return (r(A.dailyFlags1) >> M.DAILY_BIT) & 1 == 1 end
-- The contest timer flag set: a contest under way (a restart inside the
-- park: play/hunt call M.trip first - review, 2026-11-15).
function M.running()
    if not State then return false end
    return (r(A.statusFlags2) >> M.TIMER_BIT) & 1 == 1
end
function M.balls_left() return r(A.parkBalls) end

-- Contests back to back: on with hours set and the reset module given.
function M.resets_on()
    return (M.RESET_HOURS or 0) > 0 and M.soft ~= nil and M.soft.save_game ~= nil and M.soft.soft_reset ~= nil
end
-- Today's reset rounds so far: {day, frames, rounds}.
local function spent_today()
    local d = r(A.day)
    if M.spent.day ~= d then M.spent = {day = d, frames = 0, rounds = 0} end
    return M.spent
end
-- What's left of today's reset hours, in frames.
function M.hours_left()
    return (M.RESET_HOURS or 0) * M.HOUR_FRAMES - spent_today().frames
end

-- A shiny of sp's line is owned (the testing switch: Collection marks every
-- one shiny, so a regular one counts there).
local function owned_list()
    if snap then return snap.owned end
    local okO, list = pcall(function() return M.owned and M.owned() or {} end)
    return okO and type(list) == "table" and list or {}
end
-- The plan still wants a shiny of sp (M.needed; an error or no hook: yes).
-- During a trip: the answer from before the officer.
local function plan_needs(sp)
    if snap and snap.needed[sp] ~= nil then return snap.needed[sp] end
    local v = true
    if M.needed then
        local okN, yes = pcall(M.needed, sp)
        v = not okN or yes ~= false
    end
    if snap then snap.needed[sp] = v end
    return v
end

function M.have_shiny(sp)
    local line = M.TARGETS[sp] or {[sp] = true}
    for _, m in ipairs(owned_list()) do
        if m.shiny and line[m.species] then return true end
    end
    return false
end

-- Still wanted: Scyther / Pinsir - none owned, and the plan doesn't say
-- otherwise (Goals.shiny_needed says yes to a species no section knows -
-- they're in no wild table - so owning one is checked here).
function M.target_needed(sp)
    if M.have_shiny(sp) then return false end
    return plan_needs(sp)
end

-- The owned list and the park species' needed answers, kept for the trip
-- (nil: back to asking each time). Taken with the whole party out - a
-- restart inside the park only has the one Pokemon to count.
function M.snapshot(on)
    snap = nil
    cache = nil
    if not on then return end
    local s = {owned = owned_list(), needed = {}}
    snap = s
    for _, sp in ipairs(M.CONTEST_SPECIES) do plan_needs(sp) end
end

-- The contest-only species still wanted: {species, ...} (kept a minute).
function M.targets()
    local now = emu.framecount()
    if cache and now >= cache.at and now - cache.at < M.CACHE_FRAMES then return cache.list end
    local list = {}
    for sp in pairs(M.TARGETS) do if M.target_needed(sp) then list[#list + 1] = sp end end
    table.sort(list)
    cache = {at = now, list = list}
    return list
end
function M.forget() cache = nil end

-- Catch this one? A needed shiny - of the contest-only ones, or any other
-- species a section still needs; with the testing switch a regular Scyther
-- or Pinsir too (only those: a regular Caterpie would end the day's contest).
function M.wanted(sp, shiny)
    if M.TARGETS[sp] then return (shiny or M.all_shiny == true) and M.target_needed(sp) end
    if not shiny then return false end
    return plan_needs(sp)
end

-- How much one is worth keeping: 2 a wanted Scyther/Pinsir, 1 another wanted
-- shiny, 0 anything else.
function M.rank(sp, shiny)
    if not M.wanted(sp, shiny) then return 0 end
    return M.TARGETS[sp] and 2 or 1
end

-- "Switch #MON?": YES only when the new one (wEnemyMon) is worth more than
-- the stock (wContestMon) - a needed shiny is never let go.
function M.swap_answer()
    local stock, new = r(A.contestMon), r(A.enemySpecies)
    local sa, sb = r(A.contestMon + 21), r(A.contestMon + 22)
    local na, nb = r(A.enemyDVs), r(A.enemyDVs + 1)
    local keep = M.rank(stock, is_shiny(sa, sb))
    local take = M.rank(new, is_shiny(na, nb))
    local yes = take > keep
    log(string.format("\"Switch POKEMON?\" - %s: keeping the %s%s.", yes and "YES" or "NO",
        is_shiny(yes and na or sa, yes and nb or sb) and "shiny " or "", name_of(yes and new or stock)))
    return yes
end

-- The contest's own questions (the box's text, rows joined): YES / NO and
-- the rule; nil rule: not known - NO.
M.ANSWERS = {
    {"nickname", false},            -- "Give a nickname to the X you received?"
    {"you received?", false},
    {"give it a try", true},        -- the officer: "Would you like to give it a try?"
    {"is that ok", true},           -- "You'll have to use X, the first #MON ... Is that OK with you?"
    {"finish now", "quitting"},     -- "Do you want to finish now?" - YES only when leaving on purpose
    {"switch", "swap"},             -- "Switch #MON?" (in battle - the fighter asks M.swap_answer)
}
function M.answer(text, st)
    local t = text:lower():gsub(" / ", " ")
    for _, a in ipairs(M.ANSWERS) do
        if t:find(a[1], 1, true) then
            local v = a[2]
            if v == "quitting" then v = st ~= nil and st.quitting == true
            elseif v == "swap" then v = M.swap_answer() end
            return v, a[1]
        end
    end
    return false, nil
end

-- Time for a trip? true (and the species wanted), or false and why not.
-- Cheap checks first: this runs between the hunt's encounters.
function M.due()
    if not State then return false, "not set up" end
    if M.running() then return true, "a contest is under way" end
    local wd = M.weekday()
    if not M.CONTEST_DAYS[wd] then return false, "no contest on " .. M.DAY_NAMES[wd] end
    if M.done_today() then return false, "today's contest is done" end
    if (M.tries[r(A.day)] or 0) >= M.MAX_TRIES then return false, "tried twice today already" end
    -- (after a reset the day's contest isn't "done" - the hours are the limit)
    if M.resets_on() and M.hours_left() < M.ROUND_FRAMES then return false, "today's contest hours are used" end
    local open
    if M.open then
        local okO, yes = pcall(M.open)
        open = okO and yes == true
    else
        local n = World and World.data and World.data.flags and World.data.flags.EVENT_GOT_HM01_CUT
        open = n ~= nil and State.flag(n)
    end
    if not open then return false, "the contest isn't in reach yet (HM01 Cut)" end
    local t = M.targets()
    if #t == 0 then return false, "a shiny Scyther and a shiny Pinsir are caught" end
    return true, t
end

-- ------------------------------------------------------------ driving it

local function cursor_to(y, x)
    for _ = 1, 12 do
        local cy, cx = r(A.menuY), r(A.menuX)
        if cy == y and cx == x then return true end
        press(cy < y and "Down" or cy > y and "Up" or cx < x and "Right" or "Left")
        frames(4)
    end
    return r(A.menuY) == y and r(A.menuX) == x
end

-- A script to its end: text with A, the questions by M.answer, a menu
-- nobody knows backed out of after 10 s (logged). "battle" if one starts;
-- nil once no script has run for half a second (or after limit frames).
local function run_script(st, limit)
    local n, idle = 0, 0
    local menuFor = Screen.watch()
    while n < (limit or 60 * 60 * 3) do
        if State.in_battle() then return "battle" end
        if Screen.yes_no_waiting() then
            Screen.wait_yes_no(300)
            local text = Screen.text()
            st.lastText = text
            if not require("data.nickname").answer_question(text, press, frames, st.say) then
                local yes, rule = M.answer(text, st)
                if not rule then st.say("(A question I have no rule for - NO: " .. text .. ")") end
                Screen.answer(yes, press)
            end
            n = n + 15
            idle = 0
        elseif ButtonWait.waiting() then
            st.lastText = Screen.text()
            n = n + ButtonWait.advance(press, "A")
            idle = 0
        elseif menuFor(Screen.menu_waiting()) > 600 then
            st.say("(A menu was left waiting - " .. Screen.text() .. " - pressing B.)")
            press("B")
            n = n + 10
        else
            emu.frameadvance()
            n = n + 1
            if not State.script_running() then
                idle = idle + 1
                if idle > 30 then return nil end
            else
                idle = 0
            end
        end
    end
    st.say("(A script ran " .. ((limit or 10800) // 60) .. " s - " .. Screen.text() .. " - going on.)")
    return nil
end

-- One move of a route (world.lua's {dir, kind, map, x, y}): hold the way
-- until the step starts, then until it ends. "ok", "blocked", "elsewhere",
-- or "interrupted" (a battle or a script - time's up - came first).
local function step(mv)
    local before = State.where()
    local warp = mv.kind == "warp" or mv.kind == "carpet"
    local started = false
    for _ = 1, 40 do
        if State.in_battle() or real_script() then joypad.set({}); return "interrupted" end
        joypad.set({[mv.dir] = true})
        emu.frameadvance()
        local w = State.where()
        if State.stepping() or w.map ~= before.map or w.x ~= before.x or w.y ~= before.y then started = true; break end
    end
    if not started then joypad.set({}); return "blocked" end
    local still = 0
    for _ = 1, warp and 400 or 120 do
        emu.frameadvance()
        if State.in_battle() then return "interrupted" end
        local w = State.where()
        if w.map ~= before.map then
            -- (through a gate's door: the map changed - the gate's own
            -- script, "finish now?", is the caller's)
            if real_script() or not State.moving() then return "ok" end
        else
            if real_script() then return "interrupted" end
            still = State.moving() and 0 or still + 1
            if w.x == mv.x and w.y == mv.y and still >= 2 then return "ok" end
            if still >= 20 then return "elsewhere" end
        end
    end
    return "elsewhere"
end

local function flag_fn()
    return State.flag_checker and World.data and State.flag_checker(World.data.flags) or function() return false end
end

-- Walk to one of goal.tiles on goal.map (goal.anyTile: anywhere on that map
-- - a gate). "ok", "interrupted", or "stuck".
local function walk_to(goal, st)
    local flag = flag_fn()
    for _ = 1, M.MAX_PLANS do
        if State.in_battle() or real_script() then return "interrupted" end
        local w = State.where()
        if w.map == goal.map then
            if goal.anyTile then return "ok" end
            for _, t in ipairs(goal.tiles) do if t[1] == w.x and t[2] == w.y then return "ok" end end
        end
        local live = State.people and State.people() or {}
        local path = World.route({map = w.map, x = w.x, y = w.y, face = State.facing()}, goal, {flag = flag, live = {[w.map] = live}})
        if not path or #path == 0 then
            frames(30)          -- (a contestant in the only way: a moment)
        else
            for _, mv in ipairs(path) do
                local res = step(mv)
                if res == "interrupted" then return "interrupted" end
                if res ~= "ok" then frames(8); break end
                if State.where().map ~= w.map then break end
            end
        end
    end
    local w = State.where()
    if w.map == goal.map and goal.anyTile then return "ok" end
    return "stuck"
end

-- The battle menu up and taking input (the ▶ on one of its words, or the
-- hook since `since` when the screen can't say).
-- (the audit, 2026-11-15: the hook alone let any menu left open - the
-- one-Pokemon party, the moves - pass as the battle menu for 10 seconds, and
-- RUN was looked for there; a ▶ on another word is another menu)
local BATTLE_WORDS = {FIGHT = true, PKMN = true, RUN = true}
-- (its first word only: the ▶ and the × aren't in the charmap, so "FIGHT
-- PKMN" or "PARKBALL 20 RUN" can come back as one)
local function cursor_word()
    local c = Screen.cursor()
    return c and (c.word:upper():match("^(%S+)") or "") or ""
end
local function battle_word(word) return BATTLE_WORDS[word] == true or word:find("^PARKBALL") ~= nil end
local function at_menu(since)
    local y, x = r(A.menuY), r(A.menuX)
    if (y ~= 1 and y ~= 2) or (x ~= 1 and x ~= 2) then return false end
    if not Screen.menu_waiting() then return false end
    local word = cursor_word()
    if battle_word(word) then return true end
    if word ~= "" then return false end
    return H.menu ~= nil and H.menu >= since
end
-- Another menu waiting (the ▶ on a word that isn't the battle menu's, and no
-- YES/NO - B there is NO): B backs out of it.
local function other_menu()
    if not Screen.menu_waiting() or Screen.yes_no() then return false end
    local word = cursor_word()
    return word ~= "" and not battle_word(word)
end
local function wait_menu(since, limit)
    local n = 0
    while n < limit do
        if not State.in_battle() then return false end
        if at_menu(since) then return true end
        n = n + ButtonWait.advance(press, "B")   -- ("Wild X appeared!" - B never picks anything)
    end
    return at_menu(since)
end

-- RUN (row 2, column 2): always works in the contest. true once it's over.
local function run_away(st)
    for _ = 1, 5 do
        if not State.in_battle() then return true end
        -- (a menu the fighter left open - the party, the moves: B out of it
        -- first, a few at most; the audit, 2026-11-15)
        for _ = 1, 4 do
            if not State.in_battle() or not other_menu() then break end
            press("B"); frames(20)
        end
        local since = emu.framecount()
        if wait_menu(since - 600, 900) then
            frames(6)
            -- (review, 2026-11-15: A only on RUN - on PARKBALL it would throw
            -- at one not wanted, on FIGHT open the moves)
            -- (still the battle menu after those frames - a menu the fighter
            -- left open may only now be drawn: the audit, 2026-11-15)
            if at_menu(since - 600) and cursor_to(2, 2) then
                local pressed = emu.framecount()
                press("A")
                local n = 0
                while n < 900 and State.in_battle() do
                    if H.menu and H.menu > pressed then break end      -- (back at the menu: the A was lost)
                    n = n + ButtonWait.advance(press, "B")
                end
            else
                -- (not on RUN: B - nothing on the battle menu (its
                -- STATICMENU_DISABLE_B), out of any other menu; the audit, 2026-11-15)
                press("B"); frames(10)
            end
            if not State.in_battle() then frames(30); return true end
        else
            if not State.in_battle() then return true end
            st.say("(No battle menu to run from - " .. Screen.text() .. " - pressing B.)")
            press("B")
        end
    end
    return not State.in_battle()
end

local function tell(t) if M.on_catch_result then pcall(M.on_catch_result, t) end end

-- A contest battle: a needed shiny - caught (sleep, weaken, Park Balls, the
-- fighter's catch); anything else - RUN.
local function battle(st)
    local since = emu.framecount() - 120
    if not wait_menu(since, 1800) then
        if not State.in_battle() then return end
        st.say("(A contest battle with no menu - " .. Screen.text() .. " - running.)")
        if not run_away(st) then st.failed = "a battle I couldn't run from" end
        return
    end
    local sp, lv = r(A.enemySpecies), r(A.enemyLevel)
    local a, b = r(A.enemyDVs), r(A.enemyDVs + 1)
    local shiny = is_shiny(a, b)
    st.encounters = st.encounters + 1
    local wanted = M.wanted(sp, shiny)
    if M.on_encounter then pcall(M.on_encounter, sp, lv, a >> 4, a & 15, b >> 4, b & 15, shiny, wanted) end
    if not wanted then
        if shiny then st.say(string.format("A SHINY %s (Lv %d) in the contest - not needed: running.", name_of(sp), lv)) end
        if not run_away(st) then st.failed = "a battle I couldn't run from" end
        if shiny then tell({species = sp, level = lv, shiny = true, outcome = "notneeded"}) end
        return
    end
    st.say(string.format("A %s%s (Lv %d) in the contest! Catching it with Park Balls (%d left).", shiny and "SHINY " or "",
        name_of(sp), lv, M.balls_left()))
    -- (regular: crits risked - but the testing switch catches a regular one
    -- the shiny way, as the walker does: opts.shinyRoutine there)
    local res = Fighter.fight({say = st.say, menuOpen = true, catch = true, wild = true, contest = true,
        regular = not shiny and M.all_shiny ~= true,
        yes_no = function(text)
            local t = text:lower()
            if t:find("switch", 1, true) or t:find("stock", 1, true) then return M.swap_answer() end
            return nil
        end})
    local last = Fighter.lastCatch or {}
    if res == "noballs" and State.in_battle() then run_away(st) end
    local caught = r(A.contestMon) == sp and r(A.contestMon + 21) == a and r(A.contestMon + 22) == b
    tell({species = sp, level = lv, shiny = shiny, contest = true, outcome = caught and "caught" or (res == "lost" and "lost")
        or (last.endHp == 0 and "fainted") or (res == "noballs" and "noballs") or "fled", balls = last.balls or {},
        nickname = last.nickname, namer = last.namer, entries = last.entries})
    if caught then
        st.caught = {species = sp, level = lv, shiny = shiny}
        st.say(string.format("Caught the %s%s - it's the contest's catch; finishing the contest.", shiny and "shiny " or "", name_of(sp)))
    elseif res == "lost" then
        st.failed = "lost the battle"
    elseif res == "stuck" then
        st.failed = "the battle got stuck"
        if State.in_battle() then run_away(st) end
    else
        st.say(string.format("The %s%s wasn't caught (%s).", shiny and "shiny " or "", name_of(sp),
            last.endHp == 0 and "it fainted" or res == "noballs" and "no Park Balls left" or "it got away"))
    end
    M.forget()
end

-- The nearest gate out of the park (by the planner's steps): the gate.
local function nearest_exit()
    local w = State.where()
    local best, bestN = nil, nil
    for _, g in ipairs(M.GATES) do
        local okR, path = pcall(World.route, {map = w.map, x = w.x, y = w.y, face = State.facing()},
            {map = g.key, x = g.exit[1], y = g.exit[2]}, {flag = flag_fn()})
        if okR and path and (not bestN or #path < bestN) then best, bestN = g, #path end
    end
    return best
end

-- Out of the contest on purpose: through the nearest gate, YES to "finish
-- now?" - the results follow. If that can't be done: stand still until the
-- time is up (no steps, no encounters). Returns once the contest is over.
local function leave(st, why)
    st.quitting = true
    if why then st.say("Leaving the contest: " .. why .. ".") end
    -- (12 tries, not 3: the replay test, 2026-12-05 - three quick tries
    -- went in 16 seconds and the Stop button waited out the whole round)
    for try = 1, 12 do
        if not M.running() then break end
        if try > 1 then frames(30) end
        if State.in_battle() then run_away(st)
        elseif real_script() then run_script(st)
        elseif State.where().map == M.MAP then
            local g = nearest_exit()
            if not g then break end
            local res = walk_to({map = g.key, tiles = {g.exit}, anyTile = true}, st)
            if res == "interrupted" and State.in_battle() then run_away(st) end
            run_script(st)
        else
            run_script(st)
            frames(20)
        end
    end
    if M.running() then
        st.say(string.format("(Couldn't walk out of the park - standing still till the time is up, about %d minutes.)", r(A.minsLeft) + 1))
        local n, limit = 0, (math.min(r(A.minsLeft), 20) + 3) * 3600
        -- (a wait with its own end - the never-stuck guard told so,
        -- data/guard.lua)
        local G = package.loaded["data.guard"]
        while M.running() and n < limit do
            if G and G.alive then G.alive() end
            if State.in_battle() then run_away(st); n = n + 60
            elseif real_script() then run_script(st); n = n + 60
            else frames(30); n = n + 30 end
        end
    end
    return not M.running()
end

-- The game has ended the round itself: the timer flag gone, the walk to
-- the gate, or its "BEEEP! Time's up!" scene (no minute and no second left -
-- wBugContestSecsRemaining is the byte after the minutes - with a script
-- running). Never during a battle: the game waits for its end too.
local function round_over()
    if State.in_battle() then return false end
    if not M.running() then return true end
    if State.where().map ~= M.MAP then return true end
    return r(A.minsLeft) == 0 and r(A.minsLeft + 1) == 0 and real_script()
end
M._round_over = round_over

-- Inside the park until the contest ends: pace two grass tiles, battles as
-- above; leave once one is caught, on trouble, or past the time by our count.
-- On a day of reset rounds (st.reset): "reset" as soon as the game has ended
-- a round with nothing caught - no judging to sit through, the caller
-- resets (rounds).
local function contest(st)
    local deadline = emu.framecount() + M.CONTEST_FRAMES
    local pair = nil
    local blocked = 0
    -- (picked up mid-contest - a restart - with a needed shiny already the
    -- stock: that's the day's catch, out we go)
    do
        local sp = r(A.contestMon)
        if sp ~= 0 and M.rank(sp, is_shiny(r(A.contestMon + 21), r(A.contestMon + 22))) > 0 then
            st.caught = {species = sp, level = r(A.contestMon + 31), shiny = is_shiny(r(A.contestMon + 21), r(A.contestMon + 22))}
        end
    end
    for _ = 1, 200000 do
        if st.reset and not st.caught and not st.failed and round_over() then return "reset" end
        if not M.running() then return "over" end
        if st.caught then leave(st, nil); return "caught" end
        if st.failed then leave(st, st.failed); return "failed" end
        local stop = st.opts.should_stop or M.should_stop
        if stop and stop() then leave(st, "the Stop button"); st.failed = "stopped"; return "stopped" end
        if emu.framecount() > deadline then
            if st.reset and not State.in_battle() then return "reset" end
            leave(st, "past the 20 minutes by my count")
            return "over"
        end
        if State.in_battle() then
            battle(st)
            -- (standing a few random frames after each, as the walker does -
            -- data/rng_enabler.lua: no falling into step with the RNG)
            if M.JITTER > 0 and not State.in_battle() then pcall(require("data.rng_enabler").enable_randomness, M.JITTER) end
        elseif real_script() then
            run_script(st)
        elseif State.where().map ~= M.MAP then
            -- (a gate with the timer still on: its "finish now?" scene - run
            -- it; NO takes us back in unless we're leaving)
            run_script(st)
            frames(10)
        elseif M.balls_left() == 0 then
            frames(30)          -- (the game ends it: "The Contest is over!")
        else
            local w = State.where()
            if not pair then
                local okP, p = pcall(World.pace_pair, M.MAP, {map = w.map, x = w.x, y = w.y, face = State.facing()}, flag_fn())
                if not okP or not p then st.failed = "no grass to pace in the park"; leave(st, st.failed); return "failed" end
                pair = {{p[1], p[2]}, {p[3], p[4]}}
                st.say(string.format("Pacing the grass at %d,%d / %d,%d.", p[1], p[2], p[3], p[4]))
            end
            local on = nil
            for i, t in ipairs(pair) do if t[1] == w.x and t[2] == w.y then on = i end end
            if not on then
                local res = walk_to({map = M.MAP, tiles = pair}, st)
                if res == "stuck" then
                    blocked = blocked + 1
                    if blocked >= 3 then st.failed = "couldn't get to the grass"; leave(st, st.failed); return "failed" end
                end
            else
                local to = pair[3 - on]
                local dir = (to[1] > w.x and "Right") or (to[1] < w.x and "Left") or (to[2] > w.y and "Down") or "Up"
                local res = step({dir = dir, kind = "step", map = M.MAP, x = to[1], y = to[2]})
                if res == "blocked" or res == "elsewhere" then
                    blocked = blocked + 1
                    frames(20)
                    if blocked >= 6 then pair, blocked = nil, 0 end   -- (someone stands there: another pair)
                else
                    blocked = 0
                end
            end
        end
    end
    leave(st, "too long in the park")
    return "over"
end

-- Knows a sleep move (PP or not): the same moves with PP say.
local function knows_sleep(m)
    local full = {}
    for i, mv in ipairs(m.moves or {}) do full[i] = {mv[1], mv[1] ~= 0 and 1 or 0} end
    return Fighter.sleep_move({moves = full}) ~= nil
end

-- The one going in: fit (HP, no status, its sleep move's PP). false, why.
local function lead_fit(m)
    if not m or m.egg then return false, "no Pokemon to go in with" end
    if m.hp == 0 then return false, "the first Pokemon has fainted" end
    if m.hp < M.LEAD_HP * m.maxhp then return false, string.format("%s is at %d/%d HP", name_of(m.species), m.hp, m.maxhp) end
    if (m.status or 0) ~= 0 then return false, name_of(m.species) .. " has a status" end
    -- (a sleep move it knows, with no PP left: a Center first)
    if not Fighter.sleep_move(m) then return false, name_of(m.species) .. "'s sleep move is out of PP" end
    return true
end

local function lead_fp()
    if not M.lead then return nil end
    local okL, f = pcall(M.lead)
    return okL and f or nil
end

-- The planned lead (fingerprint fp) in front - put there once if it isn't
-- -, with a sleep move, and fit. true; or false, why, and "fit" when a
-- Center would fix it. (review, 2026-11-15: checked right before the A at
-- the officer and after any heal - a Center's teamer.manage or the walk's
-- own Center stops put the trainee in front, and the starter alone would
-- knock a shiny Scyther out)
local function lead_ready(st, fp)
    if not fp then return false, "no catcher to go in with (no lead set)" end
    local party = Fighter.party_mons()
    if not (party[1] and party[1].fp == fp) then
        local m = nil
        for _, p in ipairs(party) do if p.fp == fp then m = p; break end end
        if not m then return false, "the catcher isn't in the party" end
        if M.order_party then
            st.say(string.format("Putting %s in front: only the first Pokemon goes into the contest, and the catcher does the catch alone (Sleep Powder, weak hits).",
                name_of(m.species)))
            pcall(M.order_party, fp)
            party = Fighter.party_mons()
        end
        if not (party[1] and party[1].fp == fp) then
            return false, string.format("couldn't put %s in front (%s leads)", name_of(m.species),
                party[1] and name_of(party[1].species) or "nobody")
        end
    end
    if not knows_sleep(party[1]) then return false, name_of(party[1].species) .. " knows no sleep move" end
    local ok, why = lead_fit(party[1])
    if not ok then return false, why, "fit" end
    return true
end

-- Before the walk: the lead ready, a Center first if that fixes it.
local function ready_lead(st, fp)
    local ok, why, kind = lead_ready(st, fp)
    if not ok and kind == "fit" and M.heal then
        st.say("(" .. why .. " - to a Center before the contest.)")
        pcall(M.heal)
        ok, why = lead_ready(st, fp)
    end
    return ok, why
end

-- The gate the planner gets to in the fewest steps: the gate, steps.
local function pick_gate()
    local w = State.where()
    local best, bestN = nil, nil
    for _, g in ipairs(M.GATES) do
        local okR, path = pcall(World.route, {map = w.map, x = w.x, y = w.y, face = State.facing()}, {map = g.key, tiles = g.spots}, {flag = flag_fn()})
        if okR and path and (not bestN or #path < bestN) then best, bestN = g, #path end
    end
    return best, bestN
end

-- To an officer and in: true once in the park with the timer on.
local function enter(st)
    local fp = lead_fp()
    local ok, why = ready_lead(st, fp)
    if not ok then return false, why end
    local wo = {}
    for k, v in pairs(st.opts.walk or {}) do wo[k] = v end
    wo.say = st.say
    wo.max_plans = wo.max_plans or 60
    local said = false
    -- (to the officer; at most once more after a Center - the lead hurt on
    -- the way there)
    for attempt = 1, 2 do
        local g, steps = pick_gate()
        if not g then return false, "no way to either gate" end
        -- (a day of reset rounds: said for the first round only)
        if not said and (st.round or 0) == 0 then
            said = true
            local names = {}
            for _, sp in ipairs(M.targets()) do names[#names + 1] = name_of(sp) end
            st.say(string.format("It's %s: the Bug-Catching Contest, for a shiny %s - %s (%d steps).", M.DAY_NAMES[M.weekday()],
                table.concat(names, " or "), g.name, steps or 0))
        end
        local okW, whyW = Walker.go({map = g.key, tiles = g.spots}, wo)
        if not okW then return false, "the walk to " .. g.name .. ": " .. tostring(whyW) end
        if M.done_today() then return false, "today's contest is over" end
        -- (review, 2026-11-15: the one that goes in, checked right here -
        -- the walk's Center stops can change the order)
        local kind
        ok, why, kind = lead_ready(st, fp)
        if ok then break end
        if attempt == 2 or kind ~= "fit" or not M.heal then return false, why end
        st.say("(" .. why .. " - to a Center first, then back to the officer.)")
        pcall(M.heal)
        ok, why = lead_ready(st, fp)
        if not ok then return false, why end
    end
    -- (a day of reset rounds: the save the reset comes back to is made right
    -- here - at the officer, facing him, the lead in front)
    if st.before_talk then
        local okB, whyB = st.before_talk()
        if not okB then return false, whyB end
    end
    -- (the save's own script and text closing first: an A pressed while it
    -- still ran went nowhere, and its "script running" was taken for the
    -- officer's talk - "the officer didn't let me in ()" twice and the day
    -- lost; the stock-take run, 2026-12-05)
    for _ = 1, 600 do
        if not State.script_running() then break end
        emu.frameadvance()
    end
    frames(20)
    local talked = false
    for _ = 1, 3 do
        press("A")
        for _ = 1, 60 do if State.script_running() then talked = true; break end; emu.frameadvance() end
        if talked then break end
        frames(20)
    end
    if not talked then return false, "the officer didn't answer (" .. Screen.text() .. ")" end
    run_script(st, 60 * 60)
    -- (his script ends with the warp into the park)
    for _ = 1, 600 do
        if State.where().map == M.MAP and not State.script_running() then break end
        if State.script_running() then run_script(st, 600) else emu.frameadvance() end
    end
    if State.where().map ~= M.MAP or not M.running() then
        return false, "the officer didn't let me in (" .. tostring(st.lastText or Screen.text()) .. ")"
    end
    if (st.round or 0) == 0 then
        st.say(string.format("In the contest: %d Park Balls, %d minutes.", M.balls_left(), r(A.minsLeft)))
    end
    return true
end

-- The catch saved at once (a day of reset rounds: no later reset may take
-- it). true once saved.
local function keep_save(st)
    for i = 1, M.KEEP_SAVE_TRIES do
        local okS, ok, why = pcall(M.soft.save_game, {say = st.say})
        if okS and ok then
            st.say("Saved the game - the catch is safe.")
            return true
        end
        st.say(string.format("(Couldn't save after the catch, try %d of %d: %s.)", i, M.KEEP_SAVE_TRIES, tostring(okS and why or ok)))
        frames(60)
    end
    return false
end

-- A contest's end: the results (the judging, the prize, the party back),
-- what came of it said, and a catch saved on a day of reset rounds. true,
-- "caught" / "no luck"; or false and why.
local function finish(st, how)
    for _ = 1, 6 do
        if not State.script_running() and not State.in_battle() then break end
        if State.in_battle() then run_away(st) else run_script(st) end
    end
    local caught = st.caught
    if caught then
        st.say(string.format("The contest's over - the %s%s is ours.", caught.shiny and "shiny " or "", name_of(caught.species)))
    else
        st.say(string.format("The contest's over (%d encounters) - no %s today.", st.encounters,
            #M.targets() > 0 and "Scyther or Pinsir" or "catch"))
    end
    if how == "failed" or how == "stopped" then return false, st.failed end
    if M.running() then return false, "the contest is still running" end
    if caught and M.resets_on() then keep_save(st) end
    return true, caught and "caught" or "no luck"
end

-- (the pieces a trip is made of, by name: the offline test -
-- tools/test_contest_resets.lua - puts stand-ins here)
local P = {enter = enter, contest = contest, finish = finish}
M._parts = P

-- A contest day's reset rounds (the header): the save at the officer, then
-- round after round - the game's own reset after each one with nothing
-- caught - until M.RESET_HOURS of the day are used. A round with a catch,
-- or one that went wrong, ends the usual way (finish). true, "caught" / "no
-- luck"; or false and why.
local function rounds(st)
    st.reset = true
    st.round = 0
    st.before_talk = function()
        if st.saved or not st.reset then return true end
        local okS, ok, why = pcall(M.soft.save_game, {say = st.say})
        if okS and ok then
            st.saved = true
            st.say(string.format("Saved at the officer: contests back to back for up to %.1f hours today, with a reset after each round without a catch.",
                M.hours_left() / M.HOUR_FRAMES))
            return true
        end
        -- (no save, no reset: the one plain contest instead)
        st.reset = false
        st.say("(Couldn't save at the officer: " .. tostring(okS and why or ok) .. " - one plain contest today, no resets.)")
        return true
    end
    while true do
        local t0, enc0 = emu.framecount(), st.encounters
        local ok, why = P.enter(st)
        if not ok and not M.running() then
            -- (after earlier rounds: the officer says no - the day has turned)
            if st.round > 0 then return true, "no luck" end
            return false, why
        end
        local how = P.contest(st)
        if how ~= "reset" or not st.reset then return P.finish(st, how) end
        -- (nothing caught and the game has ended the round: its own reset,
        -- back to the save at the officer)
        local okR, done, whyR = pcall(M.soft.soft_reset, {say = st.say})
        local sp = spent_today()
        sp.frames = sp.frames + math.max(0, emu.framecount() - t0)
        sp.rounds = sp.rounds + 1
        st.round = st.round + 1
        M.forget()
        if not (okR and done == true) then
            st.say("(The reset after the round didn't work: " .. tostring(okR and whyR or done) .. " - no more rounds today.)")
            sp.frames = math.max(sp.frames, M.RESET_HOURS * M.HOUR_FRAMES)
            st.reset = false
            return P.finish(st, "over")
        end
        local left = M.hours_left()
        -- (in brackets: the log has every round, the stream's log box doesn't)
        st.say(string.format("(Contest round %d: %d encounters, nothing to catch - reset, the contest is open again; %.1f hours left today.)",
            sp.rounds, st.encounters - enc0, math.max(0, left) / M.HOUR_FRAMES))
        if left < M.ROUND_FRAMES then
            st.say(string.format("Today's contest hours are used: %d rounds, %d encounters, no shiny %s - back to the hunt.", sp.rounds, st.encounters,
                #M.targets() > 0 and "Scyther or Pinsir" or "catch"))
            return true, "no luck"
        end
        local stop = st.opts.should_stop or M.should_stop
        if stop and stop() then st.failed = "stopped"; return false, "stopped" end
    end
end

local function body(st)
    local day = r(A.day)
    -- (what's owned and needed, from the whole party - before the officer
    -- takes all but one; a restart inside the park only has the one)
    M.snapshot(true)
    if M.running() then
        -- (picked up after a restart: played out as one plain contest - no
        -- reset without a save this run made itself)
        st.say("A contest is under way - picking it up.")
        return P.finish(st, P.contest(st))
    end
    M.tries[day] = (M.tries[day] or 0) + 1
    if M.resets_on() then return rounds(st) end
    local ok, why = P.enter(st)
    if not ok and not M.running() then return false, why end
    return P.finish(st, P.contest(st))
end

-- Play one contest (opts.say, opts.walk: the walker's opts for the way
-- there). true, "caught" / "no luck" - or false and why (it has left the
-- contest, or never got in).
function M.trip(opts)
    opts = opts or {}
    local st = {say = opts.say or log, opts = opts, encounters = 0}
    local okT, res, why
    if Mem and Mem.WithHookGroup then
        okT, res, why = pcall(Mem.WithHookGroup, M.GROUP, body, st)
    else
        okT, res, why = pcall(body, st)
    end
    if not okT then
        st.say("(The contest trip went wrong: " .. tostring(res) .. " - leaving the contest.)")
        local function out() if M.running() then leave(st, nil) end end
        if Mem and Mem.WithHookGroup then pcall(Mem.WithHookGroup, M.GROUP, out) else pcall(out) end
        res, why = false, "error: " .. tostring(res)
    end
    M.snapshot(false)
    M.last = {result = res, why = why, encounters = st.encounters, caught = st.caught, rounds = st.round}
    return res, why
end

-- The hunt's side trip (data/hunt.lua's M.side_trip(time) -> stopT, did):
-- nil when no contest is due; nil, true once a trip ran (the party and the
-- place changed - the hunt plans again); "stopped", true after the Stop
-- button. (review, 2026-11-15: a first value of true stopped the hunt
-- after every trip.) Play: Hunt.side_trip = Contest.side_trip.
function M.side_trip(_time)
    if not M.due() then return nil end
    local o = M.trip_opts or {}
    local okT, res, why = pcall(M.trip, o)
    local say = o.say or log
    if not okT then say("(The contest went wrong: " .. tostring(res) .. " - hunting on.)")
    elseif res ~= true then say("(No contest this time: " .. tostring(why) .. " - hunting on.)") end
    local c = M.last and M.last.caught
    if okT and c and M.on_shiny then pcall(M.on_shiny, c.species, c.level, true) end
    if okT and res == false and why == "stopped" then return "stopped", true end
    return nil, true
end

return M
