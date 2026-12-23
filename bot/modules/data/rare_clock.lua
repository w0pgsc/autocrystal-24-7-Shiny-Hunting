-- rare_clock.lua (lives in data/)
-- The overlay's rare timer: per species, how long the bot has hunted where it
-- lives since it last met it. Only hunting time where it can show up
-- counts - Phanpy lives on Route 46 in the morning only, so hours on other
-- routes don't make its counter jump.
--
-- Counted at each encounter: the time since the one before, if both were at
-- the same spot (place, kind, time of day, rod/tree - M.key), goes to every
-- species in that spot's list; longer than M.CAP counts as M.CAP (a walk to
-- the Center, a long catch, a pause). The species met goes back to 0. The
-- first encounter at a new spot adds nothing (the walk there isn't hunting).
-- A species not met since this file began counts from then.
--
-- The overlay (scene.html's rare timer) picks the rarest still-needed one
-- itself; M.for_list gives it the seconds of the species here, and it adds
-- the time since the last encounter (up to M.CAP) so the counter ticks.
--
-- Its file: one "species secs" per line (RARE_CLOCK_FILE: tests point it
-- elsewhere). Saved at most every M.SAVE_EVERY seconds - a crash loses
-- that much at most.
local M = {}

M.CAP = 180           -- s at most counted between two encounters at one spot
M.SAVE_EVERY = 60     -- s between saves

local script_dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
M.path = RARE_CLOCK_FILE or (script_dir .. "rare_clock.txt")
M.secs = {}           -- species -> seconds hunted where it lives since last met
M.loaded = false
M.lastT, M.lastKey = nil, nil   -- the last encounter: when, where
local dirty, lastSave = false, 0

function M.load()
    M.loaded, M.secs = true, {}
    local f = io.open(M.path, "r")
    if not f then return end
    for line in f:lines() do
        local s, n = line:match("^(%d+)%s+(%d+)")
        if s then M.secs[tonumber(s)] = tonumber(n) end
    end
    f:close()
end

function M.save(now)
    lastSave, dirty = now or os.time(), false
    local ids = {}
    for s in pairs(M.secs) do ids[#ids + 1] = s end
    table.sort(ids)
    local f = io.open(M.path, "w")
    if not f then return false end
    for _, s in ipairs(ids) do f:write(string.format("%d %d\n", s, math.floor(M.secs[s]))) end
    f:close()
    return true
end

-- Where the bot hunts: place, kind (walk/surf/fish/tree), time of day, rod
-- or tree - another spot's list is another set of species.
function M.key(location, here)
    here = here or {}
    return table.concat({tostring(location or ""), tostring(here.kind or ""), tostring(here.now or ""),
        tostring(here.rod or here.tree or "")}, "|")
end

-- One encounter: species met, at spot key, whose list (what lives there
-- now: {{species = id, ...}, ...}) gets the time since the last encounter.
function M.met(species, list, key, now)
    if not M.loaded then M.load() end
    now = now or os.time()
    local dt = 0
    if M.lastT and key == M.lastKey then dt = math.max(0, math.min(now - M.lastT, M.CAP)) end
    if dt > 0 then
        local seen = {}
        for _, r in ipairs(list or {}) do
            local s = r.species
            if type(s) == "number" and not seen[s] then
                seen[s] = true
                M.secs[s] = (M.secs[s] or 0) + dt
            end
        end
    end
    if type(species) == "number" then M.secs[species] = 0 end
    M.lastT, M.lastKey, dirty = now, key, true
    if now - lastSave >= M.SAVE_EVERY then M.save(now) end
end

-- For the overlay: the species of list with their seconds, when the last
-- encounter was (the overlay counts on from it) and M.CAP. nil: nothing
-- counted for this spot yet.
function M.for_list(list, key)
    if not M.loaded then M.load() end
    if not M.lastT or (key and key ~= M.lastKey) then return nil end
    local out, seen = {}, {}
    for _, r in ipairs(list or {}) do
        local s = r.species
        if type(s) == "number" and not seen[s] and M.secs[s] then
            seen[s] = true
            out[#out + 1] = {species = s, secs = math.floor(M.secs[s])}
        end
    end
    if #out == 0 then return nil end
    return {at = M.lastT, cap = M.CAP, list = out}
end

-- For tests.
function M._reset(path)
    M.path = path or M.path
    M.secs, M.loaded, M.lastT, M.lastKey = {}, false, nil, nil
    dirty, lastSave = false, 0
end

return M
