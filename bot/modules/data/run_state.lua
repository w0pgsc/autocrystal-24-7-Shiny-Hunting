-- run_state.lua (lives in modules/data/)
-- What the bot is meant to be doing, in a file that the watchdog
-- (watchdog.ps1 next to start_dev.bat) reads.
--
-- logs/run_state.txt holds one word, then the time:
--   idle     the launcher is open and Start isn't pressed
--   running  from Start until the Stop button, including the bot's own
--            restarts. Written again every BEAT seconds as a heartbeat:
--            the file's age says whether BizHawk still runs frames.
--   stopped  after the Stop button
--   closed   this script was stopped (event.onexit - from the Lua
--            Console). onexit does NOT fire when BizHawk itself is
--            closed (measured 2026-12-02); the watchdog tells that from
--            BizHawk's settings file, which a normal close writes.
-- If BizHawk is gone without having saved its settings, or its heartbeat
-- is stale, while the file still says "running", it was killed, crashed
-- or froze. The watchdog then starts it again from the newest autosave.
--
-- logs/autostart.txt is written by the watchdog just before such a
-- restart. The launcher takes it once (and deletes it), then presses
-- Start by itself when the ROM is in.
local M = {}

M.BEAT = 60            -- (seconds between heartbeats while "running")
M.path = nil           -- (nil: off - tests, or no logs folder)
M.autostartPath = nil
M.state = nil
local lastBeat = 0

local function write(state, now)
    if not M.path then return false end
    local f = io.open(M.path, "w")
    if not f then return false end
    f:write(state, " ", os.date("%Y-%m-%d %H:%M:%S", now), "\n")
    f:close()
    return true
end

function M.setup(path, autostartPath)
    M.path, M.autostartPath, M.state, lastBeat = path, autostartPath, nil, 0
end

-- The state, written now.
function M.set(state, now)
    now = now or os.time()
    M.state = state
    lastBeat = now
    return write(state, now)
end

-- Each frame (cheap): while "running", the file is written again every
-- BEAT seconds.
function M.beat(now)
    if M.state ~= "running" then return false end
    now = now or os.time()
    if now - lastBeat < M.BEAT then return false end
    lastBeat = now
    return write("running", now)
end

-- Once when Start should be pressed by itself: "watchdog" (its restart) or
-- "start". The file is gone afterwards, so a later start by hand
-- never starts on its own. false: none.
function M.take_autostart()
    if not M.autostartPath then return false end
    local f = io.open(M.autostartPath, "r")
    if not f then return false end
    local text = f:read("a") or ""
    f:close()
    os.remove(M.autostartPath)
    return text:match("^%s*start") and "start" or "watchdog"
end

return M
