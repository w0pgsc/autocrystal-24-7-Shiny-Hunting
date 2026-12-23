-- farfetchd.lua (lives in modules/data/)
-- Ilex Forest's lost Farfetch'd (maps/IlexForest.asm): herd it back to the
-- charcoal master for HM01 Cut - section 3's first step (the plan,
-- docs/section3_draft.md, piece B).
--
-- The bird never walks about: it only turns on its spot. Each talk runs
-- IlexForestFarfetchdScript, which reads wFarfetchdPosition and the
-- player's facing (VAR_FACING - the way we look at it, so the side we
-- talk from) and sends it to the next of 10 fixed spots. 0 acts as 1 (no
-- case for it: the script falls into .Position1, the map has it at 14,31).
-- The spot is part of the save, so a battle doesn't lose it. The 10th
-- (6,28) sets EVENT_HERDED_FARFETCHD and the charcoal master comes out at
-- 5,28 (the next step talks to him).
--
-- M.NEXT is the script's table, M.STAND where to stand and which way to
-- face at each spot. M.run walks there (Walker.go with a facing, as the
-- Ruins puzzle does), presses A, sits out the text and the bird's run,
-- reads the spot again - and loops. Only presses and RAM reads.

local M = {}

local State, World, Walker, ButtonWait
local log = print

M.ADDR = {position = 0xD964}    -- wFarfetchdPosition (pokecrystal11.sym 01:d964)
M.MAP = "IlexForest"
M.TRIES = 4                     -- talks in a row that leave it where it was (or A that starts nothing): give up
M.MAX_TALKS = 40                -- talks in all (the plan takes 6 - or 9 without the shortcut)
-- (each walk's plans: the walker's 200, a minute's wait each, is ~200 s
-- standing still before "stuck" - review, 2026-11-15: 20 is plenty here)
M.MAX_PLANS = 20

-- Where the bird is at each spot (the map's callback: moveobject).
M.BIRD = {
    {14, 31}, {15, 25}, {20, 24}, {29, 22}, {28, 31},
    {24, 35}, {22, 31}, {15, 29}, {10, 35}, {6, 28},
}

-- The script: M.NEXT[p](facing) -> the next spot. (Checked against
-- maps/IlexForest.asm, 2026-11-15: every ifequal, VAR_FACING's ways.)
M.NEXT = {
    function() return 2 end,
    function(f) return f == "Down" and 8 or 3 end,
    function(f) return f == "Left" and 2 or 4 end,
    function(f) return f == "Up" and 3 or 5 end,
    function(f)
        if f == "Left" then return 7 elseif f == "Down" then return 6 end
        return 4                                    -- (Up and Right both)
    end,
    function(f) return f == "Right" and 5 or 7 end,
    function(f)
        if f == "Down" then return 5 elseif f == "Left" then return 6 end
        return 8
    end,
    function(f)
        if f == "Right" then return 7 elseif f == "Down" then return 9 end
        return 2                                    -- (Up and Left both)
    end,
    function(f) return (f == "Down" or f == "Right") and 8 or 10 end,
}

-- Where to stand at each spot: {x, y, facing} - the tile next to the bird,
-- looking at it, from the side that sends it on the shortest way home:
-- 1 -> 2 -> 8 -> 9 -> 10, and 3 -> 4 -> 5 -> 7 -> 8 if it's elsewhere.
-- Spot 2 from above (15,24, facing down) skips 3-7 - 15,24 is reached
-- without Cut by the east loop; from below (15,26) it goes on to 3, for
-- when the way round is shut. At 9 only 11,35 works (10,36 is a wall).
M.STAND = {
    {14, 32, "Up"},
    {15, 24, "Down"},
    {20, 23, "Down"},
    {28, 22, "Right"},
    {29, 31, "Left"},
    {25, 35, "Left"},
    {22, 32, "Up"},
    {15, 28, "Down"},
    {11, 35, "Left"},
}
M.STAND2_BELOW = {15, 26, "Up"}

function M.setup(state, world, walker, buttonWait, logger)
    State, World, Walker, ButtonWait = state, world, walker, buttonWait
    log = logger or print
end

local function frames(n) for _ = 1, n do emu.frameadvance() end end
local function press(btn, hold)
    for _ = 1, hold or 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end

-- The bird's spot now, 1-10 (0, the save before the first talk, is 1).
-- Gold/Silver have no wFarfetchdPosition: ten birds, one per spot, each
-- hidden while its EVENT_ILEX_FOREST_FARFETCHD_n is set - the spot is the
-- one shown (pokegold maps/IlexForest.asm; same spots, same moves).
function M.position()
    local flags = World and World.data and World.data.flags
    if flags and flags["EVENT_ILEX_FOREST_FARFETCHD_1"] then
        for n = 1, 10 do
            local bit = flags["EVENT_ILEX_FOREST_FARFETCHD_" .. n]
            if bit and not State.flag(bit) then return n end
        end
        return 1
    end
    local p = State.read8(M.ADDR.position)
    if p == 0 then return 1 end
    return p
end

local function flag_on(name)
    local n = World.data.flags[name]
    return n ~= nil and State.flag(n)
end

function M.herded() return flag_on("EVENT_HERDED_FARFETCHD") or flag_on("EVENT_GOT_HM01_CUT") end

local function script_on()
    if State.real_script then return State.real_script() end
    return State.script_running()
end

-- A, then its text to the end (and the bird's run away, part of the same
-- script): B to go on, as the walker sits out a script - not A, which
-- would only talk to the bird again once it's over. "battle", "nothing"
-- (no script started), or nil.
local function talk(opts)
    press("A")
    local started = false
    for _ = 1, 60 do
        if State.in_battle() then return "battle" end
        if script_on() then started = true; break end
        emu.frameadvance()
    end
    if not started then return "nothing" end
    if opts.run_script then
        if opts.run_script({say = opts.say}) == "battle" then return "battle" end
    else
        -- (ButtonWait.advance presses only when the game waits for a
        -- button - or blind every few frames without its hooks; B either way)
        local n, idle = 0, 0
        while n < 60 * 60 do
            if State.in_battle() then return "battle" end
            if script_on() then
                n = n + ButtonWait.advance(press, "B")
                idle = 0
            else
                emu.frameadvance()
                n = n + 1
                idle = idle + 1
                if idle > 30 then break end
            end
        end
    end
    return nil
end

-- The map's key from a key ("3:52") or a name ("IlexForest"): story
-- passes map = the key and mapName = the name (review, 2026-11-15: it
-- took names only, and story's key failed "no 3:52 in the map data").
-- nil and what was asked for if none of them is a map.
local function map_key(opts)
    local asked = {}
    for _, f in ipairs({"mapKey", "map", "mapName"}) do
        if opts[f] ~= nil then asked[#asked + 1] = tostring(opts[f]) end
    end
    if #asked == 0 then asked[1] = M.MAP end
    for _, v in ipairs(asked) do
        if World.data.maps and World.data.maps[v] then return v end
        local k = World.key_of(v)
        if k then return k end
    end
    return nil, table.concat(asked, " / ")
end

-- Whether the walker can plan a way to (x, y) on map from here now, with
-- the people where they really stand (the bird among them) - as Walker.go
-- plans it. Without World.route (a stand-in), yes.
local function way_to(key, x, y, o)
    if not World.route then return true end
    local w = State.where()
    local flag = State.flag_checker and State.flag_checker(o.flags or World.data.flags)
    local live = State.people and {[w.map] = State.people()} or nil
    local path = World.route({map = w.map, x = w.x, y = w.y, face = State.facing()}, {map = key, x = x, y = y},
        {flag = flag, live = live, surf = o.surf, trainers = o.trainers, cut = false})
    return path ~= nil
end

-- Herd it home. opts: Walker.go's (say, flags, should_stop, max_plans...);
-- also run_script (story's M.run_script, to sit out the text) if given;
-- map / mapKey / mapName: the map's key or name (story passes map = the
-- key, mapName = the name; neither: M.MAP).
-- true once EVENT_HERDED_FARFETCHD is set, or false and why - the
-- walker's own "battle", "stuck", "shiny", "stopped"... as they are, so
-- story's SERIOUS ones stop the run.
function M.run(opts)
    opts = opts or {}
    local say = opts.say or log
    local key, asked = map_key(opts)
    if not key then return false, "no " .. asked .. " in the map data" end
    local o = {}
    for k, v in pairs(opts) do o[k] = v end
    o.done = M.herded
    o.max_plans = opts.max_plans or M.MAX_PLANS
    local below = false        -- (the way round to 15,24 was shut: talk to 2 from below)
    local function go_below(why)
        say("(No way round to 15,24 above the Farfetch'd" .. (why and (" (" .. why .. ")") or "") .. " - talking to it from below instead.)")
        below = true
    end
    local same, talks, nothing, stuck = 0, 0, 0, 0
    while not M.herded() do
        if opts.should_stop and opts.should_stop() then return false, "stopped" end
        local p = M.position()
        if p < 1 or p > 9 then
            -- (10 without the flag: not what the script does - say so)
            return false, string.format("the Farfetch'd is on spot %d but isn't herded", p)
        end
        -- (15,24 is the long way round, east - no way there with the people
        -- where they stand now: from below, before a walk that waits ~20
        -- plans for nothing - review, 2026-11-15)
        if p == 2 and not below and not way_to(key, M.STAND[2][1], M.STAND[2][2], o) then go_below() end
        local s = M.STAND[p]
        if p == 2 and below then s = M.STAND2_BELOW end
        -- (its real tile is a wall to the planner already: Walker.go plans
        -- with State.people(), the bird's object struct where it stands)
        if State.where().map == key and State.object_pos then
            local bx, by, shown = State.object_pos(1)
            if bx and shown and (bx ~= M.BIRD[p][1] or by ~= M.BIRD[p][2]) then
                say(string.format("(The Farfetch'd is at %d,%d, not %d,%d as spot %d says - going by the spot.)", bx, by, M.BIRD[p][1], M.BIRD[p][2], p))
            end
        end
        local ok, why = Walker.go({map = key, tiles = {{s[1], s[2], s[3]}}}, o)
        if M.herded() then return true end
        if not ok then
            -- (the walker fights or runs from wild ones itself: "battle" is
            -- one it couldn't get out of - story's SERIOUS, up at once; the
            -- old 30 retries drove a stuck battle ~90 times - review, 2026-11-15)
            if p == 2 and not below and (why == "stuck" or tostring(why):match("^no route")) then
                go_below(tostring(why))
            elseif why == "stuck" and stuck < 1 then
                -- (someone in the way a while: once more, then up)
                stuck = stuck + 1
                say(string.format("(Couldn't get to %d,%d by the Farfetch'd - trying once more.)", s[1], s[2]))
            else
                return false, why
            end
        else
            stuck = 0
            if State.facing() ~= s[3] and Walker.face then Walker.face(s[3]) end
            local stop = talk(opts)
            -- (A started no script - not a talk: counted on its own, said
            -- as such, not "stayed on spot" - review, 2026-11-15)
            if stop == "nothing" then
                nothing = nothing + 1
                if nothing >= M.TRIES then
                    local w = State.where()
                    return false, string.format("the Farfetch'd: A started no script %d times at %d,%d facing %s (spot %d; wanted %d,%d facing %s)",
                        nothing, w.x, w.y, tostring(State.facing()), p, s[1], s[2], s[3])
                end
                goto continue
            end
            nothing = 0
            talks = talks + 1
            if stop == "battle" then
                -- (wild ones don't start from standing still - but if one
                -- did, the walker's next walk fights or runs from it)
                local st = Walker.interruptions and Walker.interruptions(o)
                if st then return false, st end
            end
            frames(10)
            local q = M.herded() and 10 or M.position()
            if q ~= p then
                say(string.format("The Farfetch'd ran from spot %d to spot %d%s.", p, q, q == 10 and " - back by the charcoal master" or ""))
                same = 0
            else
                same = same + 1
                if same >= M.TRIES then
                    local w = State.where()
                    return false, string.format("the Farfetch'd stayed on spot %d after %d talks from %d,%d facing %s (wanted %d,%d facing %s)",
                        p, same, w.x, w.y, tostring(State.facing()), s[1], s[2], s[3])
                end
            end
            if talks >= M.MAX_TALKS and not M.herded() then
                return false, string.format("the Farfetch'd isn't home after %d talks (spot %d)", talks, M.position())
            end
        end
        ::continue::
    end
    return true
end

return M
