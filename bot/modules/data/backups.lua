-- backups.lua (lives in modules/data/)
-- Copies of the bot's own files - the ones a savestate doesn't hold:
-- the lifetime encounter stats, the shiny history, records, runtime,
-- Joey's money, the overlay's lists and the settings - in
-- autocrystal/backups/, once a day while the launcher's open. The newest M.KEEP revisions stay; older ones are deleted.
--
-- One folder, flat: a revision is its files named
-- <revision>__<file> (no folder per day - Lua can't make one without a
-- console-window flash), listed in backups/index.txt, oldest first:
--   <revision>|<os.time>|<file>,<file>,...
-- M.restore(revision) puts one back - only with the bot stopped (it
-- writes its numbers from memory and would save over them).
-- BACKUPS_DIR / BACKUPS_SRC (globals): tests point it elsewhere - the
-- real files must never get their pretend ones.

local M = {}

local script_dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
M.SRC = BACKUPS_SRC or script_dir
M.DIR = BACKUPS_DIR or ((script_dir:match("^(.*[/\\])modules[/\\]data[/\\]$") or (script_dir .. "../../")) .. "backups/")
M.KEEP = 10
M.EVERY = 24 * 3600          -- a revision a day
M.CHECK = 60                 -- (how often tick() looks at the clock, seconds)
M.FILES = {
    "wild_stats.txt", "wild_stats.txt.bak", "wild_stats.txt.signed",
    "shiny_history.txt", "overlay_shinies.txt", "overlay_pin.txt",
    "play_records.txt", "play_runtime.txt", "play_joey_money.txt", "play_money.txt",
    "gui_settings.txt", "shiny_skipped.txt",
    "rare_clock.txt",            -- (the overlay's rare timer - data/rare_clock.lua, 2026-12-07)
}

local function index_path() return M.DIR .. "index.txt" end

local function copy(src, dst)
    local f = io.open(src, "rb")
    if not f then return false end
    local data = f:read("a")
    f:close()
    local o = io.open(dst, "wb")
    if not o then return false end
    o:write(data)
    o:close()
    return true
end

local function ensure_dir()
    if os.rename(M.DIR, M.DIR) == true then return end
    local ok, Paths = pcall(require, "data.paths")
    if ok and Paths and Paths.ensure then Paths.ensure(M.DIR)
    else pcall(os.execute, 'mkdir "' .. M.DIR:gsub("/", "\\"):gsub("\\$", "") .. '" 2>nul') end
end

-- The revisions, oldest first: {name, time, files = {...}}.
function M.list()
    local out = {}
    local f = io.open(index_path(), "r")
    if not f then return out end
    for line in f:lines() do
        local name, t, files = line:match("^([^|]+)|(%d+)|(.*)$")
        if name then
            local l = {}
            for x in files:gmatch("[^,]+") do l[#l + 1] = x end
            out[#out + 1] = {name = name, time = tonumber(t), files = l}
        end
    end
    f:close()
    return out
end

local function write_index(list)
    local f = io.open(index_path(), "w")
    if not f then return false end
    for _, r in ipairs(list) do f:write(r.name, "|", r.time, "|", table.concat(r.files, ","), "\n") end
    f:close()
    return true
end

-- A revision now (tag: a word for its name, e.g. "daily"). Returns its
-- name and how many files it holds - nil and why if it couldn't.
function M.take(tag, now)
    now = now or os.time()
    ensure_dir()
    local list = M.list()
    local name = os.date("%Y-%m-%d_%H%M%S", now) .. (tag and ("_" .. tag:gsub("[^%w%-]", "-")) or "")
    for _, r in ipairs(list) do if r.name == name then name = name .. "b" end end
    local files = {}
    for _, file in ipairs(M.FILES) do
        if copy(M.SRC .. file, M.DIR .. name .. "__" .. file) then files[#files + 1] = file end
    end
    if #files == 0 then return nil, "none of the files were there" end
    list[#list + 1] = {name = name, time = now, files = files}
    -- (the oldest go once there are more than KEEP)
    while #list > M.KEEP do
        local old = table.remove(list, 1)
        for _, file in ipairs(old.files) do os.remove(M.DIR .. old.name .. "__" .. file) end
    end
    if not write_index(list) then return nil, "couldn't write the backup list" end
    return name, #files
end

-- Puts a revision's files back (the bot stopped!). Returns how many.
function M.restore(name)
    for _, r in ipairs(M.list()) do
        if r.name == name then
            local n = 0
            for _, file in ipairs(r.files) do
                if copy(M.DIR .. r.name .. "__" .. file, M.SRC .. file) then n = n + 1 end
            end
            return n
        end
    end
    return nil, "no revision " .. tostring(name)
end

-- Called every frame by the launcher: a revision when the last one is a
-- day old (or there's none). say(text) is told about it.
local nextCheck = 0
function M.tick(say, now)
    now = now or os.time()
    if now < nextCheck then return end
    nextCheck = now + M.CHECK
    local list = M.list()
    local last = list[#list]
    if last and now - last.time < M.EVERY then return end
    local name, n = M.take("daily", now)
    if say then
        if name then say(string.format("Daily backup of the stats, history and settings: %d files (backups/, the newest %d kept).", n, M.KEEP))
        else say("(The daily backup didn't work: " .. tostring(n) .. ".)") end
    end
end

return M
