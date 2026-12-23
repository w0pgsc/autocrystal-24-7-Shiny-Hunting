-- warmup.lua (lives in data/)
-- The bot's thinking ahead: every route and plan is worked out before it's needed, in
-- coroutines that data/frame_budget.lua's check() only yields - a slice a
-- frame, from what's left of that frame's budget, while the player walks or
-- the game itself holds it (a text box, a menu, a battle's opening).
--
--   jobs   M.register(name, run, key, sliced): run again whenever key()
--          changes - the plans that must always be there (the hunt's Center,
--          Joey and next-rotation trips from its spot, the PC box read).
--   plans  M.plan(name, fn): once, in order - what a walk needs next (the
--          Mart after the nurse, the way back). M.finish(name) when it's
--          needed NOW and isn't done: the rest on the spot, said as UNPLANNED.
--
-- Slices come from M.pump() - Budget.idle, before every frame the bot
-- advances outside battle - and from M.step() where a battle allows it (the
-- opening of one that's run from, a catch's confirmed texts).
-- Cache inputs stay stable during a battle's waits except when a catch lands.
local Budget = require("data.frame_budget")
Budget.quiet = false
local M = {stats = {runs = 0, seconds = 0, jobs = {}, plans = 0}}
local jobs = {}
local plans = {}
-- gate() -> false: no slices from the pump now (set by the walker: never in
-- a battle - those have M.step at their own safe waits).
M.gate = nil
-- front(): the thinking the bot is waiting for right now (the hunt's round,
-- on its way back from a trip) - its slice first, every frame.
M.front = nil
M.SCAN = 20            -- frames between the pump's looks at the jobs' keys
-- flying: a job is in the middle of its work (current: which one - the
-- pump takes it on from frame to frame without looking at the keys again).
local flying, lastScan, current = false, -1000, nil

function M.register(name, run, key, sliced)
    for i, job in ipairs(jobs) do
        if job.name == name then
            jobs[i] = {name = name, run = run, key = key, sliced = sliced}
            return
        end
    end
    jobs[#jobs + 1] = {name = name, run = run, key = key, sliced = sliced}
end

function M.unregister(name)
    for i, job in ipairs(jobs) do
        if job.name == name then
            if current == job then current = nil end
            table.remove(jobs, i)
            return
        end
    end
end

-- A whole route takes many steps. Keep its input stable while pacing,
-- then reuse its exit from the actual tile when the phone rings.
-- pace() -> the map paced on (nil: not pacing now), the pace's walk
-- options, the Marts' skip list and where the trips are planned from (the
-- spot's own tile - every pace tile is near it).
function M.register_errands(world, state, walker, pace)
    local function key(catching)
        if catching then return end
        local map, _, _, from = pace()
        if not map or state.where().map ~= map then return end
        local stamp = world.route_stamp()
        if stamp then return stamp .. "|" .. map .. (from and ("|" .. from.x .. "," .. from.y) or "") end
    end
    local function register(name, plan)
        M.register(name, function()
            local _, opts, skip, from = pace()
            if not from then
                local w = state.where()
                from = {map = w.map, x = w.x, y = w.y, face = state.facing()}
            end
            plan(from, opts, skip)
        end, key, true)
    end
    register("hunt errands", walker.warm_errands)
    register("Joey", walker.warm_joey)
end

function M.begin_call()
    for _, job in ipairs(jobs) do
        -- A suspended search must finish before the exact-tile refresh.
        if job.name == "Joey" then
            job.done, job.refresh = false, job.thread ~= nil
        end
    end
end

function M.clear() jobs, plans, flying, current, lastScan = {}, {}, false, nil, -1000 end

function M.has_jobs() return #jobs > 0 end

local function resume(co, name)
    return Budget.resume(co, name)
end

-- A plan made once, in the background: fn() in budget slices, after the
-- ones already waiting (first = true: before them). One of the same name
-- still waiting is replaced. still() -> false drops it unfinished.
-- covers: the walk it plans (Walker.goal_tag) - M.finish_covering.
function M.plan(name, fn, first, still, covers)
    for i, p in ipairs(plans) do
        if p.name == name then table.remove(plans, i); break end
    end
    local p = {name = name, fn = fn, still = still, covers = covers}
    if first then table.insert(plans, 1, p) else plans[#plans + 1] = p end
end

function M.planning(name)
    for _, p in ipairs(plans) do
        if not name or p.name == name then return true end
    end
    return false
end

function M.drop(name)
    for i = #plans, 1, -1 do
        if not name or plans[i].name == name then table.remove(plans, i) end
    end
end
-- (every plan still waiting whose name begins with `prefix`)
function M.drop_all(prefix)
    for i = #plans, 1, -1 do
        if tostring(plans[i].name):sub(1, #prefix) == prefix then table.remove(plans, i) end
    end
end

local failed = {}
local function plan_ended(p, ok, err)
    M.stats.plans = M.stats.plans + 1
    if not ok and not failed[p.name] then
        failed[p.name] = true
        print("Background plan '" .. tostring(p.name) .. "' failed: " .. tostring(err))
    end
end

-- The plans in turn until the frame's budget is used up. true: more to do.
local function run_plans()
    while plans[1] do
        local p = plans[1]
        if p.still and not p.still() then
            table.remove(plans, 1)
        else
            if Budget.exhausted() then return true end
            p.co = p.co or coroutine.create(p.fn)
            local ok, err = resume(p.co, p.name)
            if coroutine.status(p.co) ~= "dead" then return true end
            if plans[1] == p then table.remove(plans, 1) end
            plan_ended(p, ok, err)
        end
    end
    return false
end

-- Needed now: the rest of plan `name` on the spot, frames passing - the
-- player stands (an UNPLANNED line says so, for `who`). false: no such plan
-- waiting (it's done, or was never made). ready() -> true: what it's needed
-- for is known - the rest of the plan (the same from other tiles) stays in
-- the background.
function M.finish(name, who, ready)
    for _, p in ipairs(plans) do
        if p.name == name then
            local frames, running = 0, M.running
            M.running = true
            local ok, err
            local enough = ready ~= nil and ready()
            p.co = p.co or coroutine.create(p.fn)
            while not enough do
                ok, err = resume(p.co, p.name)
                if coroutine.status(p.co) == "dead" then break end
                enough = ready ~= nil and ready()
                if enough then break end
                frames = frames + 1
                Budget.passed = Budget.passed + 1
                emu.frameadvance()
            end
            M.running = running
            -- (enough: this walk is on its way - not finished for it again)
            if enough then p.covers = nil
            else
                for i, q in ipairs(plans) do
                    if q == p then table.remove(plans, i); break end
                end
                plan_ended(p, ok, err)
            end
            if frames >= Budget.UNPLANNED_FRAMES then
                Budget.note_unplanned(frames, "the plan '" .. tostring(name) .. "' wasn't ready", who or "warmup.finish")
            end
            return true
        end
    end
    return false
end

-- A walk to `tag` starts now: the plans that cover it, finished first -
-- as far as this walk needs them (ready: M.finish).
function M.finish_covering(tag, who, ready)
    local names = {}
    for _, p in ipairs(plans) do
        if p.covers == tag then names[#names + 1] = p.name end
    end
    for _, name in ipairs(names) do
        if ready and ready() then break end
        M.finish(name, who, ready)
    end
    return #names > 0
end

local function pending_key(job, catching)
    local key = true
    if job.key then
        local ok, value = pcall(job.key, catching)
        if not ok then return nil end
        key = value
    end
    if not job.done or key ~= job.last then return key end
end

function M.pending(catching)
    if M.running then return false end
    if not catching and plans[1] then return true end
    for _, job in ipairs(jobs) do
        if pending_key(job, catching) ~= nil then return true end
    end
    return false
end

-- A job's turn, for input `key`: started (again, for a new input) or taken
-- on from where it stopped. true: still in the middle of it.
local function run_job(job, key, catching)
    local before = os.clock()
    local ok
    if job.sliced then
        if not job.thread or job.input ~= key then
            job.thread, job.input, job.elapsed = coroutine.create(job.run), key, 0
        end
        ok = resume(job.thread, job.name)
        if coroutine.status(job.thread) == "suspended" then
            job.elapsed = job.elapsed + os.clock() - before
            return true
        end
        job.thread = nil
    else
        ok = pcall(job.run)
    end
    local elapsed = os.clock() - before + (job.elapsed or 0)
    job.done, job.last = true, key
    if job.key then
        local valid, now = pcall(job.key, catching)
        job.done = valid and now == key
    end
    if job.refresh then job.done, job.refresh = false, nil end
    local s = M.stats
    local j = s.jobs[job.name] or {runs = 0, seconds = 0, failures = 0}
    s.jobs[job.name] = j
    s.runs, s.seconds = s.runs + 1, s.seconds + elapsed
    j.runs, j.seconds = j.runs + 1, j.seconds + elapsed
    if not ok then j.failures = j.failures + 1 end
    return false
end

-- look: "all" - every job's key in turn, the first one with work runs (a
-- battle's own calls, and the pump every M.SCAN frames); "on" - only the
-- job in flight, from where it stopped (the pump in between: the keys
-- are RAM reads, not free); "none" - no jobs this time.
local function step(catching, only, look)
    local start = os.clock()
    look = look or "all"
    -- (the thinking the bot waits for comes first - also in a battle's
    -- opening, where no pace gives it its slices)
    if M.front and not catching then
        pcall(M.front)
        if Budget.exhausted() then return end
    end
    if not catching and run_plans() then return end
    if look == "none" then return end
    if look == "on" then
        local job = current
        if not (job and job.thread) then
            flying, current = false, nil
            return
        end
        if Budget.exhausted() then return end
        if run_job(job, job.input, catching) then return end
        -- (done: who's next - a look at them all, right away)
        flying, current = false, nil
    end
    for _, job in ipairs(jobs) do
        -- (out of time before every key was looked at: the job in flight
        -- stays the one the pump takes on)
        if (job.sliced and Budget.exhausted()) or os.clock() - start >= 0.003 then return end
        local key
        if not only or job.name == only then key = pending_key(job, catching) end
        if key ~= nil then
            if (job.sliced and Budget.exhausted()) or os.clock() - start >= 0.003 then return end
            if run_job(job, key, catching) then
                flying, current = true, job
                return
            end
        end
    end
    -- (every key looked at, nothing left in the middle of its work)
    if not only and not catching then flying, current = false, nil end
end

function M.step(catching, only, look)
    if M.running or (#jobs == 0 and not plans[1] and not M.front) then return end
    -- Fighter has finished its press/release sequence. Suppress any pending
    -- walker input too. Its frame stamp prevents replay on a later frame.
    local hold, frame = Budget.hold, Budget.holdFrame
    Budget.hold, Budget.holdFrame = nil, nil
    local quiet = Budget.quiet
    Budget.quiet, M.running = true, true
    pcall(step, catching, only, look)
    Budget.quiet, M.running = quiet, false
    Budget.hold, Budget.holdFrame = hold, frame
end

-- Before a frame advances (Budget.idle): the thinking waited for and the
-- plans every frame; the job in flight every frame too, from where it
-- stopped; the jobs' keys (RAM hashes - not free) only every M.SCAN frames.
-- (Nothing to do - most frames: no clock, no RAM asked. It's called once
-- for every frame the bot advances: its own count is the frames'.)
local pumped, shutTill = 0, 0
function M.pump()
    if M.running then return end
    pumped = pumped + 1
    local f = pumped
    local scan = #jobs > 0 and (f < lastScan or f - lastScan >= M.SCAN)
    if not M.front and not plans[1] and not scan and not flying then return end
    -- (the gate was shut a moment ago - a battle: not asked again every frame)
    if f < shutTill then return end
    -- (this frame's time is used up already: the next one)
    if Budget.exhausted() then return end
    if M.gate then
        local ok, open = pcall(M.gate)
        if not ok or not open then shutTill = f + 8; return end
    end
    if scan then lastScan = f end
    M.step(false, nil, scan and "all" or flying and "on" or "none")
end
Budget.idle = M.pump

return M
