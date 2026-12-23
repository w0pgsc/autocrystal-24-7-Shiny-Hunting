-- shiny_history.lua (lives in data/)
-- The most recent shinies, for the launcher's RECENT SHINIES panel: when,
-- which species and how many encounters it took. Stats.record_shiny()
-- adds to it, so every module's shinies land here. Its own file next to
-- wild_stats.txt (that one is signed - see stats.lua's check line), one
-- shiny per line: time|species|encounters (species blank for an egg).

local M = {}

local script_dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local FILE_PATH = script_dir .. "shiny_history.txt"
-- How many are kept (the panel shows the first few).
local KEEP = 500       -- (20 until 2026-11-10: the overlay's SHINY HISTORY card sums them all)

-- Newest first: {time = os.time(), species = id or nil, encounters = n}
M.entries = {}
-- Goes up with every change, so the launcher knows when to redraw.
M.version = 0
M.loaded = false

function M.load()
    M.loaded = true
    M.entries = {}
    local f = io.open(FILE_PATH, "r")
    if f == nil then return end
    for line in f:lines() do
        local t, s, n = line:match("^(%d+)|(%d*)|(%d+)")
        if t then
            M.entries[#M.entries + 1] = {time = tonumber(t), species = tonumber(s), encounters = tonumber(n), caught = not line:match("|missed$")}
        end
    end
    f:close()
    M.version = M.version + 1
end

local function save()
    local f = io.open(FILE_PATH, "w")
    if f == nil then return end
    for _, e in ipairs(M.entries) do
        f:write(string.format("%d|%s|%d%s\n", e.time, e.species and tostring(e.species) or "", e.encounters or 0, e.caught == false and "|missed" or ""))
    end
    f:close()
end

function M.mark_missed(species)
    if M.entries[1] and M.entries[1].species == species then
        M.entries[1].caught = false
        save()
    end
end

-- speciesId may be nil (a shiny egg); encounters is how many it took.
function M.add(speciesId, encounters)
    if not M.loaded then M.load() end
    table.insert(M.entries, 1, {time = os.time(), species = speciesId, encounters = encounters or 0})
    while #M.entries > KEEP do table.remove(M.entries) end
    save()
    M.version = M.version + 1
end

-- The line said when a shiny is the same species as the shiny before it. "In a row" only for two encounters back to
-- back; otherwise how far apart they were - on 2026-12-03 "Two shiny
-- Pidgey in a row!" came 12,142 encounters and 3 days after the last one,
-- which reads as wrong. encounters: the ones this shiny took
-- (Stats.encountersSinceShiny, this one included); prevTime: the last
-- shiny's os.time() (nil: unknown - left out).
local function commas(n)
    local s = tostring(math.floor(n))
    while true do
        local t, k = s:gsub("^(-?%d+)(%d%d%d)", "%1,%2")
        s = t
        if k == 0 then return s end
    end
end
local function plural(n, word) return string.format("%d %s%s", n, word, n == 1 and "" or "s") end
function M.again_text(name, encounters, prevTime, now)
    encounters = tonumber(encounters) or 0
    if encounters == 1 then return string.format("Two shiny %s in a row!", name) end
    local apart = {}
    if encounters > 1 then apart[#apart + 1] = commas(encounters) .. " encounters" end
    if prevTime and now and now >= prevTime then
        local s = now - prevTime
        local ago = s < 3600 and plural(math.max(1, s // 60), "minute") or s < 172800 and plural(s // 3600, "hour") or plural(s // 86400, "day")
        apart[#apart + 1] = (#apart > 0) and ("(" .. ago .. ")") or ago
    end
    local article = name:match("^[AEIOUaeiou]") and "an" or "a"
    if #apart == 0 then return string.format("Shiny %s again - the last shiny was %s %s too!", name, article, name) end
    return string.format("Shiny %s again - the last shiny, %s ago, was %s %s too!", name, table.concat(apart, " "), article, name)
end

return M
