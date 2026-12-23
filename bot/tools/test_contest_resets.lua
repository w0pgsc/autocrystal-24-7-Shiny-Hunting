-- test_contest_resets.lua - the Bug-Catching Contest's reset rounds, offline: how many rounds a day's hours
-- give, when the hunt is told no, a catch kept and saved, a save or a reset
-- that fails, the plain one-a-day contest with the hours at 0, and when a
-- round counts as ended. The game is a stand-in: a few bytes of RAM, a frame
-- counter, and stand-ins for the walk in (enter) and the 20 minutes in the
-- park (contest) - the real end of a contest (finish) and the real rounds.
-- Run it with the replay tests' Lua:
--   powershell -NoProfile -File replay\run_lua.ps1 -LuaDll "<BizHawk>\dll\lua54.dll"
--     -Script bot\tools\test_contest_resets.lua -Prelude "BOT=[[<folder>/bot]]"
-- Returns "OK n checks" or the failures.

package.path = BOT .. "/modules/?.lua;" .. package.path

local fails, checks = {}, 0
local function check(name, cond, got)
    checks = checks + 1
    if not cond then fails[#fails + 1] = name .. (got ~= nil and (" (got " .. tostring(got) .. ")") or "") end
end

local TUESDAY, WEDNESDAY, THURSDAY = 9, 10, 11     -- wCurDay: the weekday is it mod 7
local ROUND, RESET = 20 * 3600, 30 * 60            -- frames: a round's 20 minutes, a reset's half minute

-- A fresh copy of the module on a stand-in game. o: hours, soft (false: no
-- reset module), saveFails, resetFails, catchAt (the round with a catch),
-- stopAfter (rounds, then the Stop button), enterFailsAt, running (a contest
-- under way as the trip starts).
local function fresh(o)
    o = o or {}
    local e = {frame = 1000, ram = {}, map = "10:15", battle = false, script = false, log = {},
        enters = 0, contests = 0, saves = 0, resets = 0, saveCalls = 0}
    emu = {framecount = function() return e.frame end, frameadvance = function() e.frame = e.frame + 1 end}
    joypad = {set = function() end}
    package.loaded["data.screen"] = {text = function() return "" end}
    local M = dofile(BOT .. "/modules/data/contest.lua")
    local A = M.ADDR
    e.M, e.A = M, A
    local function bit(addr, n, on)
        local v = e.ram[addr] or 0
        if on then v = v | (1 << n) else v = v & ~(1 << n) end
        e.ram[addr] = v
    end
    e.timer = function(on) bit(A.statusFlags2, M.TIMER_BIT, on) end
    e.daily = function(on) bit(A.dailyFlags1, M.DAILY_BIT, on) end
    e.ram[A.day] = TUESDAY
    local State = {
        read8 = function(a) return e.ram[a] or 0 end,
        in_battle = function() return e.battle end,
        script_running = function() return e.script end,
        where = function() return {map = e.map, x = 0, y = 0} end,
        facing = function() return "Up" end,
    }
    M.setup(State, {}, {}, {species_name = function(sp) return sp == 123 and "SCYTHER" or sp == 127 and "PINSIR" or ("#" .. sp) end},
        nil, nil, function(t) e.log[#e.log + 1] = t end)
    M.open = function() return true end
    M.owned = function() return {} end
    M.needed = function() return true end
    if o.hours then M.RESET_HOURS = o.hours end
    if o.soft ~= false then
        M.soft = {
            save_game = function()
                e.saveCalls = e.saveCalls + 1
                if o.saveFails then return false, "the START menu didn't open" end
                e.saves = e.saves + 1
                e.saved = {flags = e.ram[A.dailyFlags1] or 0, status = e.ram[A.statusFlags2] or 0, map = e.map}
                return true
            end,
            soft_reset = function()
                e.resets = e.resets + 1
                e.frame = e.frame + RESET
                if o.resetFails then return false, "the game didn't reset" end
                -- (back in the saved game: the gate, no contest, the day's contest open)
                e.ram[A.dailyFlags1], e.ram[A.statusFlags2], e.map = e.saved.flags, e.saved.status, e.saved.map
                return true
            end,
        }
    end
    -- the walk to the officer and in: the save hook right before the talk,
    -- as the real one has it
    M._parts.enter = function(st)
        e.enters = e.enters + 1
        if o.enterFailsAt == e.enters then return false, "no contest today" end
        if st.before_talk then
            local ok, why = st.before_talk()
            if not ok then return false, why end
        end
        e.timer(true)
        e.map = M.MAP
        return true
    end
    -- the 20 minutes: 58 encounters; a catch in round o.catchAt; with
    -- nothing caught on a day of resets "reset" at the time-up scene, else
    -- the game's own end (the results: the timer off, the day's contest done)
    M._parts.contest = function(st)
        e.contests = e.contests + 1
        e.frame = e.frame + ROUND
        st.encounters = st.encounters + 58
        if o.catchAt == e.contests then
            st.caught = {species = 123, level = 13, shiny = true}
            e.timer(false); e.daily(true); e.map = "10:17"
            return "caught"
        end
        if st.reset then
            if o.resetFails then e.timer(false); e.daily(true); e.map = "10:17" end   -- (no reset: the results ran)
            return "reset"
        end
        e.timer(false); e.daily(true); e.map = "10:17"
        return "over"
    end
    if o.stopAfter then M.should_stop = function() return e.resets >= o.stopAfter end end
    if o.running then e.timer(true); e.map = M.MAP end
    e.said = function(text) for _, l in ipairs(e.log) do if l:find(text, 1, true) then return true end end return false end
    return e
end

-- ---- the day's hours: round after round, then the hunt is told no
do
    local e = fresh()
    local M = e.M
    local due, why = M.due()
    check("hours: due on a contest day", due == true, tostring(why))
    check("hours: the resets are on", M.resets_on() == true)
    check("hours: six hours to start with", M.hours_left() == 6 * 3600 * 60, M.hours_left())
    local res, how = M.trip({})
    -- a round is 20 min + the half-minute reset = 73,800 frames; another one
    -- is started while 23 minutes (82,800) of the 6 hours are left: 17
    check("hours: the trip ends well", res == true and how == "no luck", tostring(res) .. " " .. tostring(how))
    check("hours: 17 rounds", e.contests == 17 and e.enters == 17 and e.resets == 17, e.contests .. "/" .. e.enters .. "/" .. e.resets)
    check("hours: one save, at the officer", e.saves == 1 and e.saveCalls == 1, e.saveCalls)
    check("hours: within the six hours", M.spent.frames == 17 * (ROUND + RESET) and M.spent.frames <= 6 * 3600 * 60, M.spent.frames)
    check("hours: the rounds counted", M.spent.rounds == 17 and M.last.rounds == 17 and M.last.encounters == 17 * 58, M.spent.rounds)
    check("hours: the day's contest isn't 'done' in the game", M.done_today() == false and M.running() == false)
    due, why = M.due()
    check("hours: no more today", due == false and why == "today's contest hours are used", tostring(why))
    check("hours: said at the save", e.said("Saved at the officer: contests back to back for up to 6.0 hours today"))
    check("hours: each round in brackets (off the stream's log box)", e.said("(Contest round 1: 58 encounters, nothing to catch - reset"))
    check("hours: said at the end", e.said("Today's contest hours are used: 17 rounds, 986 encounters, no shiny Scyther or Pinsir - back to the hunt."))
    -- the day after: no contest; Thursday: the hours are fresh
    e.ram[e.A.day] = WEDNESDAY
    due, why = M.due()
    check("hours: no contest on Wednesday", due == false and why == "no contest on Wednesday", tostring(why))
    e.ram[e.A.day] = THURSDAY
    check("hours: Thursday starts afresh", M.due() == true and M.hours_left() == 6 * 3600 * 60 and M.spent.rounds == 0, M.hours_left())
end

-- ---- other hours
do
    local e = fresh({hours = 1})
    local res, how = e.M.trip({})
    -- 3,600 s: after 2 rounds 1,140 s are left, under the 23 minutes
    check("one hour: 2 rounds", res == true and how == "no luck" and e.contests == 2 and e.resets == 2, e.contests)
    check("one hour: used", e.M.due() == false)
end

-- ---- a catch: no reset, the round played to its end, saved at once
do
    local e = fresh({catchAt = 3})
    local M = e.M
    local res, how = M.trip({})
    check("catch: caught", res == true and how == "caught", tostring(res) .. " " .. tostring(how))
    check("catch: two resets before it, none after", e.resets == 2 and e.contests == 3, e.resets)
    check("catch: saved at the officer and again with the catch", e.saves == 2 and e.saveCalls == 2, e.saveCalls)
    check("catch: said", e.said("The contest's over - the shiny SCYTHER is ours.") and e.said("Saved the game - the catch is safe."))
    check("catch: kept for the caller", M.last.caught and M.last.caught.species == 123 and M.last.rounds == 2)
    local due, why = M.due()
    check("catch: the day's contest is done", due == false and why == "today's contest is done", tostring(why))
end

-- ---- the catch's save fails: tried three times, the catch still stands
do
    local e = fresh({catchAt = 1, saveFails = true})
    local res, how = e.M.trip({})
    -- (the save at the officer failed too: a plain contest, and it caught)
    check("catch, no save: caught all the same", res == true and how == "caught", tostring(how))
    check("catch, no save: once at the officer, three times after", e.saveCalls == 4 and e.saves == 0 and e.resets == 0, e.saveCalls)
    check("catch, no save: said", e.said("Couldn't save after the catch, try 3 of 3"))
end

-- ---- no save at the officer: one plain contest, never a reset
do
    local e = fresh({saveFails = true})
    local M = e.M
    local res, how = M.trip({})
    check("no save: one plain contest", res == true and how == "no luck" and e.contests == 1 and e.enters == 1, e.contests)
    check("no save: never a reset", e.resets == 0 and e.saves == 0)
    check("no save: said", e.said("Couldn't save at the officer: the START menu didn't open - one plain contest today, no resets."))
    check("no save: the day's contest is done", M.done_today() == true and M.due() == false)
end

-- ---- the reset fails: no more rounds today
do
    local e = fresh({resetFails = true})
    local M = e.M
    local res, how = M.trip({})
    check("reset fails: ends as a plain contest", res == true and how == "no luck", tostring(res) .. " " .. tostring(how))
    check("reset fails: one round, one try", e.contests == 1 and e.resets == 1 and e.enters == 1, e.contests)
    check("reset fails: said", e.said("The reset after the round didn't work: the game didn't reset - no more rounds today."))
    check("reset fails: today's hours count as used", M.hours_left() <= 0, M.hours_left())
    check("reset fails: not due again", M.due() == false)
end

-- ---- the hours at 0, or no reset module: the one contest a day, as before
do
    local e = fresh({hours = 0})
    local M = e.M
    check("hours 0: resets off", M.resets_on() == false)
    local res, how = M.trip({})
    check("hours 0: one plain contest", res == true and how == "no luck" and e.contests == 1, e.contests)
    check("hours 0: the reset module never called", e.saveCalls == 0 and e.resets == 0, e.saveCalls + e.resets)
    check("hours 0: done for the day", M.done_today() == true and select(2, M.due()) == "today's contest is done")
    e = fresh({hours = 0, catchAt = 1})
    res, how = e.M.trip({})
    check("hours 0: a catch isn't saved by the contest", res == true and how == "caught" and e.saveCalls == 0, e.saveCalls)
    e = fresh({soft = false})
    check("no module: resets off", e.M.resets_on() == false)
    res, how = e.M.trip({})
    check("no module: one plain contest", res == true and how == "no luck" and e.contests == 1, e.contests)
    check("no module: due says done, not hours", select(2, e.M.due()) == "today's contest is done")
end

-- ---- the Stop button between rounds; the day turning between rounds
do
    local e = fresh({stopAfter = 2})
    local res, how = e.M.trip({})
    check("stop: stopped after the second round", res == false and how == "stopped" and e.contests == 2 and e.resets == 2, tostring(how))
    e = fresh({enterFailsAt = 3})
    res, how = e.M.trip({})
    check("day turned: the officer's no after two rounds ends it quietly", res == true and how == "no luck" and e.contests == 2, tostring(how))
    e = fresh({enterFailsAt = 1})
    res, how = e.M.trip({})
    check("never got in: the reason passed on", res == false and how == "no contest today" and e.contests == 0 and e.resets == 0, tostring(how))
end

-- ---- a contest under way as the bot starts: played out plain, no reset
do
    local e = fresh({running = true})
    local M = e.M
    check("pickup: due because it's running", M.due() == true)
    local res, how = M.trip({})
    check("pickup: played to its end", res == true and how == "no luck" and e.contests == 1 and e.enters == 0, tostring(how))
    check("pickup: no save, no reset", e.saveCalls == 0 and e.resets == 0)
    check("pickup: said", e.said("A contest is under way - picking it up."))
    check("pickup: done for the day", M.done_today() == true)
end

-- ---- when a round counts as ended by the game
do
    local e = fresh()
    local M, A = e.M, e.A
    local over = M._round_over
    e.timer(true); e.map = M.MAP
    e.ram[A.minsLeft], e.ram[A.minsLeft + 1] = 12, 30
    check("over: not with time left", over() == false)
    e.script = true
    check("over: a script with time left (a phone call) isn't the end", over() == false)
    e.ram[A.minsLeft], e.ram[A.minsLeft + 1] = 0, 5
    check("over: not in the last seconds", over() == false)
    e.ram[A.minsLeft + 1] = 0
    check("over: the time-up scene", over() == true)
    e.battle = true
    check("over: never during a battle", over() == false)
    e.battle, e.script = false, false
    check("over: no time left but no scene yet", over() == false)
    e.map = "10:17"
    check("over: walked to the gate", over() == true)
    e.map = M.MAP; e.timer(false)
    check("over: the timer flag gone", over() == true)
end

if #fails == 0 then return "OK " .. checks .. " checks" end
return #fails .. " of " .. checks .. " FAILED:\n  " .. table.concat(fails, "\n  ")
