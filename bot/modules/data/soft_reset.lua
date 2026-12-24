-- soft_reset.lua (lives in modules/data/)
-- Soft resets for the one-time Pokemon. No frame search either (that's
-- systematic manipulation): the only variation is 1-64 idle frames before
-- the talk (data/rng_enabler.lua, as the walker's jitter) - and the reset's
-- own timing, which is never the same twice.
--
--   M.save_game(opts)        START > SAVE > "Would you like to save the
--                            game?" YES > "There is already a save file /
--                            another save file. Is it OK to overwrite?" YES
-- >
--                            the save written, the START menu closed
--   M.soft_reset(opts)       A+B+START+SELECT held - the game's own reset
--                            (home/joypad.asm: Joypad jumps to Reset) - the
--                            intro skipped with START, the title screen's
--                            START, the main menu's CONTINUE, A on the
--                            save's summary, back in the overworld
--   M.gift_until_shiny(spec, opts)  save, talk to the giver, read the new
--                            party member's DVs ("an egg's DVs are fixed the
--                            instant you receive it" - 1.2's egg.lua): shiny,
--                            save again and done; else soft reset, again
--   M.GIFTS                  the one-time gifts in Johto (the disassembly)
--   M.PRIZES                 the Game Corner's prize Pokemon. Goldenrod's
--                            three are kind "prize" (also in M.GIFTS as abra,
--                            cubone, wobbuffet - the story's {gift = ...}):
--                            gift_until_shiny buys the coins once
--                            (data/game_corner.lua), saves at the prize
--                            counter, then buys the prize each time - not
--                            shiny: a soft reset gives the coins and the
--                            money back
--   M.prize(name)            a PRIZES entry by name or species
--
-- SAFETY:
--   * never a soft reset without a save first: the loop starts right after
--     save_game, and if that fails it stops and says why. After the talk,
--     the party must be the saved one plus the gift and nothing else - a
--     catch on the way (a shiny!) would be lost: it saves and stops instead;
--   * a kept gift is saved again before anything else, up to 3 tries; if it
--     still won't save, it stops there - never a reset with it unsaved;
--   * on the title screen only START is pressed - Up+B+SELECT there erases
--     the save (TitleScreenMain), Down+B+SELECT starts the clock reset;
--   * on the main menu only CONTINUE: A only with the cursor on row 1 and
--     the game's menu set one that starts with CONTINUE (a save exists) -
--     never NEW GAME;
--   * YES only to the save's own questions, right after the game's routine
--     for them ran (ROM hooks) with "save" / "overwrite" on screen; any
--     other YES/NO while saving: NO.
-- Each screen is recognised by the game's routine for it (ROM hooks, the
-- "SoftReset" hook group - on only while these run; pokecrystal11.sym,
-- Crystal 1.0 and 1.1 share them).

local M = {}

local Screen = require("data.screen")
local C = require("data.collection")
local State, Story, ButtonWait, World
local log = print

local function rom(bank, addr) return bank == 0 and addr or bank * 0x4000 + (addr - 0x4000) end
-- BizHawk checks each active execute hook on every instruction.
local saveGroups = {
    startMenu = "SaveStart", saveMenu = "SaveStart",
    menuClosed = "SaveClose",
    ask = "SavePrompt", overwrite = "SavePrompt", mine = "SavePrompt",
    refused = "SavePrompt", wrote = "SavePrompt",
}

local HOOKS = {
    startMenu = rom(0x04, 0x6669),    -- StartMenu.GetInput: the START menu (re)opens for input
    menuClosed = rom(0x04, 0x6662),   -- StartMenu.ReturnEnd2: it's closed again
    saveMenu = rom(0x05, 0x4A1A),     -- SaveMenu: SAVE picked - the save's info box and first question
    refused = rom(0x05, 0x4A4A),      -- SaveMenu.refused: NO to one of its questions
    ask = rom(0x05, 0x4BAF),          -- SaveTheGame_yesorno: each of the save's YES/NOs as it opens
    overwrite = rom(0x05, 0x4B89),    -- AskOverwriteSaveFile: after the first YES
    mine = rom(0x05, 0x4B9E),         -- AskOverwriteSaveFile.yoursavefile: "There is already a save file" (this game's)
    wrote = rom(0x05, 0x4C10),        -- _SaveGameData: the save is written
    reset = rom(0x00, 0x0150),        -- Reset: the game's soft reset (A+B+SELECT+START)
    title = rom(0x01, 0x6304),        -- TitleScreenMain: every frame the title screen takes START
    mainMenu = rom(0x12, 0x5DE7),     -- MainMenuJoypadLoop.loop: the main menu waits for a choice
    confirm = rom(0x01, 0x5E34),      -- ConfirmContinue.loop: every frame the save's summary waits for A
    continued = rom(0x01, 0x5E5D),    -- FinishContinueFunction: the save is loaded, on to the overworld
    overworld = rom(0x25, 0x66B0),    -- OverworldLoop
    map = rom(0x25, 0x6773),          -- HandleMap: every frame the overworld runs
}
M.HOOKS = HOOKS
local A = {
    menuY = 0xCFA9,                   -- wMenuCursorY
    menuItems = 0xD03E,               -- wMenuItemsList: the START menu's entries (count, then ids)
    whichSet = 0xCF76,                -- wWhichIndexSet: the main menu's set (0 MAINMENU_NEW_GAME: no CONTINUE)
    saveExists = 0xCFCD,              -- wSaveFileExists
    playerId = 0xD47B,                -- wPlayerID
    partyCount = 0xDCD7, partySpecies = 0xDCD8, party = 0xDCDF, partyLen = 0x30,
}
local STARTMENU_SAVE = 4              -- STARTMENUITEM_SAVE (engine/menus/start_menu.asm)
local EGG = 0xFD
-- The save on the cartridge (BizHawk's CartRAM, bank 1 at $A000: offset
-- $2000 + address - $A000; ram/sram.asm, pokecrystal11.sym)
local SRAM = {
    check = 0x2000 + 0x008,           -- sCheckValue1: SAVE_CHECK_VALUE_1 (99) once saved
    playerId = 0x2000 + 0x009,        -- sPlayerData: wPlayerID first
    party = 0x2000 + 0x865,           -- sPokemonData: wPartyCount, the species list, the party_structs
}
local SRAM_GS_PARTY = 0x2000 + 0x88A   -- Gold/Silver's sPokemonData (pokegold ram/sram.asm; the rest as Crystal)
local SAVE_CHECK_VALUE_1 = 99

M.JITTER = 64          -- idle frames before each talk: 1 to this (data/rng_enabler.lua)
M.SUMMARY_EVERY = 50   -- a summary line every this many resets
M.KEEP_SAVE_TRIES = 10  -- tries to save a kept gift before giving up (without a reset)
-- Set by play (the launcher's hooks, as walker's): on_encounter(species,
-- level, atk, def, spe, spc, shiny) for each gift / prize a reset loop gets -
-- counted like a wild one; on_catch_result({species, level, shiny, outcome,
-- balls, nickname..., clip, egg}) for a kept shiny one ("received" - its Discord post).
-- show_off(slot, opts): opens it on its STATS page (PC.show_off).
M.on_encounter, M.on_catch_result, M.show_off = nil, nil, nil

M._H = {}              -- hook name -> the frame it last ran on

function M.setup(state, story, buttonWait, mem, world, names, logger)
    State, Story, ButtonWait, World = state, story, buttonWait, world
    M._mem = mem          -- (its hook group switched on around the entry points below)
    M.names = names or {}
    log = logger or print
    if mem then
        for name, addr in pairs(HOOKS) do
            mem.RegisterROMHook(addr, function() M._H[name] = emu.framecount() end, "SoftReset " .. name, nil, saveGroups[name] or "SoftReset")
        end
    end
end

local function r(a) return State.read8(a) end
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
local function seen(name) return M._H[name] ~= nil end
-- (a hook that ran after another one - or the other never did)
local function after(a, b) return M._H[a] ~= nil and (M._H[b] == nil or M._H[a] > M._H[b]) end
local function wait_for(cond, n)
    for _ = 1, n do
        if cond() then return true end
        emu.frameadvance()
    end
    return cond()
end
local function clear() for k in pairs(M._H) do M._H[k] = nil end end
local function name_of(sp) return M.names[sp] or ("#" .. tostring(sp)) end

-- A standard menu's cursor to row y: press, then wait for it to move.
local function cursor_to(y)
    for _ = 1, 12 do
        local cy = r(A.menuY)
        if cy == y then return true end
        press(cy < y and "Down" or "Up")
        for _ = 1, 15 do if r(A.menuY) ~= cy then break end; emu.frameadvance() end
    end
    return r(A.menuY) == y
end

-- Where the player is and whose game it is - the same after a reset.
local function here()
    local w = State.where()
    return {map = w.map, x = w.x, y = w.y, id = r(A.playerId) * 256 + r(A.playerId + 1)}
end

-- The save on the cartridge against the game: nil if they match (or the
-- cartridge can't be read - no CartRAM domain), else what's different.
function M.check_save()
    local rs = C.readSram
    if not rs then return nil end
    local party = State.gs_where and SRAM_GS_PARTY or SRAM.party
    if rs(SRAM.check) ~= SAVE_CHECK_VALUE_1 then return "no save check value on the cartridge" end
    if rs(SRAM.playerId) ~= r(A.playerId) or rs(SRAM.playerId + 1) ~= r(A.playerId + 1) then return "another trainer ID on the cartridge" end
    local n = r(A.partyCount)
    if rs(party) ~= n then return string.format("%d in the saved party, %d in the game", rs(party), n) end
    for i = 0, n - 1 do
        if rs(party + 1 + i) ~= r(A.partySpecies + i) then return "the saved party's species differ (slot " .. (i + 1) .. ")" end
        local base = party + 8 + i * A.partyLen
        if rs(base + 21) ~= r(A.party + i * A.partyLen + 21) or rs(base + 22) ~= r(A.party + i * A.partyLen + 22) then
            return "the saved party's DVs differ (slot " .. (i + 1) .. ")"
        end
    end
    return nil
end

-- Out of the START menu: B while it's open (B is NO in a YES/NO, and
-- closes the menu - never picks anything).
local function close_start()
    for _ = 1, 8 do
        local open = after("startMenu", "menuClosed") or Screen.yes_no_waiting()
        if not open then return true end
        press("B")
        frames(20)
    end
    return not after("startMenu", "menuClosed")
end

-- ------------------------------------------------------------ saving

-- Save the game: START, SAVE, YES to the questions, until it's written and
-- the START menu has closed. Standing in the overworld (no battle, no
-- script). true, or false and why.
-- A script running in the overworld - a phone call ringing, most likely
-- (the call timer counts real minutes, so one is often due right after a
-- CONTINUE): run to its end, as the story does (review, 2026-11-15).
local function finish_scripts(say)
    for _ = 1, 5 do
        if not State.script_running() or State.in_battle() then return end
        if Story and Story.run_script then Story.run_script({say = say}) else frames(30) end
        frames(10)
    end
end
M.finish_scripts = finish_scripts

local function drive_save(opts, switch)
    opts = opts or {}
    local say = opts.say or log
    if State.in_battle() then return false, "in a battle" end
    finish_scripts(say)
    if State.script_running() then return false, "a script is running"  end
    -- standing still first (a step into grass mid-menu starts a battle)
    for _ = 1, 120 do
        if not State.moving or not State.moving() then break end
        frames(1)
    end
    clear()
    switch("SaveStart")
    -- START again until it opens (pressed while something is still
    -- closing, it's ignored - pc.lua's order_party, 2026-11-13)
    local opened = false
    for _ = 1, 5 do
        frames(10)
        M._H.startMenu = nil
        press("Start")
        if wait_for(function() return seen("startMenu") end, 90) then opened = true; break end
        -- (a call that rang just then: answered, then START again)
        if State.script_running() then finish_scripts(say) end
    end
    if not opened then return false, "the START menu didn't open" end
    wait_for(Screen.menu_waiting, 120)
    local row = nil
    local count = r(A.menuItems)
    if count >= 1 and count <= 10 then
        for k = 1, count do if r(A.menuItems + k) == STARTMENU_SAVE then row = k end end
    end
    if not row then close_start(); return false, "no SAVE in the START menu" end
    if not cursor_to(row) then close_start(); return false, "couldn't get the cursor onto SAVE" end
    -- A until the save's screen comes (SaveMenu ran)
    local picked = false
    for _ = 1, 4 do
        wait_for(Screen.menu_waiting, 60)
        if r(A.menuY) ~= row then break end
        M._H.saveMenu = nil
        press("A")
        if wait_for(function() return seen("saveMenu") end, 60) then picked = true; break end
    end
    if not picked then close_start(); return false, "SAVE didn't take A" end
    switch("SavePrompt")
    M._H.menuClosed = nil
    local n, said, why = 0, false, nil
    local menuFor = Screen.watch()
    while n < 60 * 40 do
        if seen("wrote") then
            switch(nil)
            if after("menuClosed", "wrote") then break end
        end
        if Screen.yes_no_waiting() then
            local text = Screen.text()
            local t = text:lower()
            -- (one of the save's own: its routine ran for this box)
            local first = seen("ask") and not seen("overwrite") and t:find("save", 1, true) ~= nil
            local again = seen("ask") and seen("overwrite") and t:find("overwrite", 1, true) ~= nil
            if first or again then
                if again and not seen("mine") and not said then
                    said = true
                    say("(The save on the cartridge is another trainer's - overwriting it: any save may go.)")
                end
                M._H.ask = nil
                Screen.answer(true, press)
            else
                say("(A YES/NO while saving - " .. text .. " - answering NO.)")
                Screen.answer(false, press)
                why = "a question that isn't the save's: " .. text
            end
            n = n + 20
        elseif seen("refused") then
            close_start()
            return false, why or "the save was turned down"
        elseif ButtonWait and ButtonWait.waiting() then
            n = n + ButtonWait.advance(press, "A")
        elseif menuFor(Screen.menu_waiting() and not seen("wrote")) > 600 then
            -- (a menu left waiting 10 seconds that's none of the above)
            say("(A menu was left waiting while saving - " .. Screen.text() .. " - backing out.)")
            close_start()
            return false, "the save didn't get as far as writing"
        else
            emu.frameadvance()
            n = n + 1
        end
    end
    if not seen("wrote") then close_start(); return false, why or "the save was never written" end
    if not after("menuClosed", "wrote") then
        close_start()
        return false, "saved, but the START menu didn't close after"
    end
    frames(10)
    local diff = M.check_save()
    if diff then return false, "saved, but the cartridge doesn't match the game: " .. diff end
    M.saved = here()
    M.saves = (M.saves or 0) + 1
    return true
end

local function run_save(opts)
    local mem, active = M._mem, nil
    local function switch(group)
        if active == group or not (mem and mem.EnableHookGroup) then return end
        if active then mem.DisableHookGroup(active) end
        active = group
        if group then mem.EnableHookGroup(group) end
    end
    local ok, saved, why = pcall(drive_save, opts, switch)
    switch(nil)
    if not ok then error(saved, 0) end
    return saved, why
end

function M.save_game(opts)
    local mem = M._mem
    if mem and mem.WithHookGroup then return mem.WithHookGroup("SaveClose", run_save, opts) end
    return run_save(opts)
end

-- ------------------------------------------------------------ the reset

-- From the reset (or the title screen, the main menu, the save's summary)
-- back into the saved game: START through the intro and the title screen,
-- CONTINUE, A on the summary, the overworld running. true, or false and
-- why. (Its own function since 2026-11-16 - the never-stuck recovery uses it
-- when the game was left on the title screen: data/recover.lua.)
-- opts.from: "mainMenu" / "confirm" - the game's on that screen already
-- (ensure_game): the stages before it skipped (START does nothing on the
-- summary - the review, 2026-11-16).
local function to_main_menu()
    -- The intro (Game Freak, the Crystal movie): START skips it; the title
    -- screen: START (only START - see the top). Again until the main menu.
    local ok = false
    local last = emu.framecount()
    for _ = 1, 60 * 90 do
        if seen("mainMenu") then ok = true; break end
        if recent("title") or emu.framecount() - last >= 40 then
            press("Start")
            last = emu.framecount()
            frames(20)
        else
            emu.frameadvance()
        end
    end
    if not ok then return false, "the main menu didn't come after the reset (" .. Screen.text() .. ")" end
    return true
end
local function choose_continue()
    -- The main menu: CONTINUE - its first row when there's a save
    if not wait_for(Screen.menu_waiting, 300) then return false, "the main menu didn't take input" end
    frames(10)
    if r(A.saveExists) == 0 or r(A.whichSet) == 0 then
        return false, "no CONTINUE on the main menu (no save on the cartridge?) - not starting a NEW GAME"
    end
    local loaded = false
    for _ = 1, 4 do
        wait_for(Screen.menu_waiting, 120)
        if not cursor_to(1) or r(A.menuY) ~= 1 then return false, "couldn't get the cursor onto CONTINUE" end
        M._H.mainMenu = nil
        press("A")
        if wait_for(function() return seen("confirm") or seen("mainMenu") end, 300) and seen("confirm") then loaded = true; break end
        -- (the main menu again: the save didn't load - Continue.FailToLoad)
        if seen("mainMenu") then return false, "the save didn't load (back on the main menu)" end
    end
    if not loaded then return false, "CONTINUE didn't take A" end
    return true
end
local function continue_game(opts)
    opts = opts or {}
    local from = opts.from
    if from ~= "confirm" then
        if from ~= "mainMenu" then
            local ok, why = to_main_menu()
            if not ok then return false, why end
        end
        local ok, why = choose_continue()
        if not ok then return false, why end
    end
    -- The save's summary (player, badges, Pokedex, time): A
    local going = false
    for _ = 1, 4 do
        wait_for(function() return recent("confirm") end, 120)
        frames(5)
        press("A")
        if wait_for(function() return seen("continued") end, 120) then going = true; break end
    end
    if not going then return false, "the save's summary didn't take A" end
    -- Back in the overworld: the map running, no script, for half a second
    if not wait_for(function() return seen("overworld") end, 600) then return false, "the overworld didn't start after CONTINUE" end
    local still = 0
    for _ = 1, 60 * 40 do
        if recent("map") and not State.script_running() then still = still + 1 else still = 0 end
        if still >= 30 then break end
        -- (a phone call on the first steps after CONTINUE: answered - it
        -- changes nothing the next save or reset doesn't cover)
        if State.script_running() and not State.in_battle() and ButtonWait.waiting() then
            finish_scripts(opts and opts.say or log)
            still = 0
        else
            emu.frameadvance()
        end
    end
    if still < 30 then return false, "not back in the overworld after CONTINUE (" .. Screen.text() .. ")" end
    return true
end

-- The game's title screen, main menu or save summary up instead of the
-- overworld (a run stopped in the middle of a soft reset - data/recover.lua):
-- back into the game. Looks for 1.5 s first: the overworld running - true at
-- once; none of those screens - nil (not the title - nothing done). true, or
-- false and why.
function M.ensure_game(opts)
    opts = opts or {}
    clear()
    for _ = 1, 90 do
        if recent("map") then return true end
        if seen("title") or seen("mainMenu") or seen("confirm") or seen("reset") then
            local say = opts.say or log
            say("(The game's title screen or main menu is up - back into the saved game.)")
            -- (the last screen seen: the summary or the main menu up - from there)
            local from = (seen("confirm") and not seen("reset") and "confirm")
                or (seen("mainMenu") and not seen("title") and not seen("reset") and "mainMenu") or nil
            return continue_game({say = opts.say, from = from})
        end
        emu.frameadvance()
    end
    return nil
end

-- The game's own reset, then CONTINUE back into the saved game. Call it
-- only right after a save (gift_until_shiny does). true, or false and why.
function M.soft_reset(opts)
    opts = opts or {}
    local say = opts.say or log
    local before = M.saved or here()
    clear()
    -- A+B+START+SELECT, held until the game resets (the joypad's read every
    -- frame; not while it's disabled - a fainting, an SGB transfer)
    for _ = 1, 120 do
        if seen("reset") then break end
        joypad.set({A = true, B = true, Start = true, Select = true})
        emu.frameadvance()
    end
    if not seen("reset") then return false, "the game didn't reset (A+B+START+SELECT held 2 seconds)" end
    -- (let go at once: held on, it resets again)
    frames(30)
    local okC, whyC = continue_game(opts)
    if not okC then return false, whyC end
    local now = here()
    if now.id ~= before.id then return false, "another trainer's save was loaded" end
    if now.map ~= before.map or now.x ~= before.x or now.y ~= before.y then
        return false, string.format("continued at %s (%d,%d), not where it saved (%s (%d,%d))", now.map, now.x, now.y, before.map, before.x, before.y)
    end
    M.resets = (M.resets or 0) + 1
    return true
end

-- ------------------------------------------------------------ the gifts

-- The one-time gifts in Johto (pokecrystal maps/*.asm). map/script: where
-- Story.talk_to finds the giver; flag: set once it's given; needs: flags
-- that must be set first, needsClear: flags that must not be (an object's
-- "hidden while set" flag); answers: YES/NO rules put in front of
-- story.lua's ANSWERS while talking (the words on screen as the question
-- waits - only its last lines show); species: what must join (nil: any -
-- the Odd Egg's seven); odds: a shiny's chance, 1 in this.
M.GIFTS = {
    totodile = {label = "Totodile", kind = "gift", species = 158, odds = 8192,
        map = "ElmsLab", script = "TotodilePokeBallScript", flag = "EVENT_GOT_TOTODILE_FROM_ELM", answers = {}},
    cyndaquil = {label = "Cyndaquil", kind = "gift", species = 155, odds = 8192,
        map = "ElmsLab", script = "CyndaquilPokeBallScript", flag = "EVENT_GOT_CYNDAQUIL_FROM_ELM", answers = {}},
    chikorita = {label = "Chikorita", kind = "gift", species = 152, odds = 8192,
        map = "ElmsLab", script = "ChikoritaPokeBallScript", flag = "EVENT_GOT_CHIKORITA_FROM_ELM", answers = {}},
    togepi = {label = "Togepi egg", kind = "egg", species = 175, odds = 8192,
        map = "VioletPokecenter1F", script = "VioletPokecenter1F_ElmsAideScript", flag = "EVENT_GOT_TOGEPI_EGG_FROM_ELMS_AIDE",
        needsClear = {"EVENT_ELMS_AIDE_IN_VIOLET_POKEMON_CENTER"},
        -- (giveegg TOGEPI: random DVs. "take the POKéMON EGG?" - story.lua's "egg" YES)
        answers = {}},
    oddEgg = {label = "Odd Egg", kind = "egg", species = nil, odds = 7,
        map = "DayCare", script = "DayCareManScript_Inside", flag = "EVENT_GOT_ODD_EGG",
        -- (inside only while he has no egg for you - EVENT_DAY_CARE_MAN_IN_DAY_CARE
        -- set puts him on Route 34. No question: special GiveOddEgg -
        -- engine/events/odd_egg.asm picks one of 14 from a table
        -- (data/events/odd_eggs.asm): Pichu, Cleffa, Igglybuff, Smoochum, Magby,
        -- Elekid, Tyrogue, each plain (DVs 0/0/0/0) or shiny (2/10/10/10) -
        -- 14% shiny in all. Through AddMobileMonToParty: the party count reads
        -- $FC until it's done - 1.2's egg.lua - so it's read once settled.)
        needsClear = {"EVENT_DAY_CARE_MAN_IN_DAY_CARE"},
        answers = {}},
    eevee = {label = "Eevee", kind = "gift", species = 133, odds = 8192,
        map = "BillsFamilysHouse", script = "BillScript", flag = "EVENT_GOT_EEVEE",
        -- (Bill is home once met in the Ecruteak Center - it clears EVENT_MET_BILL;
        -- "Can I count on you / to play with it, / <PLAYER>?" - the last two
        -- lines show. Then the nickname question: NO, story.lua's rule.)
        needsClear = {"EVENT_MET_BILL"},
        answers = {{"play with it", true}}},
    shuckle = {label = "Shuckle", kind = "gift", species = 213, odds = 8192,
        map = "ManiasHouse", script = "ManiaScript", flag = "EVENT_GOT_SHUCKIE",
        -- (special GiveShuckle: Lv 15 SHUCKIE, OT KIRK - ID 00518 - with a
        -- Berry. "Could you look / after my #MON / for a while?" Later he asks
        -- "Can I have my #MON back?" - no rule: NO, it stays.)
        answers = {{"for a while?", true}}},
    tyrogue = {label = "Tyrogue", kind = "gift", species = 236, odds = 8192,
        map = "MountMortarB1F", script = "MountMortarB1FKiyoScript", flag = "EVENT_GOT_TYROGUE_FROM_KIYO",
        -- (Karate King Kiyo - beat him first: talked to before, it's his battle,
        -- and with room in the party he gives it straight after - beat him with
        -- a full party (then "no room": come back), and save next to him. A cave:
        -- walking there between the save and the talk could meet wild ones.)
        needs = {"EVENT_BEAT_BLACKBELT_KIYO"},
        answers = {}},
    spearow = {label = "Spearow (Kenya)", kind = "gift", species = 21, odds = 8192,
        map = "Route35GoldenrodGate", script = "RandyScript", flag = "EVENT_GOT_KENYA",
        -- (givepoke SPEAROW, 10 with MAIL - KENYA, OT RANDY. The question's box:
        -- "He's on ROUTE 31." NOTE: the man on Route 31 TAKES the Pokemon with
        -- the mail (CheckPokeMail - RemoveMonFromPartyOrBox): never deliver a
        -- shiny one.)
        answers = {{"on route 31", true}}},
    dratini = {label = "Dratini", kind = "gift", species = 147, odds = 8192,
        map = "DragonShrine", script = "DragonShrineElder1Script", flag = "EVENT_GOT_DRATINI",
        -- (after the Dragon Shrine's test - the elders are hidden until the map
        -- is loaded again (EVENT_TEMPORARY_UNTIL_MAP_RELOAD_1): walk out and
        -- back in. Every answer right: it knows EXTREMESPEED (special GiveDratini).)
        needs = {"EVENT_BEAT_CLAIR"}, needsClear = {"EVENT_TEMPORARY_UNTIL_MAP_RELOAD_1"},
        answers = {}},
}
-- The Game Corners' prize Pokemon (givepoke - random DVs; bought with coins
-- from a menu). Goldenrod's: kind "prize", driven by data/game_corner.lua
-- (name: the menu's word; maps/GoldenrodGameCorner.asm - givepoke ABRA, 5 /
-- CUBONE, 15 / WOBBUFFET, 15). Celadon's: data only. The statics
-- (Sudowoodo, the Red Gyarados, Snorlax, Lugia, Ho-Oh, Suicune...) are
-- battles, not gifts.
M.PRIZES = {
    {label = "Abra", name = "ABRA", kind = "prize", species = 63, level = 5, coins = 100, odds = 8192,
        map = "GoldenrodGameCorner", script = "GoldenrodGameCornerPrizeMonVendorScript", answers = {}},
    {label = "Cubone", name = "CUBONE", kind = "prize", species = 104, level = 15, coins = 800, odds = 8192,
        map = "GoldenrodGameCorner", script = "GoldenrodGameCornerPrizeMonVendorScript", answers = {}},
    {label = "Wobbuffet", name = "WOBBUFFET", kind = "prize", species = 202, level = 15, coins = 1500, odds = 8192,
        map = "GoldenrodGameCorner", script = "GoldenrodGameCornerPrizeMonVendorScript", answers = {}},
    -- (Celadon's, Kanto 2026-12-07: driven too - game_corner.lua CORNERS,
    -- the counter a sign at 4,1; Kanto section 12)
    {label = "Pikachu", name = "PIKACHU", kind = "prize", species = 25, level = 25, coins = 2222, odds = 8192,
        map = "CeladonGameCornerPrizeRoom", script = "CeladonGameCornerPrizeRoomPokemonVendor", answers = {}},
    {label = "Porygon", name = "PORYGON", kind = "prize", species = 137, level = 15, coins = 5555, odds = 8192,
        map = "CeladonGameCornerPrizeRoom", script = "CeladonGameCornerPrizeRoomPokemonVendor", answers = {}},
    {label = "Larvitar", name = "LARVITAR", kind = "prize", species = 246, level = 40, coins = 8888, odds = 8192,
        map = "CeladonGameCornerPrizeRoom", script = "CeladonGameCornerPrizeRoomPokemonVendor", answers = {}},
}
-- (Goldenrod's prizes as gifts too: the story's {gift = "cubone"} and play's
-- per-name reset counts work for them unchanged)
M.GIFTS.abra, M.GIFTS.cubone, M.GIFTS.wobbuffet = M.PRIZES[1], M.PRIZES[2], M.PRIZES[3]
M.GIFTS.pikachu, M.GIFTS.porygon, M.GIFTS.larvitar = M.PRIZES[4], M.PRIZES[5], M.PRIZES[6]

function M.prize(name)
    local u = tostring(name):upper()
    for _, p in ipairs(M.PRIZES) do
        if p.species == name or (p.name or p.label:upper()) == u then return p end
    end
    return nil
end

M.game_corner = nil    -- data/game_corner.lua (loaded on first use; tests set a stand-in)
local function game_corner() M.game_corner = M.game_corner or require("data.game_corner"); return M.game_corner end

local function flag_set(name)
    if not (World and World.data and World.data.flags and State.flag) then return nil end
    local n = World.data.flags[name]
    if n == nil then return nil end
    return State.flag(n)
end

-- Why the gift can't be soft-reset for now (nil: it can). A prize: the
-- Coin Case, and money for its coins over the floor (opts.floor). The
-- party's room is checked last.
local NO_ROOM = "no room in the party - one slot must be free"
M.NO_ROOM = NO_ROOM
function M.blocked(spec, opts)
    if not spec or not spec.map or not spec.script then return "no such gift" end
    if spec.flag and flag_set(spec.flag) == true then return "already got the " .. (spec.label or "gift") end
    for _, f in ipairs(spec.needs or {}) do
        if flag_set(f) == false then return "not yet: " .. f .. " isn't set" end
    end
    for _, f in ipairs(spec.needsClear or {}) do
        if flag_set(f) == true then return "not now: " .. f .. " is set (the giver isn't there)" end
    end
    if spec.kind == "prize" then
        local GC = game_corner()
        if not (GC.ready and GC.ready()) then return "the Game Corner's driver isn't set up (data/game_corner.lua)" end
        local why = GC.prize_blocked(spec, opts)
        if why then return why end
    end
    if r(A.partyCount) >= 6 then return NO_ROOM end
    return nil
end

-- Party member i (0-based) straight from the party: species, DVs.
local function slot(i)
    local base = A.party + i * A.partyLen
    local ad, ss = r(base + 21), r(base + 22)
    return {species = r(base), listSpecies = r(A.partySpecies + i), dvs = {ad >> 4, ad & 15, ss >> 4, ss & 15},
        atkdef = ad, spespc = ss, level = r(base + 31), otId = r(base + 6) * 256 + r(base + 7)}
end
M._slot = slot

-- The party's identity, for "nothing else joined": species, DVs and OT of each.
local function party_ids()
    local out = {}
    local n = r(A.partyCount)
    if n > 6 then return out end
    for i = 0, n - 1 do
        local s = slot(i)
        out[#out + 1] = string.format("%d/%02X%02X/%d", s.species, s.atkdef, s.spespc, s.otId)
    end
    return out
end

-- Wait for the new member: the party count up (the Odd Egg's reads $FC
-- till it's in - more than 6: not yet) and the new slots' bytes the same
-- two frames running. The first new slot, or nil.
local function wait_new(before)
    local last, stable = nil, 0
    for _ = 1, 600 do
        local n = r(A.partyCount)
        if n > before and n <= 6 then
            local s = slot(before)
            local l = slot(n - 1)
            local now = string.format("%d/%d/%d/%d/%d/%d", n, s.listSpecies, s.atkdef, s.spespc, l.atkdef, l.spespc)
            if now == last then stable = stable + 1 else last, stable = now, 0 end
            if stable >= 2 then return s end
        else
            last, stable = nil, 0
        end
        emu.frameadvance()
    end
    return nil
end

-- The launcher's autosave (AutocrystalAutosaveNow), right after the game's
-- own save here: resets can run for days without a walk step - the only
-- other time it autosaves - and the watchdog needs one to start BizHawk
-- again from. Taken just after the save, it matches it. (Tests: none set.)
local function autosave()
    if AutocrystalAutosaveNow then
        -- Stay at the save spot until the next wall-clock second.
        local savedAt = os.time()
        while os.time() == savedAt do frames(1) end
        pcall(AutocrystalAutosaveNow)
    end
    -- (the place stays on the overlay through every reset - pinned here,
    -- standing at the save spot; cleared when the loop ends)
    AutocrystalPinnedLocation = AutocrystalCurrentLocation
end

-- The gift in the party and not shiny - read as AutoCrystal's starter module
-- reads it (modules/starters.lua): the party count up, the new slot's
-- species and DVs the same two frames running (the game writes a placeholder
-- first). The giver's talk is left right there and the game reset: no
-- waiting through the rest of it - Elm's speech after Totodile took ~25 s of
-- a 53 s reset. A shiny (or a not-quite-right gift) goes on as before.
-- on_shiny(slot): called once, the moment a shiny one is in.
local function gift_landed(spec, before, on_shiny)
    local last, same = nil, 0
    return function()
        local n = r(A.partyCount)
        if n <= before or n > 6 then last, same = nil, 0; return false end
        local s = slot(before)
        local now = string.format("%d/%d/%d/%d", s.species, s.listSpecies, s.atkdef, s.spespc)
        if now == last then same = same + 1 else last, same = now, 0 end
        if same < 2 then return false end
        if spec.species and s.species ~= spec.species then return false end
        if spec.kind == "egg" and s.listSpecies ~= EGG then return false end
        if not C.shiny(s.atkdef, s.spespc) then return true end
        if on_shiny then on_shiny(s); on_shiny = nil end
        return false
    end
end

local function dv_text(d) return string.format("%d/%d/%d/%d", d[1], d[2], d[3], d[4]) end

-- Talk to the giver with spec's answers in front of story.lua's.
local function talk(spec, o)
    local added = {}
    for i, a in ipairs(spec.answers or {}) do
        local rule = {a[1], a[2]}
        table.insert(Story.ANSWERS, i, rule)
        added[#added + 1] = rule
    end
    local res = table.pack(pcall(Story.talk_to, spec.map, spec.script, o))
    for _, rule in ipairs(added) do
        for k = #Story.ANSWERS, 1, -1 do if Story.ANSWERS[k] == rule then table.remove(Story.ANSWERS, k) end end
    end
    if not res[1] then error(res[2], 0) end
    return res[2], res[3]
end

-- Soft-reset a gift until it's shiny: spec - one of M.GIFTS (or a table
-- like them); opts: say, walk (the walker's opts for the talk - flags,
-- fight rules...), acceptAny (the testing switch: the first one is kept -
-- play passes Collection.ALL_SHINY), on_reset(n, dvs, mon) (each reset, for
-- the overlay), start (resets counted before - a run picked up again),
-- maxResets, should_stop(). Room in the party is the caller's job - for a
-- prize, opts.make_room(1) is asked first when the party's full.
-- A prize (spec.kind "prize", M.PRIZES): opts.floor too (the money kept -
-- else the Mart's floor). Its coins are bought ONCE, before the save, and
-- the save is made at the prize counter - every reset gives them back.
-- true, {resets, mon, dvs, shiny} - or false and why.
function M.gift_until_shiny(spec, opts)
    opts = opts or {}
    local say = opts.say or log
    local prize = spec and spec.kind == "prize"
    local blocked = M.blocked(spec, opts)
    -- (a prize's room only once nothing else is in the way - the money, the
    -- Coin Case - or it walks to a Center for nothing)
    if blocked == NO_ROOM and prize and opts.make_room then
        local okR, whyR = opts.make_room(1)
        if not okR then return false, "no room in the party for the " .. tostring(spec.label) .. ": " .. tostring(whyR) end
        blocked = M.blocked(spec, opts)
    end
    if blocked then return false, blocked end
    local label = spec.label or name_of(spec.species)
    if prize then
        -- (the coins once: bought for real, then saved with everything else)
        local GC = game_corner()
        local walk = {say = say, walk = opts.walk, floor = opts.floor, corner = spec.map}
        local okC, whyC = GC.buy_coins(spec.coins, walk)
        if not okC then return false, "couldn't buy the coins for the " .. label .. ": " .. tostring(whyC) end
        local okW, whyW = GC.go_to("prize", walk)
        if not okW then return false, "couldn't get to the prize counter: " .. tostring(whyW) end
    end
    local o = {}
    for k, v in pairs(opts.walk or {}) do o[k] = v end
    o.say = o.say or say
    o.done = nil
    -- (after the save: no balls / box trip in between - a box change saves
    -- at the PC and moves the reset point; the check ran on the walk here;
    -- review, 2026-11-16)
    o.noSupply = true
    if not prize and spec.map and spec.script and Story.walk_up_to then
        local okU, whyU = Story.walk_up_to(spec.map, spec.script, o)
        if not okU then say("(Couldn't step in front of the " .. label .. " before the save: " .. tostring(whyU) .. ")") end
    end
    local ok, why = M.save_game({say = say})
    if not ok then return false, "couldn't save before the " .. label .. " (no reset without a save): " .. tostring(why) end
    autosave()
    local n = opts.start or 0
    local first = n
    say(string.format("Saved - soft resetting for a shiny %s%s.", label, n > 0 and string.format(" (%d resets so far)", n) or ""))
    o.script = o.script or function() return Story.run_script({say = say}) end
    -- (a gift's talk: its script ends as soon as the gift is in and not
    -- shiny - gift_landed; set for each round, as the party count changes)
    local landed = nil
    if not prize and not opts.acceptAny then
        o.script = function()
            return Story.run_script({say = say, stop = function() return landed ~= nil and landed() end})
        end
    end
    while true do
        if opts.should_stop and opts.should_stop() then return false, "stopped" end
        -- (natural variation: idle frames, as a player stands around)
        if M.JITTER and M.JITTER > 0 then require("data.rng_enabler").enable_randomness(M.JITTER) end
        local before = r(A.partyCount)
        local ids = party_ids()
        -- (told to the launcher as soon as it's in: a shiny one's giver talks on for half a minute)
        local reported, landedAt = false, nil
        local function report(s)
            if reported then return end
            reported, landedAt = true, os.time()
            if not M.on_encounter then return end
            local d, shiny = s.dvs or {}, C.shiny(s.atkdef, s.spespc)
            -- (it's in the party: the overlay shows it at once, no battle to wait for)
            AutocrystalGiftReceived = true
            -- ("gift": it's ours already - no "trying to catch it" in the chat)
            pcall(M.on_encounter, s.species, s.level, d[1], d[2], d[3], d[4], shiny, shiny and "gift" or nil)
            AutocrystalGiftReceived = nil
        end
        landed = gift_landed(spec, before, report)
        local Nick = require("data.nickname")
        Nick.last, Nick.no_row = nil, true
        local clip = {talk = os.time()}
        local okT, whyT
        if prize then
            -- (the prize counter's menus: data/game_corner.lua drives them)
            okT, whyT = game_corner().buy_prize(spec.name or spec.label, {say = say, walk = o, corner = spec.map})
        else
            okT, whyT = talk(spec, o)
        end
        local m = wait_new(before)
        Nick.no_row = nil
        if not m then
            -- (nothing joined: nothing to lose either - the game is as saved, plus a walk)
            return false, string.format("no %s joined the party%s", label, (not okT and whyT) and (" (" .. tostring(whyT) .. ")") or "")
        end
        -- Only the gift new - anything else (a catch on the way) is kept: saved, no reset.
        local now = party_ids()
        local same = #now == #ids + 1
        for i = 1, #ids do if now[i] ~= ids[i] then same = false end end
        if not same then
            local okS, whyS = M.save_game({say = say})
            return false, "something else changed in the party on the way (a catch?) - " ..
                (okS and "saved it, no reset" or ("and the save failed: " .. tostring(whyS) .. " - not resetting"))
        end
        local sp = m.species
        if spec.species and sp ~= spec.species then
            return false, string.format("the new party member is %s, not a %s - not resetting", name_of(sp), label)
        end
        if spec.kind == "egg" and m.listSpecies ~= EGG then return false, "the " .. label .. " came out as no egg - not resetting" end
        local shown = spec.species and label or string.format("%s (%s)", label, name_of(sp))
        local shiny = C.shiny(m.atkdef, m.spespc)
        report(m)
        local named = Nick.last and Nick.last.species == sp and Nick.last or {}
        clip.named = named.at or landedAt or os.time()
        if shiny and spec.kind ~= "egg" and M.show_off then
            autosave()
            local okV, at, left = pcall(M.show_off, before + 1, {say = say})
            if okV and at then clip.shown, clip.left = at, left
            elseif not okV then say("(Showing it went wrong: " .. tostring(at) .. ")") end
        end
        if shiny or opts.acceptAny then
            local kept, whyK = false, nil
            for _ = 1, M.KEEP_SAVE_TRIES do
                kept, whyK = M.save_game({say = say})
                if kept then break end
                finish_scripts(say)
                frames(120)
            end
            if kept then autosave() end      -- (a crash can't take the kept one back)
            local mon = C.party()[before + 1]
            local info = {resets = n, mon = mon, dvs = m.dvs, shiny = shiny, species = sp}
            if not kept then
                return false, string.format("%s %s in the party but it won't save: %s - NOT resetting", shiny and "SHINY" or "the", shown, tostring(whyK)), info
            end
            if shiny then
                say(string.format("SHINY %s after %d soft reset%s (DVs %s) - saved.", shown, n, n == 1 and "" or "s", dv_text(m.dvs)))
                -- (its Discord post: received - a gift has no catch to report)
                if M.on_catch_result then pcall(M.on_catch_result, {species = sp, level = m.level, shiny = true, outcome = "received", balls = {},
                    nickname = named.name, namer = named.namer, entries = named.entries, clip = clip, egg = spec.kind == "egg"}) end
            else
                say(string.format("Kept the %s (DVs %s, not shiny - the testing switch) after %d soft reset%s - saved.", shown, dv_text(m.dvs), n, n == 1 and "" or "s"))
            end
            return true, info
        end
        n = n + 1
        say(string.format("Soft reset %d: %s DVs %s - not shiny.", n, shown, dv_text(m.dvs)))
        if M.hunting then M.hunting.resets = n end
        if opts.on_reset then pcall(opts.on_reset, n, m.dvs, m) end
        if M.SUMMARY_EVERY and (n - first) > 0 and n % M.SUMMARY_EVERY == 0 then
            say(string.format("%d soft resets for the %s - no shiny yet (each one about 1 in %d).", n, label, spec.odds or 8192))
        end
        if opts.maxResets and n - first >= opts.maxResets then
            -- (the gift is in the party, not shiny - back to the save first)
            local okR, whyR = M.soft_reset({say = say})
            return false, okR and string.format("%d soft resets and no shiny - stopping for now (back at the save)", n - first)
                or ("the soft reset failed: " .. tostring(whyR))
        end
        local okR, whyR = M.soft_reset({say = say})
        if not okR then return false, "the soft reset failed: " .. tostring(whyR) end
    end
end

-- ------------------------------------------------------------ the statics
-- One-time wild battles started by talking to them (docs/section4_draft.md
-- piece B): a real save on a stand tile facing it, A (and the answers), the
-- battle; its DVs are rolled at the battle's start like any wild one. Not
-- shiny: reset at once. Shiny (or the testing switch's first one): caught,
-- then saved - a catch that fails (it fainted, fled, no balls) is reset,
-- never saved, as the game marks it gone whatever the end. stand: the tiles
-- to talk from, {x, y, facing}. Set by play: M.walker (data/walker.lua -
-- the shiny check and the catch), M.collection_all (owned, for the catch).
M.STATICS = {
    -- (Route36.asm SudowoodoScript: "It's a weird tree. / Use SQUIRTBOTTLE?"
    -- YES - loadwildmon SUDOWOODO, 20. EVENT_FOUGHT_SUDOWOODO after any end.
    -- The tree at 35,9: from below, the Route 37 side or the Violet side.)
    sudowoodo = {label = "Sudowoodo", kind = "static", species = 185, odds = 8192,
        map = "Route36", flag = "EVENT_FOUGHT_SUDOWOODO", needs = {"EVENT_GOT_SQUIRTBOTTLE"},
        stand = {{35, 10, "Up"}, {34, 9, "Right"}, {36, 9, "Left"}},
        answers = {{"squirtbottle?", true}, {"squirtbottle", true}}},
    -- (LakeOfRage.asm RedGyarados, section 7: in the water at 18,22 - talked
    -- to surfing beside it, no question. BATTLETYPE_FORCESHINY: always shiny
    -- (fixed DVs), no running; any end but a loss removes it - a catch that
    -- fails is reset, never saved. EVENT_LAKE_OF_RAGE_RED_GYARADOS after.)
    redGyarados = {label = "Red Gyarados", kind = "static", species = 130, odds = 1,
        map = "LakeOfRage", flag = "EVENT_LAKE_OF_RAGE_RED_GYARADOS",
        stand = {{18, 23, "Up"}, {17, 22, "Right"}, {19, 22, "Left"}, {18, 21, "Down"}}, answers = {}},
    -- (TeamRocketBaseB2F.asm RocketElectrode1-3, section 7: loadwildmon
    -- ELECTRODE, 23 - a normal wild battle, random DVs; a win or a catch
    -- removes it, a run or a loss leaves it. Talked to from the right.)
    electrode1 = {label = "Electrode (1)", kind = "static", species = 101, odds = 8192,
        map = "TeamRocketBaseB2F", flag = "EVENT_TEAM_ROCKET_BASE_B2F_ELECTRODE_1", stand = {{8, 5, "Left"}}, answers = {}},
    electrode2 = {label = "Electrode (2)", kind = "static", species = 101, odds = 8192,
        map = "TeamRocketBaseB2F", flag = "EVENT_TEAM_ROCKET_BASE_B2F_ELECTRODE_2", stand = {{8, 7, "Left"}}, answers = {}},
    electrode3 = {label = "Electrode (3)", kind = "static", species = 101, odds = 8192,
        map = "TeamRocketBaseB2F", flag = "EVENT_TEAM_ROCKET_BASE_B2F_ELECTRODE_3", stand = {{8, 9, "Left"}}, answers = {}},
    -- (VermilionCity.asm VermilionSnorlax, Kanto section 14: wakes only to
    -- the Poke Flute station (20.0, knob 78 - the Expansion Card) playing
    -- with the player on one of special SnorlaxAwake's tiles: 33,8 left,
    -- 34,10 / 35,10 below, 36,8 / 36,9 right. before = "flute": play's
    -- M.before.flute tunes it after every reset (a reset brings the map's
    -- song back). loadwildmon SNORLAX, 50, BATTLETYPE_FORCEITEM (random
    -- DVs); EVENT_FOUGHT_SNORLAX after any end - it opens Diglett's Cave
    -- and Victory Road Gate's way to Route 22.)
    snorlax = {label = "Snorlax", kind = "static", species = 143, odds = 8192,
        map = "VermilionCity", flag = "EVENT_FOUGHT_SNORLAX", needs = {"EVENT_RETURNED_MACHINE_PART"},
        stand = {{34, 10, "Up"}, {35, 10, "Up"}, {33, 8, "Right"}, {36, 8, "Left"}, {36, 9, "Left"}},
        before = "flute", answers = {}},
    -- (WhirlIslandLugiaChamber.asm Lugia, section 17: there only with the
    -- SILVER_WING in the bag (Pewter's old man). EVENT_FOUGHT_LUGIA is set
    -- before the battle - any end removes it. Lv 60, random DVs.)
    lugia = {label = "Lugia", kind = "static", species = 249, odds = 8192,
        map = "WhirlIslandLugiaChamber", flag = "EVENT_FOUGHT_LUGIA", needs = {"EVENT_GOT_SILVER_WING"},
        stand = {{9, 6, "Up"}, {8, 5, "Right"}, {10, 5, "Left"}}, answers = {}},
}
-- before = name: M.before[name](say) runs in front of the static each try,
-- before the A (play sets them - the Poke Flute station for Snorlax).
M.before = {}
M.walker, M.collection_all = nil, nil

local function owned_count(sp)
    local n = 0
    local okA, all = pcall(function() return M.collection_all and M.collection_all() or C.party() end)
    for _, m in ipairs(okA and all or {}) do if m.species == sp and not m.egg then n = n + 1 end end
    return n
end

-- true, {resets, shiny} - or false and why. opts as gift_until_shiny's
-- (say, walk, acceptAny, start, on_reset, should_stop, maxResets).
function M.static_until_shiny(spec, opts)
    opts = opts or {}
    local say = opts.say or log
    local W = M.walker
    if not W then return false, "no walker for the static battle (soft_reset.walker isn't set)" end
    if spec.flag and flag_set(spec.flag) == true then return false, "already fought the " .. spec.label end
    for _, f in ipairs(spec.needs or {}) do
        if flag_set(f) == false then return false, "not yet: " .. f .. " isn't set" end
    end
    local o = {}
    for k, v in pairs(opts.walk or {}) do o[k] = v end
    o.say = o.say or say
    o.done = nil
    o.noSupply = true
    local mk = World.key_of and World.key_of(spec.map) or spec.map
    local function to_stand()
        local okG, whyG = W.go({map = mk, tiles = spec.stand}, o)
        if not okG then return false, "couldn't get in front of the " .. spec.label .. ": " .. tostring(whyG) end
        local w = State.where()
        for _, t in ipairs(spec.stand) do if t[1] == w.x and t[2] == w.y then W.face(t[3]) end end
        return true
    end
    local okS, whyS = to_stand()
    if not okS then return false, whyS end
    -- (the catcher in front first - play's M.catcher_fp / M.order_party:
    -- saved that way, every reset's battle opens with it, no switch turn;
    -- the Electrodes exploded in that turn, 2026-12-06)
    if M.catcher_fp and M.order_party then
        local okC, fp = pcall(M.catcher_fp)
        local party = M.walker and M.walker.fighter and M.walker.fighter.party_mons and M.walker.fighter.party_mons() or nil
        if okC and fp and not (party and party[1] and party[1].fp == fp) then
            pcall(M.order_party, fp, say)
            okS, whyS = to_stand()
            if not okS then return false, whyS end
        end
    end
    local ok, why = M.save_game({say = say})
    if not ok then return false, "couldn't save before the " .. spec.label .. " (no reset without a save): " .. tostring(why) end
    autosave()
    local n = opts.start or 0
    local first = n
    -- (resets counted from here: n - first after a catch, not the failed
    -- catches' resets alone - "after 0 soft resets" after 5, 2026-12-06)
    local resets = 0
    say(string.format("Saved - soft resetting for a shiny %s%s.", spec.label, n > 0 and string.format(" (%d resets so far)", n) or ""))
    while true do
        if opts.should_stop and opts.should_stop() then return false, "stopped" end
        if M.JITTER and M.JITTER > 0 then require("data.rng_enabler").enable_randomness(M.JITTER) end
        -- (after a reset the game is back at the save: in front of it, facing it)
        local okF = to_stand()
        if not okF then return false, "lost the stand tile after a reset" end
        local added = {}
        for i, a in ipairs(spec.answers or {}) do
            local rule = {a[1], a[2]}
            table.insert(Story.ANSWERS, i, rule)
            added[#added + 1] = rule
        end
        if spec.before then
            local fn = M.before and M.before[spec.before]
            if not fn then return false, "nothing set up to do before the " .. spec.label .. " (soft_reset.before." .. spec.before .. ")" end
            local okB, whyB = fn(say)
            if not okB then return false, "before the " .. spec.label .. ": " .. tostring(whyB) end
        end
        local res
        for _ = 1, 3 do
            press("A")
            res = Story.run_script({say = say})
            if res == "battle" or State.in_battle() then res = "battle"; break end
            frames(20)
        end
        for _, rule in ipairs(added) do
            for k = #Story.ANSWERS, 1, -1 do if Story.ANSWERS[k] == rule then table.remove(Story.ANSWERS, k) end end
        end
        if res ~= "battle" then return false, "no battle started at the " .. spec.label end
        local r1 = W.run_from_wild(true)
        if r1 == "over" then return false, "the " .. spec.label .. "'s battle ended at once" end
        local shiny = W.enemy_shiny()
        local d1, d2 = r(0xD20C), r(0xD20D)           -- (wEnemyMonDVs)
        local dvs = {d1 >> 4, d1 & 15, d2 >> 4, d2 & 15}
        if shiny or opts.acceptAny then
            local before = owned_count(spec.species)
            local wo = {}
            for k, v in pairs(o) do wo[k] = v end
            wo.catch = true
            wo.mustCatch = true        -- (one-time: caught even if the dex has it - walker handle_shiny)
            local okH, stop = pcall(W._handle_shiny, wo, not shiny)
            for _ = 1, 600 do if not State.in_battle() then break end; emu.frameadvance() end
            Story.run_script({say = say})
            if owned_count(spec.species) > before then
                local kept, whyK = false, nil
                for _ = 1, M.KEEP_SAVE_TRIES do
                    kept, whyK = M.save_game({say = say})
                    if kept then break end
                    finish_scripts(say); frames(120)
                end
                if kept then autosave() end  -- (a crash can't take the catch back)
                if not kept then return false, string.format("%s %s caught but it won't save: %s - NOT resetting", shiny and "SHINY" or "the", spec.label, tostring(whyK)) end
                say(string.format("%s %s after %d soft reset%s (DVs %s) - caught and saved.", shiny and "SHINY" or "Caught the", spec.label,
                    resets, resets == 1 and "" or "s", dv_text(dvs)) .. (shiny and "" or " (not shiny - the testing switch)"))
                return true, {resets = n, shiny = shiny, dvs = dvs}
            end
            resets = resets + 1
            say(string.format("The %s%s wasn't caught (%s) - resetting to try again.", shiny and "shiny " or "", spec.label,
                okH and tostring(stop or "it got away") or ("error: " .. tostring(stop))))
        else
            n = n + 1
            resets = resets + 1
            say(string.format("Soft reset %d: %s DVs %s - not shiny.", n, spec.label, dv_text(dvs)))
            if M.hunting then M.hunting.resets = n end
            if opts.on_reset then pcall(opts.on_reset, n, dvs) end
            if M.SUMMARY_EVERY and (n - first) > 0 and n % M.SUMMARY_EVERY == 0 then
                say(string.format("%d soft resets for the %s - no shiny yet (each one about 1 in %d).", n, spec.label, spec.odds or 8192))
            end
            if opts.maxResets and n - first >= opts.maxResets then
                local okR, whyR = M.soft_reset({say = say})
                return false, okR and string.format("%d soft resets and no shiny - stopping for now (back at the save)", n - first)
                    or ("the soft reset failed: " .. tostring(whyR))
            end
        end
        local okR, whyR = M.soft_reset({say = say})
        if not okR then return false, "the soft reset failed: " .. tostring(whyR) end
    end
end

-- After Red (Mt. Silver, SilverCaveRoom3.asm): his script ends in the
-- credits, then the game resets to the title - no save, so Red is back on
-- the next CONTINUE (the story keeps its own record that he's beaten). A
-- every second till the title or the main menu shows, then CONTINUE.
-- true, or false and why. (2026-12-07)
function M.through_credits(opts)
    opts = opts or {}
    local say = opts.say or log
    clear()
    local back = 0
    for i = 1, 900 do
        if opts.should_stop and opts.should_stop() then return false, "stopped" end
        -- (Crystal's Red credits end back in the game - outside Silver
        -- Cave, no reset: the stock-take run, 2026-12-08, pressed A there
        -- for 15 minutes waiting for a title screen. opts.back_in_game:
        -- the overworld again, 3 looks in a row)
        if opts.back_in_game and i > 10 then
            back = opts.back_in_game() and back + 1 or 0
            if back >= 3 then return true end
        end
        if seen("title") or seen("mainMenu") or seen("confirm") or seen("reset") then
            frames(30)
            local from = (seen("confirm") and not seen("reset") and "confirm")
                or (seen("mainMenu") and not seen("title") and not seen("reset") and "mainMenu") or nil
            return continue_game({say = say, from = from})
        end
        press("A")
        frames(60)
        if i % 30 == 0 then say(string.format("(Still pressing through the credits - %d s.)", i)) end
    end
    return false, "the credits didn't end at the title screen (15 minutes)"
end

-- Its ROM hooks only while it's in use (the "SoftReset" hook group -
-- data/memory.lua; counted, so the nesting is fine). Wrapped here, before
-- anything keeps its own copy of these.
for _, name in ipairs({"soft_reset", "gift_until_shiny", "ensure_game", "through_credits"}) do
    local f = M[name]
    M[name] = function(...)
        local mem = M._mem
        if mem and mem.WithHookGroup then return mem.WithHookGroup("SoftReset", f, ...) end
        return f(...)
    end
end

-- The overlay while a reset loop runs: TARGET names
-- the one we're after ("target is any shiny but it should name the target
-- we after so eevee, sudowoodo, totodile"), and LOCATION stays the place -
-- the reset's title screen has no map, it showed "-" (pinned at the save,
-- AutocrystalPinnedLocation - the launcher's update_place). Both back after.
-- AutocrystalSoftResetting while it runs: the overlay's streak and
-- the launcher's "in a row" lines skip these encounters.
for _, name in ipairs({"gift_until_shiny", "static_until_shiny"}) do
    local f = M[name]
    M[name] = function(spec, opts)
        local feed = OverlayFeed
        local species = type(spec) == "table" and spec.species or nil
        local before = feed and feed.targetList and {table.unpack(feed.targetList)} or nil
        if feed and feed.set_targets and species then pcall(feed.set_targets, {species}) end
        -- (the overlay's encounter panel: this one, with its resets so far)
        M.hunting = {species = species, resets = opts and opts.start or 0}
        if feed then feed.hunting = M.hunting end
        AutocrystalSoftResetting = true
        local res = table.pack(pcall(f, spec, opts))
        AutocrystalSoftResetting = nil
        M.hunting = nil
        if feed then feed.hunting = nil end
        AutocrystalPinnedLocation = nil
        if feed and feed.set_targets and species then pcall(feed.set_targets, before) end
        if not res[1] then error(res[2], 0) end
        return table.unpack(res, 2, res.n)
    end
end

return M
