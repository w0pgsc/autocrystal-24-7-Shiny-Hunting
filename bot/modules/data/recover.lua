-- recover.lua (lives in modules/data/)
-- After the bot stopped by itself - a Lua error, the guard's STALL, a story
-- step that kept failing - put the game back into a state a fresh run can
-- start from. Each part bounded and under pcall, so a recovery
-- that can't do one thing still does the next:
--   1. the title screen / main menu (a soft reset cut short): CONTINUE back
--      into the saved game (data/soft_reset.lua ensure_game) - not let back
--      in: nothing more pressed (B there backs out to the title);
--   2. a wild SHINY up: nothing pressed at all - the next run catches it
--      (a "Use next POKeMON?" answered NO would run from it). Only after
--      the supervisor's wait (o.runShiny: nobody took over, no way to
--      catch it) is it run from;
--   3. another battle: the walker's own battle handling (data/walker.lua
--      interruptions: runs from a wild one, fights a trainer);
--   4. menus, questions and texts: B / NO until nothing waits - YES to
--      "Stop learning X?" (NO there loops back to "Delete an older move?");
--   5. the nearest Pokemon Center: healed - a known place to go on from.
-- The modules are the ones the last run set up (package.loaded): run() is
-- called between runs, never during one.

local M = {}

local function frames(n) for _ = 1, n do emu.frameadvance() end end
local function press(btn)
    for _ = 1, 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end
local function mod(name) return package.loaded[name] end

local BATTLE_MODE = 0xD22D      -- wBattleMode: 1 wild, 2 trainer

-- o.say(text); o.should_stop(); o.skipCenter: no Center walk (the tests);
-- o.runShiny: a wild shiny up is run from (the supervisor's wait is over).
-- Returns a short note of what it did.
function M.run(o)
    o = o or {}
    local say = o.say or print
    local stop = o.should_stop or function() return false end
    local did = {}
    local function done() return table.concat(did, ", ") end
    local State, Screen, ButtonWait = mod("data.game_state"), mod("data.screen"), mod("data.button_wait")
    local Walker, SoftReset = mod("data.walker"), mod("data.soft_reset")
    local function in_battle() return State and State.in_battle and State.in_battle() end
    local function wild_shiny()
        if not (in_battle() and Walker and Walker.enemy_shiny) then return false end
        -- (State.read8: moved to Gold/Silver's own address there)
        local okM, mode = pcall(State.read8 or function(a) return memory.readbyte(a, "System Bus") end, BATTLE_MODE)
        if okM and mode ~= 1 then return false end
        local ok, sh = pcall(Walker.enemy_shiny)
        return ok and sh
    end
    -- 1. the title screen or main menu
    if SoftReset and SoftReset.ensure_game then
        local ok, r = pcall(SoftReset.ensure_game, {say = say})
        if ok and r == true then did[#did + 1] = "in the game"
        elseif ok and r == false then
            did[#did + 1] = "the title screen didn't let it back in"
            return done()
        end
    end
    if stop() then return done() end
    -- 2. a wild shiny
    if wild_shiny() then
        if not (o.runShiny and Walker.run_from_wild) then
            did[#did + 1] = "a shiny is up - left alone"
            return done()
        end
        local ok, r = pcall(Walker.run_from_wild, false, true)
        did[#did + 1] = "ran from the shiny: " .. tostring(ok and r or r)
    end
    -- 3. a battle
    for _ = 1, 3 do
        if stop() or not in_battle() then break end
        if wild_shiny() then break end
        if Walker and Walker.interruptions then
            local ok, r = pcall(Walker.interruptions, {say = say})
            did[#did + 1] = "battle: " .. tostring(ok and (r or "over") or r)
            if ok and r == "shiny" then break end
        else
            break
        end
    end
    if wild_shiny() then return done() end
    -- 3b. a Ruins of Alph stone puzzle left open: B does nothing there, START
    -- quits it (the Gold stock-take, 2026-12-08: a restart inside the Kabuto
    -- puzzle - three recoveries of B presses, the run stopped as stuck)
    if State and not in_battle() then
        local okP, Puzzle = pcall(require, "data.unown_puzzle")
        if okP and Puzzle and Puzzle.on_screen then
            if Puzzle.setup then Puzzle.setup(State, say) end
            local okS, up = pcall(Puzzle.on_screen)
            if okS and up then
                pcall(Puzzle.quit)
                did[#did + 1] = "closed the stone puzzle"
            end
        end
    end
    -- 4. menus, questions, texts
    local closed = 0
    for _ = 1, 20 do
        if stop() then break end
        local waiting = false
        if Screen and Screen.yes_no_waiting and Screen.yes_no_waiting() then
            local okT, t = pcall(Screen.text)
            local yes = okT and tostring(t or ""):lower():find("stop learning", 1, true) ~= nil
            pcall(Screen.answer, yes, press); waiting = true
        elseif (Screen and Screen.menu_waiting and Screen.menu_waiting())
            or (ButtonWait and ButtonWait.waiting and ButtonWait.waiting())
            or (State and State.script_running and State.script_running()) then
            press("B"); waiting = true
        end
        if not waiting then break end
        closed = closed + 1
        frames(20)
    end
    if closed > 0 then did[#did + 1] = closed .. " B/NO" end
    -- 5. a Pokemon Center
    if not o.skipCenter and not stop() and Walker and Walker.nearest_center and Walker.heal_at and State and State.where
        and not in_battle() then
        local ok, err = pcall(function()
            local w = State.where()
            local c = Walker.nearest_center({map = w.map, x = w.x, y = w.y, face = State.facing()}, State.flag_checker(mod("data.world").data.flags))
            if not c then did[#did + 1] = "no Center in reach"; return end
            -- (the bot's own walk options - a shiny on the way caught, as on
            -- any walk; the review, 2026-11-16 - play's M._walkOpts)
            local P = package.loaded["play"]
            local wo = {}
            for k, v in pairs(P and P._walkOpts or {}) do wo[k] = v end
            wo.say, wo.should_stop = say, o.should_stop
            local r = Walker.heal_at(c, {}, wo, say)
            did[#did + 1] = "Center" .. (r and (" (" .. tostring(r) .. ")") or "")
        end)
        if not ok then did[#did + 1] = "the Center walk went wrong: " .. tostring(err) end
    end
    return done()
end

return M
