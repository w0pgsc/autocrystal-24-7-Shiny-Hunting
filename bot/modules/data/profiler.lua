-- profiler.lua (lives in modules/data/)
-- Where the frame time goes. Turned on by
-- a file "profile_on.txt" next to launcher.lua; otherwise only the fps watch runs.
--
-- Every REPORT_SECONDS it appends to its file:
--   * frames and fps;
--   * the time inside emu.frameadvance - the emulator, and what BizHawk
--     calls back during the frame: the ROM hooks (each timed, with how many
--     calls and how many were for the right bank) and the frame-end work;
--   * the time between frames - the bot's own Lua - with its busiest lines
--     (sampled every SAMPLE_EVERY Lua instructions).
-- The timing itself costs a little (two clock reads per hook call): the
-- hook numbers are an upper bound.

local M = {}

M.REPORT_SECONDS = 60
M.SAMPLE_EVERY = 20000
M.TOP_LINES = 15

local clock = os.clock
-- The wall clock (Linux: /proc/uptime, 10 ms steps; nil elsewhere): os.clock
-- is CPU time and misses the emulator WAITING - on a call into BizHawk (a
-- window label, a file, a post) - 2026-12-18: the frame rate dipped to 43
-- right after battles while the Lua sampler saw nothing.
local function wall()
    local f = io.open("/proc/uptime", "r")
    if not f then return nil end
    local v = f:read("*n")
    f:close()
    return v
end
M.wall = wall
-- (within one frame: the ROM hooks' time (CPU - pure Lua) and the frame-end
-- jobs' time (wall), so a slow frame says which part was slow)
local frameHooks, frameSections = 0, 0
local file = nil
local started, frames, inside = 0, 0, 0
local hooks = {}        -- name -> {calls, fired, time}
local sections = {}     -- name -> {calls, time}
local lines = {}        -- "source:line" -> samples
local samplesTotal = 0
local inFrame = false
-- Slow spots (2026-12-18: the game's sound dropped 100-250 ms right after
-- each battle - the emulator held up): any stretch of the bot's own Lua
-- between two frames longer than M.SLOW_GAP, or a frame itself longer than
-- M.SLOW_FRAME, is written down at once with the lines sampled in it and
-- where the frame advance was called from.
M.SLOW_GAP, M.SLOW_FRAME, M.SLOW_SECTION = 0.05, 0.05, 0.03     -- (wall clock)
-- (os.clock is the process's CPU time, not the wall clock - it doesn't see
-- the emulator waiting; the real speed: BizHawk's own frame rate, below.)
local gapLines, lastFrameEnd = {}, nil     -- (lastFrameEnd: wall clock)
-- The real frame rate (client.get_approx_framerate - wall clock), looked at
-- every M.FPS_EVERY frames; under M.FPS_LOW it's written down at once (the
-- music pitched down for half a second while picking a ball, 2026-12-18 -
-- the game ran slow for a moment).
M.FPS_EVERY, M.FPS_LOW = 30, 57
local fpsFrames = 0
-- (and with a dip, the bot's busiest Lua lines of the last 2 s - sampled as
-- for the report, kept per half second)
local recent, recentNow = {}, {}
local lastReport = 0

local function reset()
    started, frames, inside = clock(), 0, 0
    -- (in place: each wrapped hook keeps its own entry)
    for _, h in pairs(hooks) do h.calls, h.fired, h.time = 0, 0, 0 end
    sections, lines, samplesTotal = {}, {}, 0
end

local function write(text)
    if not file then return end
    local f = io.open(file, "a")
    if not f then return end
    if f:seek("end") + #text + 1 >= 200000 then
        f:close()
        f = io.open(file, "w")
        if not f then return end
    end
    f:write(text, "\n")
    f:close()
end

-- A line into the report file (for other modules' own slow notes).
function M.note(text) write(text) end

-- A ROM hook's callback, timed: calls (every time the CPU ran that address,
-- in any bank) and the time in it.
function M.wrap_hook(name, fn)
    local h = hooks[name] or {calls = 0, fired = 0, time = 0}
    hooks[name] = h
    return function(...)
        local t = clock()
        h.calls = h.calls + 1
        fn(...)
        local d = clock() - t
        h.time = h.time + d
        frameHooks = frameHooks + d
    end
end
-- The hook's own action (the right bank): how often it really fired.
function M.count_fire(name, fn)
    return function(...)
        local h = hooks[name]
        if h then h.fired = h.fired + 1 end
        return fn(...)
    end
end
-- Any other function, timed under a name.
function M.timed(name, fn)
    return function(...)
        local sct = sections[name] or {calls = 0, time = 0}
        sections[name] = sct
        local t, w0 = clock(), wall()
        sct.calls = sct.calls + 1
        local r = table.pack(fn(...))
        sct.time = sct.time + (clock() - t)
        local w1 = w0 and wall()
        if w1 then frameSections = frameSections + (w1 - w0) end
        if w1 and w1 - w0 >= M.SLOW_SECTION then
            write(string.format("!! slow %s: %.0f ms (wall) at %s", name, (w1 - w0) * 1000, os.date("%H:%M:%S")))
        end
        return table.unpack(r, 1, r.n)
    end
end

local function ms(x) return string.format("%.1f", x * 1000) end

function M.report()
    local wall = clock() - started
    if wall <= 0 or frames == 0 then return end
    local hookTime, hookCalls = 0, 0
    for _, h in pairs(hooks) do hookTime, hookCalls = hookTime + h.time, hookCalls + h.calls end
    local secTime = 0
    for _, sct in pairs(sections) do secTime = secTime + sct.time end
    local core = inside - hookTime - secTime
    local script = wall - inside
    local out = {}
    out[#out + 1] = string.format("== %s - %.0f s, %d frames, %.0f fps (%.1fx); per frame %s ms",
        os.date("%Y-%m-%d %H:%M:%S"), wall, frames, frames / wall, frames / wall / 59.73, ms(wall / frames))
    out[#out + 1] = string.format("   emulator + drawing %5.1f%%  (%s ms/frame)", 100 * core / wall, ms(core / frames))
    out[#out + 1] = string.format("   ROM hooks          %5.1f%%  (%s ms/frame, %d calls/frame)", 100 * hookTime / wall, ms(hookTime / frames), math.floor(hookCalls / frames + 0.5))
    out[#out + 1] = string.format("   frame-end work     %5.1f%%  (%s ms/frame)", 100 * secTime / wall, ms(secTime / frames))
    out[#out + 1] = string.format("   bot Lua            %5.1f%%  (%s ms/frame)", 100 * script / wall, ms(script / frames))
    -- (how many ROM hooks BizHawk has right now - data/memory.lua's groups)
    local okM, Mem = pcall(require, "data.memory")
    if okM and type(Mem) == "table" and Mem.CountHooks then
        local on, all = Mem.CountHooks()
        out[#out + 1] = string.format("   ROM hooks registered now: %d of %d", on, all)
    end
    local hs = {}
    for name, h in pairs(hooks) do if h.calls > 0 then hs[#hs + 1] = {name, h} end end
    table.sort(hs, function(a, b) return a[2].time > b[2].time end)
    if #hs > 0 then out[#out + 1] = "   hooks, busiest first (calls, for the right bank, time):" end
    for i = 1, math.min(#hs, 25) do
        local name, h = hs[i][1], hs[i][2]
        out[#out + 1] = string.format("     %-34s %9d %7d %8s ms", name, h.calls, h.fired, ms(h.time))
    end
    for name, sct in pairs(sections) do
        out[#out + 1] = string.format("   section %-30s %8d calls %8s ms", name, sct.calls, ms(sct.time))
    end
    local ls = {}
    for k, n in pairs(lines) do ls[#ls + 1] = {k, n} end
    table.sort(ls, function(a, b) return a[2] > b[2] end)
    if samplesTotal > 0 then out[#out + 1] = string.format("   busiest Lua lines (%d samples):", samplesTotal) end
    for i = 1, math.min(#ls, M.TOP_LINES) do
        out[#out + 1] = string.format("     %5.1f%%  %s", 100 * ls[i][2] / samplesTotal, ls[i][1])
    end
    write(table.concat(out, "\n"))
end

-- Called around every frame (the wrapped emu.frameadvance).
local function after_frame()
    frames = frames + 1
    local now = clock()
    if now - lastReport >= M.REPORT_SECONDS then
        if lastReport > 0 then pcall(M.report) end
        lastReport = now
        reset()
    end
end

-- Keep the lightweight watch independent of the hook and section timers.
function M.watch(path)
    file = path
    local orig = AutocrystalOrigFrameadvance or emu.frameadvance
    AutocrystalOrigFrameadvance = orig
    local remaining = 60
    local dips, low, nextWrite = 0, math.huge, 0
    emu.frameadvance = function(...)
        remaining = remaining - 1
        if remaining == 0 then
            remaining = 60
            if client and client.get_approx_framerate then
                local ok, fps = pcall(client.get_approx_framerate)
                if ok and type(fps) == "number" and fps > 0 and fps < M.FPS_LOW then
                    dips, low = dips + 1, math.min(low, fps)
                end
                local now = os.time()
                if dips > 0 and now >= nextWrite then
                    write(string.format("!! real frame rate %.1f at %s (%d low samples)", low, os.date("%H:%M:%S"), dips))
                    dips, low, nextWrite = 0, math.huge, now + 10
                end
            end
        end
        return orig(...)
    end
end

-- path: the report file. Wraps emu.frameadvance (before anything keeps its
-- own copy of it) and starts the line sampler.
function M.start(path)
    file = path
    write(string.format("== profiler on, %s", os.date("%Y-%m-%d %H:%M:%S")))
    reset()
    lastReport = clock()
    -- (BizHawk keeps globals between script runs: the real one is kept
    -- once, so wrappers never stack - launcher.lua puts it back when off)
    local orig = AutocrystalOrigFrameadvance or emu.frameadvance
    AutocrystalOrigFrameadvance = orig
    local ok = pcall(function()
        emu.frameadvance = function(...)
            local t, w = clock(), wall()
            fpsFrames = fpsFrames + 1
            if fpsFrames >= M.FPS_EVERY then
                fpsFrames = 0
                local okF, fps = pcall(client.get_approx_framerate)
                if okF and type(fps) == "number" and fps > 0 and fps < M.FPS_LOW then
                    local sum = {}
                    for _, b in ipairs(recent) do for k, n in pairs(b) do sum[k] = (sum[k] or 0) + n end end
                    for k, n in pairs(recentNow) do sum[k] = (sum[k] or 0) + n end
                    local ls = {}
                    for k, n in pairs(sum) do ls[#ls + 1] = {k, n} end
                    table.sort(ls, function(a, b) return a[2] > b[2] end)
                    local top = {}
                    for i = 1, math.min(#ls, 10) do top[#top + 1] = ls[i][1] .. " x" .. ls[i][2] end
                    write(string.format("!! real frame rate %.1f at %s - busiest lines of the last 2 s: %s", fps, os.date("%H:%M:%S"), table.concat(top, ", ")))
                end
                recent[#recent + 1] = recentNow
                recentNow = {}
                while #recent > 3 do table.remove(recent, 1) end
            end
            if w and lastFrameEnd and w - lastFrameEnd > M.SLOW_GAP then
                local ls = {}
                for k, n in pairs(gapLines) do ls[#ls + 1] = {k, n} end
                table.sort(ls, function(a, b) return a[2] > b[2] end)
                local top = {}
                for i = 1, math.min(#ls, 8) do top[#top + 1] = ls[i][1] .. " x" .. ls[i][2] end
                -- (and the frame budget's state: on, and frames it let pass so far -
                -- a long gap with it on means a search that doesn't check it)
                local FB = package.loaded["data.frame_budget"]
                local fbText = FB and string.format(" [frame budget %s, %d passed]", FB.enabled and "on" or "OFF", FB.passed or 0) or " [no frame budget]"
                write(string.format("!! slow gap between frames %s ms (wall) at %s%s - Lua lines: %s\n   called from: %s", ms(w - lastFrameEnd),
                    os.date("%H:%M:%S"), fbText, table.concat(top, ", "),
                    (debug.traceback("", 2) or ""):gsub("\n%s*", " | "):sub(1, 900)))
            end
            gapLines = {}
            frameHooks, frameSections = 0, 0
            inFrame = true
            orig(...)
            inFrame = false
            local e, we = clock(), wall()
            if w and we and we - w > M.SLOW_FRAME then
                write(string.format("!! slow frame %s ms (wall) at %s - ROM hooks %s ms, frame-end jobs %s ms, the rest (emulator, drawing, sound) %s ms",
                    ms(we - w), os.date("%H:%M:%S"), ms(frameHooks), ms(frameSections), ms(math.max(0, (we - w) - frameHooks - frameSections))))
            end
            lastFrameEnd = we
            inside = inside + (e - t)
            after_frame()
        end
    end)
    if not ok then write("   (couldn't wrap emu.frameadvance - frame split unknown)") end
    -- (the busiest lines of the bot's own Lua: a sample every SAMPLE_EVERY
    -- instructions, the line running then)
    pcall(debug.sethook, function()
        local info = debug.getinfo(2, "Sl")
        if not info then return end
        local src = (info.short_src or "?"):match("[^/\\]+$") or "?"
        local k = (inFrame and "[in frame] " or "") .. src .. ":" .. tostring(info.currentline)
        lines[k] = (lines[k] or 0) + 1
        if not inFrame then gapLines[k] = (gapLines[k] or 0) + 1 end
        recentNow[k] = (recentNow[k] or 0) + 1
        samplesTotal = samplesTotal + 1
    end, "", M.SAMPLE_EVERY)
end

-- For tests.
M._state = function() return {frames = frames, inside = inside, hooks = hooks, sections = sections, lines = lines} end
M._after_frame = after_frame

return M
