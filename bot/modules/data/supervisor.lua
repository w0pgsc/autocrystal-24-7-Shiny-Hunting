-- supervisor.lua (lives in modules/data/)
-- Runs the bot (play.lua's M.run) so that it never stays stopped by itself.
-- Whatever ends a run that isn't the Stop button or the end of everything
-- built - a Lua error, the guard's STALL (data/guard.lua), a story step that
-- failed three times, the hunt's recover limit - is followed by a recovery
-- (data/recover.lua), a wait, and the bot run again. The wait doubles with
-- each failure in a row (M.BACKOFF, up to M.BACKOFF_MAX) and starts over
-- once a run has lasted M.GOOD_RUN.
-- A shiny it couldn't catch (no balls, the party and the boxes full - the
-- run stops with the battle up): run from at once and on - no human ever
-- steps in. The bot's own checks are what keep
-- that from happening (balls and box room before any encounter);
-- M.SHINY_WAIT_MINUTES stays for a test, 0 on the stream.
--
--   M.run(o) -> ok, why, summary
--     o.play()           -> ok, why, summary (play.lua's M.run, may error)
--     o.should_stop()    -> true: the Stop button
--     o.say(text)        the log
--     o.read8(addr)      for the guard (System Bus)
--     o.recover(what, ro) nil: data/recover.lua (ro: its options)
--     o.in_battle()      for the shiny wait (nil: game_state's)
--     o.log(text)        the full error text (the log file)
-- Ends that no recovery can fix (M.TERMINAL: not Crystal, every PC box
-- full) are handed back as they are - the launcher's maintenance card says
-- why; review, 2026-11-16.

local M = {}

M.BACKOFF = 30            -- seconds after the first failure
M.BACKOFF_MAX = 600       -- at most this between tries
M.GOOD_RUN = 30 * 60      -- a run this long resets the count
M.SHINY_WAIT_MINUTES = 0
M.TERMINAL = {["not Crystal"] = true, ["box full"] = true}

local function idle(seconds, should_stop)
    for _ = 1, math.floor(seconds * 60) do
        if should_stop and should_stop() then return false end
        emu.frameadvance()
    end
    return true
end

local function short(s)
    s = tostring(s or "?"):gsub("\n.*", "")
    if #s > 160 then s = s:sub(1, 157) .. "..." end
    return s
end

function M.run(o)
    local say = o.say or print
    local stop = o.should_stop or function() return false end
    local Guard = require("data.guard")
    local tries = 0
    if o.read8 then Guard.start(o.read8) end
    local function finish(...)
        Guard.stop()
        return ...
    end
    while true do
        if stop() then return finish(false, "stopped") end
        Guard.reset()
        local t0 = os.time()
        local okRun, ok, why, summary = pcall(o.play)
        if okRun and ok then return finish(true, why, summary) end
        if stop() or (okRun and why == "stopped") then return finish(false, "stopped", summary) end
        if okRun and M.TERMINAL[why] then return finish(false, why, summary) end
        if os.time() - t0 >= M.GOOD_RUN then tries = 0 end
        tries = tries + 1
        local what = okRun and (summary or why) or ok
        if o.log then pcall(o.log, "Supervisor: the run ended - " .. tostring(okRun and ("why: " .. tostring(why) .. "; " .. tostring(summary)) or ("error: " .. tostring(ok)))) end
        -- (a shiny it couldn't catch: yours for a while - nothing pressed;
        -- then, the battle still up, run from - recover's o.runShiny)
        local runShiny = false
        if okRun and why == "shiny" then
            Guard.stop()
            say("A shiny is up and the bot can't catch it - running from it and going on (it shouldn't have got here: the balls and box checks come first).")
            local inBattle = o.in_battle or function() local S = package.loaded["data.game_state"]; return S and S.in_battle() end
            runShiny = true
            for _ = 1, M.SHINY_WAIT_MINUTES * 60 * 60 do
                if stop() then return finish(false, "stopped") end
                if not inBattle() then runShiny = false; break end
                emu.frameadvance()
            end
            if o.read8 then Guard.start(o.read8) end
        end
        local wait = math.min(M.BACKOFF * 2 ^ (tries - 1), M.BACKOFF_MAX)
        say(string.format("Something went wrong - recovering and going on: %s (try %d).", short(what), tries))
        Guard.reset()
        local ro = {say = say, should_stop = stop, runShiny = runShiny}
        local okR, did = pcall(o.recover or function(w, r) return require("data.recover").run(r) end, what, ro)
        say(string.format("(Recovered: %s - the bot starts again in %d s.)", short(okR and did or ("the recovery itself went wrong: " .. tostring(did))), wait))
        -- (the guard off while it waits on purpose - a 10-minute wait is
        -- its own stall limit)
        Guard.stop()
        local goOn = idle(wait, stop)
        if o.read8 then Guard.start(o.read8) end
        if not goOn then return finish(false, "stopped") end
    end
end

return M
