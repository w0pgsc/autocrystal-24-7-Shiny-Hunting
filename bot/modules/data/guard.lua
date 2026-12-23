-- guard.lua (lives in modules/data/)
-- The never-stuck guard: around every frame the bot advances, it watches for real
-- progress - where the player is, a battle starting or ending, any HP, the
-- money, the balls and items, the party size - and every NEW log line (the
-- same lines again and again are no progress: the 17:48 ball loop said one
-- line 100 times). With none for M.STALL_FRAMES (10 game minutes) it raises
-- "STALL: ..." from the frame advance, out of whatever routine is running,
-- and keeps raising it at every frame until M.reset() - an inner pcall that
-- swallows it gets it again on its next frame. data/supervisor.lua catches
-- it, recovers (data/recover.lua) and runs the bot again.
--
--   M.start(read8)  wrap emu.frameadvance (read8(addr) -> byte, System Bus)
--   M.stop()        the real frame advance back
--   M.note(line)    a log line: progress if it's new
--   M.alive()       a wait made on purpose (bounded by itself): progress
--   M.reset()       no stall, the clock from now (before each run/recovery)
--   M.stalled       true once it fired, till M.reset()

local M = {}

M.STALL_FRAMES = 10 * 60 * 60     -- 10 game minutes at 60 frames a second
M.SAMPLE = 120                    -- frames between looks at the game
M.RECENT = 40                     -- a line is "new" when it isn't one of the last this many

local real = nil
local read = nil
local last, lastChange, lastLook = nil, 0, 0
local recentLines, recentAt = {}, 1
M.stalled = false
M.why = nil

-- What counts as the game moving on (wram, pokecrystal.sym):
-- map group/number, x, y; the battle mode; the party count; money (3);
-- balls and items in the bag (counts); each party Pokemon's HP; the wild /
-- enemy one's HP.
local ADDRS = {0xDCB5, 0xDCB6, 0xDCB8, 0xDCB7, 0xD22D, 0xDCD7, 0xD84E, 0xD84F, 0xD850, 0xD8D7, 0xD892, 0xD216, 0xD217}
for i = 0, 5 do ADDRS[#ADDRS + 1] = 0xDCDF + i * 0x30 + 0x22; ADDRS[#ADDRS + 1] = 0xDCDF + i * 0x30 + 0x23 end
for i = 0, 11 do ADDRS[#ADDRS + 1] = 0xD8D9 + 2 * i end          -- (each ball stack's count)

function M.signature()
    if not read then return "" end
    local t = {}
    -- (Gold/Silver: the addresses above are Crystal's - moved through
    -- data/game_state.lua's gs_where like every other read; the raw read
    -- watched the wrong bytes there. The Gold run, 2026-12-12: 4 STALLs
    -- while Golbat beat one Unown after another on the same lines)
    local S = package.loaded["data.game_state"]
    local tr = type(S) == "table" and S.gs_where or nil
    for i, a in ipairs(ADDRS) do
        if tr then a = tr(a) end
        local ok, v = false, nil
        if a then ok, v = pcall(read, a) end
        t[i] = ok and v or -1
    end
    return table.concat(t, ",")
end

local function now() return emu.framecount() end

-- The other way to be stuck: Lua running on WITHOUT a frame (a loop that
-- never calls emu.frameadvance - nothing above can see it, BizHawk just
-- hangs; the replay, 2026-11-16: a battle fixture's BizHawk still running
-- after 600 s). A count hook: every M.HANG_COUNT instructions it looks at
-- the frame counter; M.HANG_LIMIT looks in a row on the same frame (5e9
-- instructions - many seconds; a frame of the bot is far under a million)
-- raise "HANG: " with where it was (the traceback). Off while the profiler
-- (data/profiler.lua) has the hook.
M.HANG_COUNT = 1000000
M.HANG_LIMIT = 5000
local hookOn, hookFrame, hookTicks = false, -1, 0
M.hung = nil
local function hang_hook()
    local f = emu.framecount()
    if f ~= hookFrame then hookFrame, hookTicks = f, 0; return end
    hookTicks = hookTicks + 1
    if hookTicks >= M.HANG_LIMIT then
        hookTicks = M.HANG_LIMIT - 50          -- (again soon: an inner pcall that swallows it gets it again)
        M.hung = debug.traceback(string.format("HANG: the bot ran %.1f billion Lua steps without a single frame", M.HANG_LIMIT * M.HANG_COUNT / 1e9), 2)
        error(M.hung, 0)
    end
end
local function hook_on()
    if hookOn or _G.AutocrystalProfiler or not (debug and debug.sethook) then return end
    hookFrame, hookTicks = -1, 0
    if pcall(debug.sethook, hang_hook, "", M.HANG_COUNT) then hookOn = true end
end
local function hook_off()
    if hookOn then pcall(debug.sethook); hookOn = false end
end

function M.reset()
    M.stalled, M.why = false, nil
    lastChange, lastLook = now(), now()
    last = M.signature()
end

-- A wait made on purpose (the time of day to change, the contest's clock):
-- progress, though nothing changes. Only for waits with an end of their own
-- - a wait that might never end stays un-noted so the guard can catch it.
function M.alive()
    lastChange = now()
end

function M.note(line)
    line = tostring(line or "")
    for _, l in ipairs(recentLines) do if l == line then return end end
    recentLines[recentAt] = line
    recentAt = recentAt % M.RECENT + 1
    lastChange = now()
end

local function check()
    if M.stalled then error("STALL: " .. tostring(M.why), 0) end
    local f = now()
    -- (only with WRAM bank 1 switched in - rSVBK, 0 counts as 1: the bytes
    -- at $D000-$DFFF read through the System Bus are another bank's
    -- otherwise. The stock-take run, 2026-12-05: a battle's party menu
    -- swapped banks 1 and 6, every other sample "changed", and the bot
    -- pressed the SWITCH box for 11 minutes with no STALL.)
    if f - lastLook >= M.SAMPLE then
        local okB, svbk = pcall(read, 0xFF70)
        if not okB or (svbk & 0x07) <= 1 then
            lastLook = f
            local sig = M.signature()
            if sig ~= last then last, lastChange = sig, f end
        end
    end
    if f - lastChange >= M.STALL_FRAMES then
        M.stalled = true
        M.why = string.format("nothing changed in the game for %d game minutes (and no new log line)", math.floor(M.STALL_FRAMES / 3600 + 0.5))
        -- (where it was stuck: the bot's own files and lines on the stack -
        -- the Gold run's League stalls, 2026-12-13, said nothing else)
        local okT, tb = pcall(debug.traceback, "", 2)
        if okT and tb then
            local at = {}
            for file, line in tb:gmatch("([%w_]+)%.lua:(%d+):") do
                if file ~= "guard" and #at < 8 then at[#at + 1] = file .. ":" .. line end
            end
            if #at > 0 then M.why = M.why .. " - at " .. table.concat(at, " < ") end
        end
        error("STALL: " .. M.why, 0)
    end
end

-- Every wrapper this module ever put on emu.frameadvance -> what it wraps,
-- kept in a global: BizHawk keeps the Lua state across script restarts,
-- and the launcher loads this module fresh - a run stopped mid-way leaves
-- the OLD wrapper on (its old clock would stall forever). Unwrapped here.
_G.AutocrystalGuardWrappers = _G.AutocrystalGuardWrappers or setmetatable({}, {__mode = "k"})
local WRAPPERS = _G.AutocrystalGuardWrappers

function M.start(read8)
    read = read8
    if not real then
        local cur = emu.frameadvance
        while WRAPPERS[cur] do cur = WRAPPERS[cur] end
        real = cur
        local wrap = function()
            check()
            return real()
        end
        WRAPPERS[wrap] = real
        emu.frameadvance = wrap
    end
    hook_on()
    M.reset()
end

function M.stop()
    hook_off()
    if real then emu.frameadvance = real; real = nil end
    M.stalled = false
end

return M
