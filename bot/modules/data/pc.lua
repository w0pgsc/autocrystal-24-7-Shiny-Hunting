-- pc.lua (lives in modules/data/)
-- Moves Pokemon between the party and the PC box, and reorders the party -
-- the way a player does: at a Pokemon Center's PC, BILL's PC, WITHDRAW /
-- DEPOSIT, the Pokemon, then WITHDRAW / DEPOSIT in its submenu; and in the
-- START menu's POKeMON list, the Pokemon, SWITCH, where to.
--
-- Deposits and withdrawals work on the CURRENT box. A {op = "box", box = n}
-- job changes it:
-- BILL's PC > CHANGE BOX > box n > SWITCH > "data will be saved. OK?" YES
-- - the game
-- saves, as it always does on a box change
-- (engine/pokemon/bills_pc.asm _ChangeBox, engine/menus/save.asm
-- ChangeBoxSaveGame). NAME / PRINT never: SWITCH is row 1, checked in RAM.
--
-- Releasing: a
-- {op = "release", fp, id, name} job, for a Pokemon in the current box
-- (WITHDRAW's list) - or in the party with from = "party" (DEPOSIT's list,
-- the same RELEASE: no box room needed). BILL's PC > the list > the
-- Pokemon > RELEASE > "Release PKMN?" YES (engine/pokemon/bills_pc.asm
-- BillsPC_Withdraw.release, BillsPCDepositFuncRelease).
--
-- SAFETY - a shiny must never be released:
--   * in the WITHDRAW/STATS/RELEASE/CANCEL (and DEPOSIT/...) submenu, A is
--     pressed only with the cursor on the first row - checked in RAM
--     (wMenuCursorY) right before; anything else: B. RELEASE (row 3) only
--     for a release job, its Pokemon under the list's cursor;
--   * any YES/NO that shows up while at the PC is answered NO (B) - the
--     "release it?" one above all - except the box change's save question
--     (and its "overwrite your save?"), and only when the game's routine
--     for exactly that question ran (ROM hook) during a box job and the
--     screen says "save"; and "Release PKMN?" only right after RELEASE was
--     picked for a release job (its routine's ROM hook), the screen saying
--     "release", the same species still under the cursor;
--   * a release job is refused outright for a shiny (by its DVs - the
--     testing switch's ALL_SHINY doesn't hide a real one), an egg, or one
--     holding an item (it would be lost - take it first; dropItem = true to
--     let it go anyway);
--   * before picking a Pokemon in a list, the species under the cursor
--     (wBillsPCPokemonList) must be the one wanted, else B.
-- Pokemon are recognised by species + DVs + trainer ID ("fingerprint"),
-- so the box shifting as they come out doesn't matter.
--
-- Each screen is recognised by the game's routine for it (ROM hooks), each
-- press waits until the game has taken it (Screen.menu_waiting, positions
-- in RAM), and a watchdog backs out of anything left waiting.

local M = {}

local Screen = require("data.screen")
local C = require("data.collection")
local State, ButtonWait, Names
local log = print

local function rom(bank, addr) return bank == 0 and addr or bank * 0x4000 + (addr - 0x4000) end
-- (pokecrystal11.sym)
local HOOKS = {
    pcTop = rom(0x05, 0x55B3),        -- PokemonCenterPC.loop: "Whose PC?" (BILL's PC is always row 1)
    bills = rom(0x03, 0x644B),        -- _BillsPC.loop: WITHDRAW / DEPOSIT / CHANGE BOX / MOVE / SEE YA!
    wInit = rom(0x38, 0x65DC),        -- _WithdrawPKMN.Init: the box list is (re)drawn
    dInit = rom(0x38, 0x63E9),        -- _DepositPKMN.Init: the party list is (re)drawn
    wList = rom(0x38, 0x6612),        -- _WithdrawPKMN.Joypad: every frame the list waits
    dList = rom(0x38, 0x641A),        -- _DepositPKMN.HandleJoypad
    wSub = rom(0x38, 0x6675),         -- BillsPC_Withdraw: WITHDRAW / STATS / RELEASE / CANCEL
    dSub = rom(0x38, 0x647D),         -- _DepositPKMN.Submenu: DEPOSIT / STATS / RELEASE / CANCEL
    startMenu = rom(0x04, 0x6669),    -- StartMenu.GetInput
    menuClosed = rom(0x04, 0x6662),   -- StartMenu.ReturnEnd2
    partyMenu = rom(0x14, 0x4457),    -- PartyMenuSelect
    monSub = rom(0x09, 0x4D19),       -- MonSubmenu: (field moves) STATS / SWITCH / ITEM / CANCEL
    cbLoop = rom(0x38, 0x75B0),       -- _ChangeBox.loop: the box list is (re)drawn
    cbSub = rom(0x38, 0x76F9),        -- BillsPC_ChangeBoxSubmenu: SWITCH / NAME / PRINT / QUIT
    cbSave = rom(0x05, 0x4A83),       -- ChangeBoxSaveGame: "When you change a #MON BOX, data will be saved. OK?"
    cbMine = rom(0x05, 0x4B9E),       -- AskOverwriteSaveFile.yoursavefile: "already a save file - overwrite?" (this game's)
    cbAsk = rom(0x05, 0x4B89),        -- AskOverwriteSaveFile: either question - "another save file - overwrite?" too
    wRel = rom(0x38, 0x66D8),         -- BillsPC_Withdraw.release: RELEASE picked for a box Pokemon - "Release PKMN?"
    dRel = rom(0x38, 0x64E0),         -- BillsPCDepositFuncRelease: the same for a party Pokemon
}
local A = {
    menuY = 0xCFA9,
    list = 0xC800,                    -- wBillsPCPokemonList: 3 bytes each, species first
    scroll = 0xCB2A, cursor = 0xCB2B, -- wBillsPC_ScrollPosition / _CursorPosition
    partyCount = 0xDCD7, partySpecies = 0xDCD8,
    menuItems = 0xD03E,               -- wMenuItemsList (START menu)
    monSubCount = 0xD1EA, monSubItems = 0xD1EB,
    menuSel = 0xCF74,                 -- wMenuSelection: the box picked (1-14)
    menuScroll = 0xD0E4,              -- wMenuScrollPosition: the box list's scroll
}
local STARTMENU_POKEMON = 1
local MONMENU_STATS, MONMENU_SWITCH = 15, 16
M.PC_TILE = 0x93                      -- COLL_PC: face it and press A

local H = {}

function M.setup(state, buttonWait, mem, names, logger)
    State, ButtonWait, Names = state, buttonWait, names or {}
    M._mem = mem          -- (its hook group switched on around the entry points below)
    log = logger or print
    if mem then
        for name, addr in pairs(HOOKS) do
            mem.RegisterROMHook(addr, function() H[name] = emu.framecount() end, "PC " .. name, nil, "PC")
        end
    end
end

local function r(a) return State.read8(a) end
local function frames(n) for _ = 1, n do emu.frameadvance() end end
-- After the START menu closed (StartMenu.ReturnEnd2): its script still ends
-- a few frames later (CloseText, the script's end) - out only once it has,
-- so a menu opened straight after doesn't take it for a phone call (the s3
-- replays, 2026-11-16). Bounded.
local function script_end()
    for _ = 1, 120 do
        if not State.script_running() then return end
        emu.frameadvance()
    end
end
local function press(btn, hold)
    for _ = 1, hold or 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end
local function take(name) local f = H[name]; H[name] = nil; return f ~= nil end
local function recent(name, within)
    if H[name] == nil then return false end
    local d = emu.framecount() - H[name]
    return d >= 0 and d <= (within or 3)
end
local function name_of(sp) return Names[sp] or ("#" .. tostring(sp)) end

-- (not Exp - it changes every battle; nor the species - evolving changes
-- it: its family's first form, DVs and trainer ID stay - data/family.lua)
function M.fingerprint(m)
    return require("data.family").fp(m.species, m.dvs[1], m.dvs[2], m.otId)
end
-- Which one exactly, for a PC job (nothing changes in the PC): the
-- fingerprint and everything else that can tell twins apart - Gen 2 has
-- no ID number. Two shinies of a species share every DV 1 time in 8; with this the same only if they're
-- the same in every way, and then either one will do.
function M.ident(m)
    return table.concat({M.fingerprint(m), m.species, m.level or "", m.exp or "", m.statExp or "", m.caught or "",
        table.concat(m.moves or {}, ",")}, "|")
end

local function wait_menu(n)
    for _ = 1, n or 180 do
        if Screen.menu_waiting() then return true end
        emu.frameadvance()
    end
    return false
end

-- A standard menu's cursor to row y: press, then wait for it to move.
local function cursor_to(y)
    for _ = 1, 15 do
        local cy = r(A.menuY)
        if cy == y then return true end
        press(cy < y and "Down" or "Up")
        for _ = 1, 15 do if r(A.menuY) ~= cy then break end; emu.frameadvance() end
    end
    return r(A.menuY) == y
end

-- A on row `row` (nil: any row) of the menu waiting now - and again until
-- the game has taken it: done() true (the next screen's hook), a text
-- waiting for a button, the menu's loop stopped (8 frames quiet) or its ▶
-- moved. A press the game ignores (the menu still drawing, a lag frame)
-- leaves the same menu waiting: A again, up to 4 times. False: not taken,
-- or the cursor off the row - the caller backs out.
-- (the audit, 2026-11-15: "press once and trust" - one lost A and the
-- routine waited for a screen that never came, or the watchdog's B undid it)
local function a_until(row, done)
    for k = 1, 4 do
        if not wait_menu(60) then return k > 1 end
        if row and r(A.menuY) ~= row then return false end
        local cur = Screen.cursor()
        press("A")
        local quiet = 0
        for _ = 1, 60 do
            if (done and done()) or ButtonWait.waiting() then return true end
            if Screen.menu_waiting() then quiet = 0 else quiet = quiet + 1 end
            if quiet >= 8 then return true end
            emu.frameadvance()
        end
        local now = Screen.cursor()
        if (cur == nil) ~= (now == nil) or (cur and (cur.x ~= now.x or cur.y ~= now.y or cur.word ~= now.word)) then return true end
    end
    return false
end

-- B until the START / party menus are really closed - the screen is the
-- truth, as use_pc's pc_open (the audit, 2026-11-15: 4 blind B's after a
-- timeout, never checked - one lost and the caller walked into a menu).
local function close_menus()
    local function open()
        return Screen.cursor() ~= nil or Screen.menu_waiting() or ButtonWait.waiting() or State.script_running()
    end
    frames(20)
    for _ = 1, 12 do
        if not open() then return end
        if Screen.yes_no_waiting() then Screen.answer(false, press) else press("B") end
        frames(25)
    end
end

-- Bill's PC list: the entry at index i (0-based) under the cursor.
local function list_at() return r(A.scroll) + r(A.cursor) end
local function list_species(i) return r(A.list + i * 3) end
local function list_to(i)
    for _ = 1, 40 do
        local at = list_at()
        if at == i then return true end
        press(at < i and "Down" or "Up")
        for _ = 1, 20 do if list_at() ~= at then break end; emu.frameadvance() end
    end
    return list_at() == i
end
-- B out of WITHDRAW's / DEPOSIT's list, again until BILL's PC's menu is
-- back. The list runs its own joypad loop - no menu watchdog sees it - and
-- right after the cursor moves it loads the Pokemon's picture and drops
-- presses (2026-11-08): B only once it reads buttons again, as the A.
-- (the audit, 2026-11-15: one lost B left the list up ~3 minutes, every
-- job after it skipped)
local function list_back()
    for _ = 1, 4 do
        H.wList, H.dList = nil, nil
        for _ = 1, 120 do if H.wList or H.dList then break end; emu.frameadvance() end
        if not (H.wList or H.dList) then return true end      -- (not in the list any more)
        H.bills = nil
        press("B")
        for _ = 1, 60 do if H.bills then return true end; emu.frameadvance() end
    end
    return false
end

-- CHANGE BOX's list (14 boxes, 4 rows shown, CANCEL after): the box under
-- the cursor is scroll + row (scrolling_menu.asm: ScrollingMenu_GetCursorPosition).
local function box_at() return r(A.menuScroll) + r(A.menuY) end
local function box_to(b)
    for _ = 1, 30 do
        local at = box_at()
        if at == b then return true end
        if at < 1 or at > 15 then return false end
        press(at < b and "Down" or "Up")
        for _ = 1, 20 do if box_at() ~= at then break end; emu.frameadvance() end
    end
    return box_at() == b
end

-- Where a job's Pokemon is now: index (0-based) in the party / current
-- box, and how many there match (its ident if the job has one, else its
-- fingerprint) - a job is done when that count went down by one, not when
-- none is left: twins were all moved, 2026-11-10 (both Spinaraks out of
-- the box for one "take out", both put away for one "put away").
local function find_in(list, j)
    local n, at, mon = 0, nil, nil
    for i, m in ipairs(list) do
        local same = j.id and M.ident(m) == j.id or (not j.id and M.fingerprint(m) == j.fp)
        if same then
            n = n + 1
            if not at then at, mon = i - 1, m end
        end
    end
    return at, mon, n
end
M._find_in = find_in

-- Which of BILL's PC's lists a job works in: "withdraw" (the current box),
-- "deposit" (the party) - a release from the party is DEPOSIT's list - or
-- "box" (CHANGE BOX).
local function list_of(j)
    if j.op == "box" then return "box" end
    if j.op == "deposit" or (j.op == "release" and j.from == "party") then return "deposit" end
    return "withdraw"
end
-- Why a Pokemon must not be released (nil: it may): a shiny (by its DVs,
-- whatever the testing switch says), an egg, one holding an item (the item
-- would go with it - unless the job says dropItem).
function M.release_refusal(m, j)
    if not m then return "not found" end
    if m.egg then return "it's an egg" end
    if (m.dvs and C.shiny(m.dvs[1], m.dvs[2])) or m.realShiny then return "it's a SHINY - never released" end
    if (m.item or 0) ~= 0 and not (j and j.dropItem) then return "it still holds an item - take it first" end
    return nil
end

-- At the PC (standing facing it): do the jobs - {{op = "deposit" | "withdraw"
-- | "release", fp = fingerprint}, ...} - deposits first; with any {op = "box",
-- box = n} among them, in the order given (data/teamer.lua plans it). A
-- release is done in the order given among the withdrawals: deposit one,
-- then release it, and it's let go from the box. Returns how many were done.
function M.use_pc(jobs, opts)
    opts = opts or {}
    local say = opts.say or log
    local deposits, withdraws = {}, {}
    for _, j in ipairs(jobs) do
        if j.op == "deposit" then deposits[#deposits + 1] = j else withdraws[#withdraws + 1] = j end
    end
    local queue = {}
    local ordered = false
    for _, j in ipairs(jobs) do if j.op == "box" then ordered = true end end
    if ordered then
        for _, j in ipairs(jobs) do queue[#queue + 1] = j end
    else
        for _, j in ipairs(deposits) do queue[#queue + 1] = j end
        for _, j in ipairs(withdraws) do queue[#queue + 1] = j end
    end
    for k in pairs(H) do H[k] = nil end

    local done, tries = 0, {}
    local job = nil          -- the one being done
    local releasing = nil    -- RELEASE picked for a release job: {job, species, at (list index)}
    local mode = nil         -- "withdraw" / "deposit": which list we're in
    local leaving = false
    local menuFor = Screen.watch()
    local listIdle = 0       -- frames the WITHDRAW/DEPOSIT list sat waiting with nothing done
    -- YES, and A again while the same question is still waiting on YES - a
    -- lost A left it up, and the next pass (its hooks used up) answered NO:
    -- the box change cancelled (the audit, 2026-11-15). The same question
    -- only (its text): a new one - "overwrite?" - gets its own checks.
    local function answer_yes()
        local q = Screen.text()
        Screen.answer(true, press)
        for _ = 1, 3 do
            if not (Screen.yes_no_waiting() and r(A.menuY) == 1 and Screen.text() == q) then return end
            press("A")
            for _ = 1, 30 do if not Screen.yes_no_waiting() then break end; emu.frameadvance() end
        end
    end
    local function next_job()
        while queue[1] do
            local j = queue[1]
            if j.op == "box" then
                if C.current_box() == j.box then
                    if j.started then done = done + 1; say(string.format("Changed to box %d (the game saved).", j.box)) end
                    table.remove(queue, 1)
                elseif (tries[j] or 0) >= 3 then
                    -- (the rest was planned for that box: none of it)
                    say(string.format("(Couldn't change to box %d after 3 tries - leaving the PC.)", j.box))
                    for k = #queue, 1, -1 do queue[k] = nil end
                else
                    return j
                end
                goto continue
            end
            local fromParty = list_of(j) == "deposit"
            local where = fromParty and C.party() or C.box(C.current_box())
            local i, m, n = nil, nil, 0
            if where then i, m, n = find_in(where, j) end
            -- (how many it leaves behind: one fewer than when it began)
            if where and j.left == nil and n > 0 then j.left = n - 1 end
            if i and j.left ~= nil and n <= j.left then i = nil end
            local refusal = i and j.op == "release" and M.release_refusal(m, j) or nil
            if not i then
                -- (done already - or not there to begin with)
                if j.started then done = done + 1; say(string.format("%s %s.", j.op == "deposit" and "Deposited" or j.op == "release" and "Released" or "Withdrew", j.name or "it"))
                else say(string.format("(Couldn't find %s in the %s - skipping it.)", j.name or "it", fromParty and "party" or "current box")) end
                table.remove(queue, 1)
            elseif refusal then
                say(string.format("(Not releasing %s: %s.)", j.name or "it", refusal))
                table.remove(queue, 1)
            elseif (tries[j] or 0) >= 3 then
                say(string.format("(Gave up on %s %s after 3 tries.)", j.op == "deposit" and "depositing" or j.op == "release" and "releasing" or "withdrawing", j.name or "it"))
                table.remove(queue, 1)
            else
                return j, i, m
            end
            ::continue::
        end
        return nil
    end

    -- (facing the PC) A - again until it turns on: sent while the walker's
    -- last step or turn was still running, it was lost, and nothing was
    -- done or said (the audit, 2026-11-15). The step / turn / any text sat
    -- out first, as order_party does.
    for _ = 1, 600 do
        if State.in_battle and State.in_battle() then
            say("(A battle's starting - the PC waits.)")
            return 0
        end
        local busy = (State.moving and State.moving()) or (State.script_running and State.script_running())
        if not busy then break end
        if ButtonWait.waiting() then ButtonWait.advance(press, "B") else emu.frameadvance() end
    end
    local on = false
    for _ = 1, 4 do
        press("A")
        for _ = 1, 60 do
            if H.pcTop or ButtonWait.waiting() or State.script_running() then on = true; break end
            emu.frameadvance()
        end
        if on then break end
        frames(10)
    end
    if not on then
        say("(The PC didn't turn on - nothing done there.)")
        return 0
    end
    local n, ended, seen = 0, 0, false
    while n < 60 * 180 do
        for k in pairs(H) do seen = true end
        if Screen.yes_no_waiting() then
            -- (the box change's save questions: YES - only in a box job,
            -- right after the game's routine for them, the screen saying
            -- "save"; anything else - "release it?" - NO)
            local text = Screen.text()
            local saveQ = job and job.op == "box" and (H.cbSave or H.cbMine or H.cbAsk) and text:lower():match("sav") ~= nil
            -- ("Release PKMN?": YES only right after RELEASE for a release
            -- job - its routine ran - with its Pokemon still under the cursor)
            local relQ = releasing ~= nil and (H.wRel or H.dRel) ~= nil and text:lower():match("release") ~= nil
                and list_at() == releasing.at and list_species(releasing.at) == releasing.species
            if relQ then
                say(string.format("Releasing %s (%s).", releasing.job.name or "it", text))
                H.wRel, H.dRel = nil, nil
                releasing = nil
                answer_yes()
            elseif saveQ then
                if H.cbAsk and not H.cbMine and text:lower():match("overwrite") then
                    say("(The save on the cartridge is another trainer's - overwriting it, as every box change saves.)")
                end
                H.cbSave, H.cbMine, H.cbAsk = nil, nil, nil
                answer_yes()
            else
                say("(A YES/NO at the PC - " .. text .. " - answering NO.)")
                releasing = nil
                Screen.answer(false, press)
            end
            n = n + 20
        elseif take("pcTop") then
            wait_menu()
            if not leaving and next_job() then
                -- BILL's PC - A until it opens (a lost one: the watchdog's B
                -- turned the PC off, then ~3 minutes idle; the audit, 2026-11-15)
                H.bills = nil
                if not (cursor_to(1) and a_until(1, function() return H.bills ~= nil end)) then
                    say("(\"Whose PC?\" didn't take A - turning it off.)")
                    leaving = true; press("B")
                end
            else
                leaving = true; press("B")         -- (turn it off)
            end
            n = n + 30
        elseif take("bills") then
            wait_menu()
            local j = (not leaving) and next_job()
            if j then
                mode = list_of(j)
                -- (A until its list comes - as "Whose PC?" above)
                local row = mode == "withdraw" and 1 or mode == "deposit" and 2 or 3   -- (3: CHANGE BOX)
                H.wInit, H.dInit, H.cbLoop = nil, nil, nil
                if not (cursor_to(row) and a_until(row, function() return (H.wInit or H.dInit or H.cbLoop) ~= nil end)) then
                    say("(BILL's PC didn't take A - leaving it.)")
                    leaving = true; press("B")
                end
            else
                leaving = true
                H.pcTop = nil
                if not (cursor_to(5) and a_until(5, function() return H.pcTop ~= nil end)) then   -- SEE YA!
                    press("B")                     -- (B leaves it too)
                end
            end
            n = n + 30
        elseif take("wInit") or take("dInit") then
            -- (a list is up: wait till it takes input, then go to the one wanted)
            for _ = 1, 120 do if recent("wList") or recent("dList") then break end; emu.frameadvance() end
            releasing = nil
            local j, i, m = next_job()
            if j and list_of(j) == mode and not leaving then
                job = j
                tries[j] = (tries[j] or 0) + 1
                j.started = true
                j.listSpecies = m.species
                -- (the species under the cursor must be the one wanted)
                if list_to(i) and list_species(i) == m.species then
                    -- A only once the list reads buttons again (moving the
                    -- cursor loads the Pokemon's picture - a press then is
                    -- lost: seen in the game, 2026-11-08), and again until its
                    -- WITHDRAW/DEPOSIT menu really opens.
                    local opened = false
                    for _ = 1, 4 do
                        H.wList, H.dList = nil, nil
                        for _ = 1, 120 do if H.wList or H.dList then break end; emu.frameadvance() end
                        if list_at() ~= i then break end
                        H.wSub, H.dSub = nil, nil
                        press("A")
                        for _ = 1, 60 do if H.wSub or H.dSub then opened = true; break end; emu.frameadvance() end
                        if opened then break end
                    end
                    if not opened then
                        say("(The PC list didn't take A - backing out.)")
                        job = nil
                        list_back()
                    end
                else
                    say("(The list didn't line up with what I expected - backing out.)")
                    job = nil
                    list_back()
                end
            else
                job = nil
                list_back()                        -- (back to BILL's PC's menu)
            end
            listIdle = 0
            n = n + 40
        elseif take("cbLoop") then
            -- The box list: the box wanted, A until its menu opens.
            wait_menu()
            local j = (not leaving) and next_job()
            if j and j.op == "box" then
                job = j
                tries[j] = (tries[j] or 0) + 1
                j.started = true
                local opened = false
                if box_to(j.box) then
                    say(string.format("Changing to box %d (%s) - the game saves.", j.box, j.why or "room for more"))
                    for _ = 1, 4 do
                        wait_menu()
                        if box_at() ~= j.box then break end
                        H.cbSub = nil
                        press("A")
                        for _ = 1, 60 do if H.cbSub then opened = true; break end; emu.frameadvance() end
                        if opened then break end
                    end
                end
                if not opened then
                    say("(The box list didn't line up or take A - backing out.)")
                    job = nil
                    press("B")
                end
            else
                job = nil
                press("B")                         -- (out of the box list: BILL's PC's menu)
            end
            n = n + 40
        elseif take("cbSub") then
            -- SWITCH / NAME / PRINT / QUIT: SWITCH (row 1) only, for the box wanted.
            frames(10)
            wait_menu()
            if job and job.op == "box" and r(A.menuSel) == job.box and cursor_to(1) and r(A.menuY) == 1 then
                local asked = false
                for _ = 1, 4 do
                    wait_menu()
                    if r(A.menuY) ~= 1 then break end
                    H.cbSave, H.cbMine, H.cbAsk = nil, nil, nil
                    press("A")
                    for _ = 1, 90 do
                        if H.cbSave or H.cbMine or Screen.yes_no_waiting() then asked = true; break end
                        emu.frameadvance()
                    end
                    if asked then break end
                end
                if not asked then press("B") end
            else
                press("B")
            end
            n = n + 30
        elseif take("wSub") or take("dSub") then
            -- WITHDRAW|DEPOSIT / STATS / RELEASE / CANCEL: row 1 - or RELEASE
            -- (row 3) for a release job, its Pokemon under the list's cursor.
            wait_menu()
            if job and job.op == "release" then
                local at = list_at()
                if job.listSpecies and list_species(at) == job.listSpecies and cursor_to(3) and r(A.menuY) == 3 then
                    H.wRel, H.dRel = nil, nil
                    releasing = {job = job, species = job.listSpecies, at = at}
                    -- (A until RELEASE's routine runs - again only while this
                    -- submenu still waits on row 3; a lost one cost a try and
                    -- 6 s, the audit, 2026-11-15. Not taken: B - and a B on
                    -- "Release PKMN?" is NO)
                    if not a_until(3, function() return (H.wRel or H.dRel) ~= nil end) then
                        releasing = nil
                        press("B")
                    end
                else
                    press("B")
                end
            elseif job and cursor_to(1) and r(A.menuY) == 1 then
                -- (A until the list comes back or the text - as RELEASE)
                H.wInit, H.dInit = nil, nil
                if not a_until(1, function() return (H.wInit or H.dInit) ~= nil end) then press("B") end
            else
                press("B")
            end
            job = nil
            n = n + 30
        elseif ButtonWait.waiting() then
            n = n + ButtonWait.advance(press, "A")
        elseif menuFor(Screen.menu_waiting()) > 360 then
            say("(A menu was left waiting at the PC - " .. Screen.text() .. " - pressing B.)")
            press("B")
            n = n + 20
        else
            emu.frameadvance()
            n = n + 1
            -- (the WITHDRAW/DEPOSIT list left waiting - its own loop, no
            -- watchdog above sees it: B out after 6 s; the audit, 2026-11-15)
            if recent("wList") or recent("dList") then listIdle = listIdle + 1 else listIdle = 0 end
            if listIdle > 360 then
                say("(The PC's list was left waiting - backing out with B.)")
                listIdle = 0
                job = nil
                list_back()
            end
            if not State.script_running() then
                ended = ended + 1
                -- (the PC went off without us leaving - a watchdog's B on
                -- "Whose PC?" - nothing on screen: done, not ~3 minutes
                -- idle; the audit, 2026-11-15)
                local off = seen and Screen.cursor() == nil and not Screen.menu_waiting()
                if ended > 40 and (leaving or (not seen and n > 300) or off) then break end
            else
                ended = 0
            end
        end
    end
    -- (any still listed: count what's actually done)
    next_job()
    local function pc_open()
        return Screen.cursor() ~= nil or ButtonWait.waiting() or Screen.menu_waiting() or State.script_running()
    end
    frames(20)
    if pc_open() then
        say("(The PC is still open - " .. Screen.text() .. " - backing out with B.)")
        for _ = 1, 12 do
            if not pc_open() then break end
            if Screen.yes_no_waiting() then Screen.answer(false, press) else press("B") end
            frames(25)
        end
    end
    frames(10)
    return done
end

-- ------------------------------------------------------------ party order

-- Reorder the party so the fingerprints in `want` come first, in that
-- order (the rest after, as they were). Through START > POKeMON > the
-- Pokemon > SWITCH > where. Returns true when the party is in that order.
function M.order_party(want, opts)
    opts = opts or {}
    local say = opts.say or log
    -- (only the ones in the party: one put away can't be put in front - the
    -- Metapod put away in the same Center visit that still wanted it first
    -- made a menu trip that couldn't work, 2026-11-13)
    do
        local here, w2 = {}, {}
        for _, m in ipairs(C.party()) do here[M.fingerprint(m)] = true end
        for _, fp in ipairs(want) do if here[fp] then w2[#w2 + 1] = fp end end
        want = w2
    end
    local function order_ok()
        local party = C.party()
        for i, fp in ipairs(want) do
            if not party[i] or M.fingerprint(party[i]) ~= fp then return false end
        end
        return true
    end
    if order_ok() then return true end
    -- The next swap: the first slot that's wrong, and where its mon is.
    local function next_swap()
        local party = C.party()
        for i, fp in ipairs(want) do
            if not party[i] or M.fingerprint(party[i]) ~= fp then
                for j = i + 1, #party do
                    if M.fingerprint(party[j]) == fp then return i, j end
                end
                return nil
            end
        end
        return nil
    end
    for k in pairs(H) do H[k] = nil end
    local phase, swap, closing, closed = "first", nil, false, false
    local menuFor = Screen.watch()
    local swaps = 0
    -- (Start again until the START menu opens: pressed while the last one
    -- was still closing, it's ignored - then nothing was pressed for up to
    -- 90 seconds; traced in the game, 2026-11-13)
    for _ = 1, 600 do
        if State.in_battle and State.in_battle() then
            say("(A battle's starting - the party's order waits.)")
            return order_ok()
        end
        if not (State.script_running and State.script_running()) then break end
        if ButtonWait and ButtonWait.waiting() then ButtonWait.advance(press, "B") else emu.frameadvance() end
    end
    local opened = false
    for _ = 1, 5 do
        frames(10)
        H.startMenu = nil
        press("Start")
        for _ = 1, 90 do if H.startMenu then opened = true; break end; emu.frameadvance() end
        if opened then break end
    end
    if not opened then
        say("(The START menu didn't open - the party's order stays as it is.)")
        return order_ok()
    end
    local n = 0
    while n < 60 * 90 do
        if take("menuClosed") then closed = true; break
        elseif take("startMenu") then
            wait_menu()
            local row = nil
            for k = 1, math.min(r(A.menuItems), 10) do if r(A.menuItems + k) == STARTMENU_POKEMON then row = k end end
            if closing or not row then closing = true; press("B")
            else
                -- (A until the party list comes: a lost one left the START
                -- menu up till the watchdog's B closed it - the audit, 2026-11-15)
                H.partyMenu = nil
                if not (cursor_to(row) and a_until(row, function() return H.partyMenu ~= nil end)) then
                    say("(The START menu didn't take A - closing it.)"); closing = true; press("B")
                end
            end
            n = n + 30
        elseif take("partyMenu") then
            -- (the list says it's waiting a few frames before it reads
            -- buttons - an A then is lost: seen in the game, 2026-11-08;
            -- data/bag.lua's 15 frames, which worked, first)
            frames(15)
            wait_menu()
            if phase == "first" then
                local i, j = next_swap()
                if i and swaps < 8 and not closing then   -- (closing: a menu didn't take A - out, not again)
                    swap = {i, j}
                    -- the one to move - again until its menu really opens
                    local opened = false
                    for _ = 1, 4 do
                        cursor_to(i)
                        H.monSub = nil
                        press("A")
                        for _ = 1, 60 do if H.monSub then opened = true; break end; emu.frameadvance() end
                        if opened then break end
                        wait_menu()
                    end
                    if opened then phase = "sub"
                    else say("(The party list didn't take A - closing it.)"); closing = true; press("B") end
                else
                    closing = true; press("B")     -- (done: out of the party menu)
                end
            elseif phase == "where" then
                -- where it goes - A until the switch shows (the party's order
                -- changed, or the list back); a lost one was counted as a swap
                -- and cost the watchdog's 6 s (the audit, 2026-11-15)
                local was = C.party()[swap[2]]
                was = was and M.fingerprint(was)
                local function moved()
                    local p = C.party()[swap[2]]
                    return H.partyMenu ~= nil or (p ~= nil and M.fingerprint(p) ~= was)
                end
                H.partyMenu = nil
                local took = cursor_to(swap[2]) and a_until(swap[2], moved)
                phase = "first"
                swaps = swaps + 1                  -- (tries, taken or not: 8 at most)
                if took then frames(30)
                else say("(The party list didn't take A for where to - closing it.)"); closing = true; press("B") end
            else
                press("B")
            end
            n = n + 30
        elseif take("monSub") then
            wait_menu()
            local row = nil
            for k = 1, math.min(r(A.monSubCount), 8) do if r(A.monSubItems + k - 1) == MONMENU_SWITCH then row = k end end
            if phase == "sub" and row then
                -- SWITCH - A until the "Move to where?" list comes (the hook
                -- fires before the submenu takes input - its cursor still the
                -- list's: settled first, as cbSub. A lost A: the watchdog's B,
                -- and the plain list read as "where" - the audit, 2026-11-15)
                frames(10)
                wait_menu()
                H.partyMenu = nil
                if cursor_to(row) and a_until(row, function() return H.partyMenu ~= nil end) then
                    phase = "where"
                else
                    say("(The SWITCH menu didn't take A - closing it.)")
                    closing = true; press("B"); phase = "first"
                end
            else
                press("B"); phase = "first"
            end
            n = n + 30
        elseif ButtonWait.waiting() then
            n = n + ButtonWait.advance(press, "A")
        elseif menuFor(Screen.menu_waiting()) > 360 then
            say("(A menu was left waiting in the party - " .. Screen.text() .. " - pressing B.)")
            press("B")
            n = n + 20
        else
            emu.frameadvance()
            n = n + 1
        end
    end
    if not closed then close_menus() end
    script_end()
    local ok = order_ok()
    if not ok then say("(The party isn't in the order I wanted after switching.)") end
    return ok
end

-- ------------------------------------------------------------ showing one

-- Open a party member's STATS page and stay on it: a shiny that came without
-- a battle (the starter, a gift) is seen nowhere else. START > POKeMON > it > STATS, M.SHOW_FRAMES there, B all the way out.
-- slot: 1-based. Returns the time (os.time) the page was up and when it was
-- left, or nil and why - the menus are closed either way.
M.SHOW_FRAMES = 300
function M.show_off(slot, opts)
    local say = (opts or {}).say or log
    for k in pairs(H) do H[k] = nil end
    local function until_hook(name, press_it, tries)
        for _ = 1, tries do
            H[name] = nil
            press_it()
            for _ = 1, 90 do if H[name] then return true end; emu.frameadvance() end
        end
        return false
    end
    local function row_of(count, items, want)
        for k = 1, math.min(r(count), 10) do if r(items + k - 1) == want then return k end end
    end
    local function stats_up() return Screen.text():find("EXP POINTS", 1, true) ~= nil end
    local shown, left
    local function go()
        if State.in_battle() or State.script_running() then return "not standing free" end
        frames(10)
        if not until_hook("startMenu", function() press("Start") end, 5) then return "the START menu didn't open" end
        wait_menu()
        local row = row_of(A.menuItems, A.menuItems + 1, STARTMENU_POKEMON)
        if not row then return "no POKeMON in the START menu" end
        H.partyMenu = nil
        if not (cursor_to(row) and a_until(row, function() return H.partyMenu ~= nil end)) then return "POKeMON didn't take A" end
        for _ = 1, 90 do if H.partyMenu then break end; emu.frameadvance() end
        frames(15)
        wait_menu()
        if not until_hook("monSub", function() cursor_to(slot); press("A") end, 4) then return "the party list didn't take A" end
        wait_menu()
        row = row_of(A.monSubCount, A.monSubItems, MONMENU_STATS)
        if not row then return "no STATS in its menu" end
        if not (cursor_to(row) and a_until(row, stats_up)) then return "STATS didn't take A" end
        for _ = 1, 240 do if stats_up() then break end; emu.frameadvance() end
        if not stats_up() then return "the STATS page didn't come" end
        shown = os.time()
        frames(M.SHOW_FRAMES)
        left = os.time()
    end
    local why = go()
    -- (B on the page, the party list and the START menu)
    for _ = 1, 12 do
        if not (stats_up() or Screen.cursor() ~= nil or Screen.menu_waiting() or State.script_running()) then break end
        press("B")
        frames(25)
    end
    close_menus()
    script_end()
    if why then say("(Couldn't show it on its STATS page: " .. why .. ".)") return nil, why end
    return shown, left
end

-- ------------------------------------------------------------ field healing

-- Softboiled / Milk Drink outside battle: the healer gives a fifth of ITS max HP to another one -
-- the game's rules (engine/items/item_effects.asm Softboiled_MilkDrinkFunction,
-- mon_menu.asm): the healer needs more than a fifth of its max HP left,
-- and the one healed can't be the healer, fainted or at full HP. No PP.
-- It doesn't cure a status or revive - that's still the Center's.
M.SOFTBOILED, M.MILK_DRINK = 0x87, 0xD0
local MONMENU_SOFTBOILED, MONMENU_MILKDRINK = 10, 13

-- The party's healer: index (1-based) of one that knows either move, or nil.
function M.healer_index(party)
    for i, m in ipairs(party) do
        if not m.egg then
            for _, mv in ipairs(m.moves or {}) do
                if mv == M.SOFTBOILED or mv == M.MILK_DRINK then return i end
            end
        end
    end
    return nil
end
-- Whether the healer at h can give now.
function M.can_give(party, h)
    local u = party[h]
    return u ~= nil and not u.egg and u.maxhp > 0 and u.hp > u.maxhp // 5
end
-- Who to heal next: the one lowest (by share) under `share` of its HP that
-- the game lets it heal - index, or nil.
function M.field_target(party, h, share)
    if not h or not M.can_give(party, h) then return nil end
    local best, bestShare = nil, nil
    for i, m in ipairs(party) do
        if i ~= h and not m.egg and m.hp > 0 and m.maxhp > 0 and m.hp < m.maxhp and m.hp < share * m.maxhp then
            local s = m.hp / m.maxhp
            if not bestShare or s < bestShare then best, bestShare = i, s end
        end
    end
    return best
end

-- Heal the party with the healer while it has the HP: START > POKeMON >
-- the healer > MILK DRINK (SOFTBOILED) > who - again for the next one.
-- share: heal those under this share of their HP (1: top everyone up).
-- Returns how many times it healed.
function M.field_heal(share, opts)
    opts = opts or {}
    local say = opts.say or log
    local party = C.party()
    local h = M.healer_index(party)
    if not M.field_target(party, h, share or 1) then return 0 end
    for k in pairs(H) do H[k] = nil end
    local phase, closing, closed, healed, target = "user", false, false, 0, nil
    local menuFor = Screen.watch()
    local healerName = name_of(party[h].species)
    local moveName = "MILK DRINK"
    for _, mv in ipairs(party[h].moves or {}) do if mv == M.SOFTBOILED then moveName = "SOFTBOILED" end end
    -- (START once and trusted: sent while the battle's or a step's script
    -- still ran, it was ignored - 90 s standing still, then a Center walk it
    -- didn't need; the audit, 2026-11-15. order_party's opening: the script
    -- sat out, B through any text, a battle: not now - then START until the
    -- menu opens)
    for _ = 1, 600 do
        if State.in_battle and State.in_battle() then
            say("(A battle's starting - no " .. moveName .. " now.)")
            return 0
        end
        if not (State.script_running and State.script_running()) then break end
        if ButtonWait and ButtonWait.waiting() then ButtonWait.advance(press, "B") else emu.frameadvance() end
    end
    local opened = false
    for _ = 1, 5 do
        frames(10)
        H.startMenu = nil
        press("Start")
        for _ = 1, 90 do if H.startMenu then opened = true; break end; emu.frameadvance() end
        if opened then break end
    end
    if not opened then
        say("(The START menu didn't open - no " .. moveName .. " this time.)")
        return 0
    end
    local n = 0
    while n < 60 * 90 do
        if take("menuClosed") then closed = true; break
        elseif take("startMenu") then
            wait_menu()
            local row = nil
            for k = 1, math.min(r(A.menuItems), 10) do if r(A.menuItems + k) == STARTMENU_POKEMON then row = k end end
            if closing or not row then closing = true; press("B")
            else
                -- (A until the party list comes - as order_party's; the
                -- audit, 2026-11-15. H.partyMenu cleared: a stale party-list
                -- mark from before the B)
                H.partyMenu = nil
                if not (cursor_to(row) and a_until(row, function() return H.partyMenu ~= nil end)) then
                    say("(The START menu didn't take A - closing it.)"); closing = true; press("B")
                end
            end
            n = n + 30
        elseif take("partyMenu") then
            frames(15)       -- (the list's deaf first frames - order_party's lesson)
            wait_menu()
            party = C.party()
            h = M.healer_index(party)
            if phase == "target" and target and party[target] then
                -- "Use on which #MON?": the one picked; its HP goes up, then
                -- "...recovered N HP" waits for A or B - B (an extra A
                -- would open someone's menu here)
                local before = party[target].hp
                cursor_to(target); press("A")
                local after = before
                for _ = 1, 300 do
                    local p = C.party()[target]
                    if p and p.hp > before then after = p.hp; break end
                    emu.frameadvance()
                end
                if after > before then
                    healed = healed + 1
                    local p = C.party()[target]
                    say(string.format("(%s's %s: %s +%d HP, now %d/%d.)", healerName, moveName, name_of(p.species), after - before, p.hp, p.maxhp))
                    -- (the HP bars animate, then the text waits: B until the
                    -- party list - or, a B too many, the START menu - is back;
                    -- the hooks are left for the loop above)
                    H.partyMenu, H.startMenu = nil, nil
                    for _ = 1, 40 do
                        if H.partyMenu or H.startMenu then break end
                        press("B")
                        frames(10)
                    end
                else
                    say("(" .. moveName .. " didn't take - " .. Screen.text() .. " - stopping.)")
                    closing = true; press("B")
                end
                phase = "user"
                n = n + 120
            elseif not closing then
                target = M.field_target(party, h, share or 1)
                if target and healed < 12 then
                    local opened = false
                    for _ = 1, 4 do
                        cursor_to(h)
                        H.monSub = nil
                        press("A")
                        for _ = 1, 60 do if H.monSub then opened = true; break end; emu.frameadvance() end
                        if opened then break end
                        wait_menu()
                    end
                    if opened then phase = "sub"
                    else say("(The party list didn't take A - closing it.)"); closing = true; press("B") end
                else
                    closing = true; press("B")     -- (done: out of the party menu)
                end
                n = n + 30
            else
                press("B"); n = n + 30
            end
        elseif take("monSub") then
            wait_menu()
            local row = nil
            for k = 1, math.min(r(A.monSubCount), 8) do
                local it = r(A.monSubItems + k - 1)
                if it == MONMENU_MILKDRINK or it == MONMENU_SOFTBOILED then row = k end
            end
            if phase == "sub" and row then
                -- (A until "Use on which #MON?" comes: settled first, as
                -- order_party's SWITCH. A lost one: the watchdog's B, the plain
                -- list read as the target list - the target's own menu opened,
                -- "didn't take", off to a Center; the audit, 2026-11-15)
                frames(10)
                wait_menu()
                H.partyMenu = nil
                if cursor_to(row) and a_until(row, function() return H.partyMenu ~= nil end) then
                    phase = "target"
                else
                    say("(" .. healerName .. "'s menu didn't take A - closing.)")
                    closing = true; press("B"); phase = "user"
                end
            else
                if phase == "sub" then say("(No " .. moveName .. " in " .. healerName .. "'s menu - closing.)"); closing = true end
                press("B"); phase = "user"
            end
            n = n + 30
        elseif ButtonWait.waiting() then
            n = n + ButtonWait.advance(press, "B")
        elseif menuFor(Screen.menu_waiting()) > 360 then
            say("(A menu was left waiting in the party - " .. Screen.text() .. " - pressing B.)")
            press("B")
            n = n + 20
        else
            emu.frameadvance()
            n = n + 1
        end
    end
    if not closed then close_menus() end
    script_end()
    return healed
end


-- Its ROM hooks only while it's in use (the "PC" hook group - data/memory.lua;
-- the speed check, 2026-11-11: always-on hooks slowed BizHawk's core ~10x).
-- Wrapped here, before anything keeps its own copy of these.
for _, name in ipairs({"use_pc", "order_party", "field_heal", "show_off"}) do
    local f = M[name]
    M[name] = function(...)
        local mem = M._mem
        if mem and mem.WithHookGroup then return mem.WithHookGroup("PC", f, ...) end
        return f(...)
    end
end

return M
