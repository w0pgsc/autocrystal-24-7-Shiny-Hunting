-- frame_budget.lua (lives in data/)
-- No stutter on the stream: the
-- bot's long thinking - a route search across the whole map, the hunt's
-- plans - lets a frame pass whenever it has run M.BUDGET seconds since the
-- last one, so the game keeps its 59.73 frames a second and the character
-- just stands still a moment. The replays measured up to 2 s frozen in one
-- route search (Goldenrod, 2026-11-20).
--
-- M.check() in a hot loop (cheap: one clock read). Off until play turns it
-- on (M.enabled) - the offline tests have no emulator. M.mark() is called
-- at every frame's end (play registers it), so the budget counts only the
-- bot's own time since the last frame.
--
-- Standing still to think is the exception: every plan is made ahead of need by a background
-- coroutine (data/warmup.lua) that M.check() only yields - M.worker. Those
-- coroutines get what is left of each frame's budget right before the frame
-- advances, wherever the bot advances one (M.idle, the wrapped
-- emu.frameadvance): walking, text, menus. A frame that M.check() still has
-- to let pass on the main thread is thinking on the spot - written to
-- logs/standstill.txt as an "UNPLANNED" line with what was planned and who
-- asked, so it can be found and planned ahead too.

local M = {}

M.BUDGET = 0.003          -- leave room for emulation and drawing (~13 ms on the VPS)
M.enabled = false
-- The frame the main thread is in: a new number each time one has been
-- advanced, nil while the emulator runs one (hooks and frame-end jobs see
-- nil) and while the budget is off. data/game_state.lua keeps the blocks of
-- RAM it read for as long as this number stands.
M.tick = nil
local ticks = 0
M.passed = 0              -- frames let pass (for the log / tests)
-- (the walker's held way through to the next pace: a frame let pass right
-- after a step lands keeps pressing it, else the player stops and turns in
-- place - review, 2026-11-20. Only on that one frame.)
M.hold, M.holdFrame = nil, nil
-- idle(): the background plans' slice (data/warmup.lua's pump), called
-- with what's left of the frame's budget before each frame advances.
M.idle = nil
-- Thinking on the spot, counted (the benchmark, the replays): streaks that
-- got an UNPLANNED line, their frames, and the last lines written.
M.unplanned = {lines = 0, frames = 0}
M.notes = {}

-- NLua exposes the host's monotonic, high-resolution timer through luanet.
-- Restricted hosts may hide the CLR bridge.
local function timer()
    -- (Linux: os.clock - fine enough there, and a look costs 1.5 us; through
    -- luanet it was 9 us, and M.check() looks at every tile of a search)
    if package.config:sub(1, 1) == "/" then
        print("Frame budget clock: os.clock")
        return os.clock
    end
    local ok, stopwatch = pcall(function()
        pcall(luanet.load_assembly, "System")
        return luanet.import_type("System.Diagnostics.Stopwatch").StartNew()
    end)
    if ok and stopwatch then
        print("Frame budget clock: Stopwatch")
        return function() return stopwatch.Elapsed.TotalSeconds end
    end
    print("Frame budget clock: os.clock")
    return os.clock
end
local clock = timer()
local last = clock()
M.STREAK_NOTE = 15
-- A streak of this many frames or more gets its UNPLANNED line (one frame
-- alone is a slice that ran a moment over, not a stand).
M.UNPLANNED_FRAMES = 2
local streak, lastPass = 0, -10

local trace, counts
-- Accumulate adjacent planner calls until the existing standstill ends.
-- Exclusive time: pause parents during nested calls and exclude emulation.
local plan, since
local function charge(now)
    local phase = M.phase
    if phase then phase.seconds = phase.seconds + now - since end
    since = now
end

function M.profile(name, fn, label)
    return function(...)
        if not M.enabled or M.quiet or M.worker or not (emu and emu.framecount) then return fn(...) end
        local now = clock()
        charge(now)
        plan = plan or {order = {}, last = emu.framecount()}
        local phase = plan[name]
        if not phase then
            phase = {moves=0, seconds=0, frames=0, calls=0}
            plan[name] = phase
            plan.order[#plan.order + 1] = name
        end
        if label then plan.label = label(...) or plan.label end
        phase.calls = phase.calls + 1
        local parent = M.phase
        M.phase = phase
        local result = table.pack(pcall(fn, ...))
        charge(clock())
        M.phase = parent
        plan.last = emu.framecount()
        if not result[1] then error(result[2], 0) end
        return table.unpack(result, 2, result.n)
    end
end

-- The planner calls of this stand, if any took frames: "plan A->B: route
-- x5 4506 moves/1338 ms/376f".
local function summary()
    local parts, frames = {}, 0
    for _, name in ipairs(plan.order) do
        local p = plan[name]
        frames = frames + p.frames
        parts[#parts+1] = string.format("%s x%d %d moves/%.0f ms/%df", name, p.calls, p.moves, p.seconds*1000, p.frames)
    end
    if frames > 0 then
        return string.format("plan %s: %s", plan.label or "hunt", table.concat(parts, ", "))
    end
end

local function append(name, line, most)
    local okP, path = pcall(function() return require("data.paths").log_path(name) end)
    if not okP or not path then return end
    local f = io.open(path, "ab")
    if not f then return end
    if f:seek("end") + #line >= (most or 200000) then
        f:close()
        f = io.open(path, "wb")
        if not f then return end
    end
    f:write(line)
    f:close()
end
local function write(line)
    local u = M.unplanned
    u.lines = u.lines + 1
    M.notes[#M.notes + 1] = line
    if #M.notes > 40 then table.remove(M.notes, 1) end
    append("standstill.txt", line)
end

-- Late frames: the bot's own
-- work of one frame over M.LATE seconds of CPU time leaves the emulator too
-- little of its 16.7 ms. Each gets a line in logs/late_frames.txt - the
-- background slices that ran past their share (from which look at the clock
-- to which), the frame-end jobs (bot/launcher.lua) and who advanced it.
M.LATE, M.LATE_PART = 0.009, 0.0045
local cpu = os.clock
local lateFrom, lateParts = nil, nil
M.frameEnd = 0             -- seconds the last frame-end jobs took (bot/launcher.lua)
local lookedAt = setmetatable({}, {__mode = "k"})
function M.part(name, seconds)
    if seconds < M.LATE_PART then return end
    lateParts = lateParts or {}
    lateParts[#lateParts + 1] = string.format("%s %.1f ms", name, seconds * 1000)
end
-- The main thread's own work, section by section: the time since the last
-- lap (or the frame's start) goes by `name` when it's worth naming.
M.LATE_LAP = 0.001
local lapAt = 0
function M.lap(name)
    if M.worker then return end
    local now = cpu()
    if now - lapAt >= M.LATE_LAP then
        lateParts = lateParts or {}
        lateParts[#lateParts + 1] = string.format("%s %.1f", name, (now - lapAt) * 1000)
    end
    lapAt = now
end
-- Seconds of this frame the bot's own work has used so far (its frame-end
-- jobs along with it). 0 while nobody measures.
function M.spent()
    return lateFrom and cpu() - lateFrom + (M.frameEnd or 0) or 0
end
-- A frame whose frame-end jobs took long already (the overlay's feed: 5-14 ms
-- on the VPS, every few seconds): the background plans leave this one out -
-- never two in a row, they have to get on.
M.BUSY = 0.004
local skipped = -10
function M.busy()
    if (M.frameEnd or 0) < M.BUSY or ticks == skipped + 1 then return false end
    skipped = ticks
    return true
end
-- A background coroutine's slice: coroutine.resume, timed.
function M.resume(co, name)
    local from, before = lookedAt[co], cpu()
    M.worker = co
    local r = table.pack(coroutine.resume(co))
    M.worker = nil
    local took = cpu() - before
    if took >= M.LATE_PART then
        local to = coroutine.status(co) == "dead" and "its end"
            or debug.traceback(co, "", 1):gsub("%s*stack traceback:%s*", ""):gsub("\n%s*", " < "):sub(1, 400)
        M.part("slice of " .. tostring(name or "?") .. ": " .. tostring(from or "its start") .. " -> " .. to, took)
    end
    return table.unpack(r, 1, r.n)
end
local function late_check(idleTook)
    local now = cpu()
    local took = lateFrom and now - lateFrom + (M.frameEnd or 0) or 0
    if took >= M.LATE then
        append("late_frames.txt", string.format("%s frame %d: %.1f ms, background %.1f - %s - %s\n", os.date("%Y-%m-%d %H:%M:%S"),
            emu.framecount(), took * 1000, idleTook * 1000, lateParts and table.concat(lateParts, "; ") or "no long part",
            debug.traceback("", 3):gsub("%s*stack traceback:%s*", ""):gsub("\n%s*", " < "):sub(1, 500)), 2000000)
    end
    lateFrom, lateParts, M.frameEnd = nil, nil, 0
end

-- One line for thinking done on the spot: "UNPLANNED <when> <n> frames
-- standing - <what> - began in <who asked>". what: the planner's own
-- account, or the caller's words.
function M.note_unplanned(frames, what, who)
    M.unplanned.frames = M.unplanned.frames + frames
    pcall(write, string.format("UNPLANNED %s %d frames standing - %s - began in %s\n", os.date("%Y-%m-%d %H:%M:%S"),
        frames, tostring(what), tostring(who or "unknown")))
end

local function record()
    local names = {}
    -- Lua 5.4 also labels named frames as locals, fields or upvalues.
    local fallback = {}
    for kind, name in trace:gmatch(": in (%w+) ([^\r\n]+)") do
        if kind == "function" then
            names[#names + 1] = name
            if #names == 2 then break end
        elseif name:sub(1, 1) == "'" then
            fallback[#fallback + 1] = name
        end
    end
    for _, name in ipairs(fallback) do
        if #names == 2 then break end
        names[#names + 1] = name
    end
    local top = {}
    for name in pairs(counts) do top[#top + 1] = name end
    table.sort(top, function(a, b)
        if counts[a] == counts[b] then return a < b end
        return counts[a] > counts[b]
    end)
    local mostly = {}
    for i = 1, math.min(3, #top) do
        mostly[i] = string.format("%s (%d)", top[i], counts[top[i]])
    end
    local what = "mostly in " .. table.concat(mostly, ", ")
    local planned = plan and summary()
    if planned then what = planned .. " - " .. what end
    M.note_unplanned(streak, what, #names > 0 and table.concat(names, " -> ") or "unknown")
end

local function finish()
    if M.quiet then return end
    if streak >= M.UNPLANNED_FRAMES then pcall(record) end
    plan = nil
    streak, trace, counts = 0, nil, nil
end

function M.mark()
    -- (a frame has run: the wrapper names the next one - or, should it ever
    -- be off emu.frameadvance, nobody: RAM is read byte by byte again)
    M.tick = nil
    if M.quiet then return end
    if plan and not M.phase and streak == 0 and emu.framecount() - plan.last > 2 then plan = nil end
    -- Use the same two-frame tolerance as check, even if no more checks pass.
    if not M.phase and streak > 0 and emu.framecount and emu.framecount() - lastPass > 2 then finish() end
    last = clock()
end

-- M.reserve: seconds of the budget kept back (a slice taken on the main
-- thread right before its own work for the frame - the hunt's thinking
-- before the pace it then starts).
function M.exhausted()
    return M.enabled and clock() - last >= M.BUDGET - (M.reserve or 0)
end

-- The frame's budget left for the background plans, in seconds.
function M.left()
    return M.BUDGET - (clock() - last)
end

function M.check()
    if not M.exhausted() then return end
    if M.worker and coroutine.running() == M.worker then
        local at = debug.getinfo(2, "Sl")
        lookedAt[M.worker] = at and (at.short_src:match("[^/\\]+$") .. ":" .. at.currentline)
        coroutine.yield()
        return
    end
    M.passed = M.passed + 1
    if not M.quiet then
        local f = emu.framecount and emu.framecount() or 0
        if not M.phase and streak > 0 and f - lastPass > 2 then finish() end
        if streak == 0 then trace, counts = debug.traceback("", 2), {} end
        local caller = debug.getinfo(2, "Sn")
        local name = caller and (caller.name or (caller.short_src .. ":" .. caller.linedefined)) or "unknown"
        counts[name] = (counts[name] or 0) + 1
        streak = streak + 1
        lastPass = f
        if streak == M.STREAK_NOTE and AutocrystalProfiler and AutocrystalProfiler.note then
            pcall(AutocrystalProfiler.note, string.format("!! long think: %d frames let pass in a row at %s - %s", streak, os.date("%H:%M:%S"),
                (debug.traceback("", 2) or ""):gsub("\n%s*", " | "):sub(1, 700)))
        end
    end
    if M.hold and emu.framecount and emu.framecount() == M.holdFrame and joypad and joypad.set ~= nil then joypad.set({[M.hold] = true}) end
    M.hold = nil
    if M.phase then
        charge(clock())
        M.phase.frames = M.phase.frames + 1
    end
    emu.frameadvance()
    last = clock()
    since = last
end

-- The background plans' share of every frame: emu.frameadvance wrapped, so
-- wherever the bot advances a frame - a step, a text box, a menu - what's
-- left of that frame's budget goes to M.idle first. Never from inside a
-- background coroutine: it must not advance a frame itself (BizHawk
-- resumes the script, not the coroutine) - that's an error here, caught by
-- whoever resumed it. Listed with data/guard.lua's wrappers, so a guard
-- started later (a script restart) unwraps this one too.
local wrapper, pumping = nil, false
local function install()
    if not (emu and emu.frameadvance ~= nil) or emu.frameadvance == wrapper then return end
    local inner = emu.frameadvance
    wrapper = function()
        -- (BizHawk runs the script itself as a coroutine: only M.worker tells)
        if M.worker then
            if coroutine.running() == M.worker then error("emu.frameadvance inside a background plan", 2) end
            return inner()
        end
        -- (idle itself looks at the clock - only once it has something to
        -- do: a look isn't free, and most frames there's nothing)
        local idle, before = M.idle, cpu()
        if idle and M.enabled and not pumping and not M.busy() then
            pumping = true
            local ok, err = pcall(idle)
            pumping = false
            if not ok and err ~= M.idleError then
                M.idleError = err
                print("Background plans: " .. tostring(err))
            end
        end
        if M.enabled then pcall(late_check, cpu() - before) end
        M.tick = nil
        inner()
        if M.enabled then ticks = ticks + 1; M.tick = ticks end
        lateFrom = cpu()
        lapAt = lateFrom
    end
    _G.AutocrystalGuardWrappers = _G.AutocrystalGuardWrappers or setmetatable({}, {__mode = "k"})
    _G.AutocrystalGuardWrappers[wrapper] = inner
    emu.frameadvance = wrapper
end
local function uninstall()
    if wrapper and emu and emu.frameadvance == wrapper then
        emu.frameadvance = _G.AutocrystalGuardWrappers and _G.AutocrystalGuardWrappers[wrapper] or emu.frameadvance
    end
    wrapper = nil
end

-- On, with the frame-end mark (BizHawk's event.onframeend - once).
local registered = false
function M.start()
    M.quiet = false
    M.enabled = true
    last = clock()
    if not registered and event and event.onframeend then
        registered = pcall(event.onframeend, M.mark, "autocrystal frame budget") and true or false
    end
    pcall(install)
end
function M.stop()
    M.enabled = false
    M.tick = nil
    finish()
    pcall(uninstall)
end

return M
