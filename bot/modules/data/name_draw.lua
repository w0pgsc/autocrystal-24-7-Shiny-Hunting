local Nick = require("data.nickname")
local dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local M = {FILE = require("data.paths").log_path("name_entries.txt")}
local swaps = {["0"]="o", ["1"]="i", ["3"]="e", ["4"]="a", ["5"]="s", ["7"]="t",
               ["@"]="a", ["!"]="i", ["|"]="i", ["("]="c", ["["]="c"}
local function fold(s)
    return (s:lower():gsub(".", swaps))
end

local lists = {SUBSTRING={}, WORD={}, ALLOW={}}
local section
for line in io.lines(dir .. "name_blocklist.txt") do
    local header = line:match("^%[(%u+)%]$")
    if header then
        section = assert(lists[header])
    elseif line ~= "" then
        section[fold(line)] = true
    end
end
assert(next(lists.SUBSTRING) and next(lists.WORD), "Incomplete nickname blocklist")

local function blocked(raw)
    local folded = fold(raw)
    local joined = folded:gsub("[^a-z]", "")
    for term in pairs(lists.SUBSTRING) do
        if joined:find(term, 1, true) then return true end
    end
    for word in folded:gmatch("[a-z]+") do
        if not lists.ALLOW[word] then
            for term in pairs(lists.WORD) do
                if word:sub(1, #term) == term then return true end
            end
        end
    end
    return false
end

function M.safe_display(raw)
    if not raw or blocked(raw) then return "a viewer" end
    local display = raw:gsub("[%c%[%]()*_|~<>{}`]", ""):gsub("^%s+", "")
    display = display:sub(1, (utf8.offset(display, 31) or (#display + 1)) - 1)
    display = display:gsub("@everyone", ""):gsub("@here", ""):match("^%s*(.-)%s*$")
    if display == "" or blocked(display) then return "a viewer" end
    return display
end

local function allowed(raw)
    local name = Nick.clean(raw)
    if name and not blocked(raw) and not blocked(name) then return name end
end

local entries
local function pool()
    if entries then return entries end
    entries = {}
    local f = io.open(M.FILE, "r") or io.open(M.FILE .. ".bak", "r")
    if f then
        for line in f:lines() do
            local id, at, display, raw = line:match("^([^\t]+)\t(%d+)\t([^\t]*)\t(.+)$")
            local name = allowed(raw)
            if name then entries[id] = {id=id, at=tonumber(at), display=M.safe_display(display), name=name} end
        end
        f:close()
    end
    return entries
end

local function save(rows)
    local tmp, bak = M.FILE .. ".tmp", M.FILE .. ".bak"
    local function failed()
        os.remove(tmp)
        return false
    end
    local f = io.open(tmp, "w")
    if not f then return false end
    for _, e in pairs(rows) do
        if not f:write(e.id, "\t", e.at, "\t", e.display, "\t", e.name, "\n") then
            f:close()
            return failed()
        end
    end
    if not f:close() then return failed() end
    if os.rename(tmp, M.FILE) then os.remove(bak); return true end
    -- Rotate only an existing primary. A lone backup may be our only copy.
    local current = io.open(M.FILE, "r")
    if not current then return failed() end
    current:close()
    os.remove(bak)
    if not os.rename(M.FILE, bak) then return failed() end
    if os.rename(tmp, M.FILE) then os.remove(bak); return true end
    os.rename(bak, M.FILE)
    return failed()
end

function M.add(id, display, raw, now, cooldown)
    if not id or id == "" or id:find("%c") then return false end
    local name = allowed(raw)
    if not name then return false end
    if Nick.too_long(raw) then return false, "long" end
    local rows = pool()
    local old = rows[id]
    now = now or os.time()
    if old and old.name == name then return true, name, name end
    if old and cooldown and now - old.at < cooldown then return false end
    rows[id] = {id=id, at=now, display=M.safe_display(display), name=name}
    if save(rows) then return true, name, old and old.name end
    rows[id] = old
    return false
end

function M.count()
    local n = 0
    for _ in pairs(pool()) do n = n + 1 end
    return n
end

function M.list()
    local rows, names = {}, {}
    for _, e in pairs(pool()) do rows[#rows + 1] = e end
    table.sort(rows, function(a, b)
        if a.at == b.at then return a.id < b.id end
        return a.at < b.at
    end)
    for i, e in ipairs(rows) do names[i] = e.name end
    local prefix = ("Names for the next shiny (%d): "):format(#names)
    local suffix = " - type !nickname <name> to join."
    local text = table.concat(names, ", ")
    if #names == 0 then text = "empty" end
    if #prefix + #text + #suffix > 200 then
        text = ""
        for _, name in ipairs(names) do
            if #prefix + #text + #name + 5 + #suffix > 200 then break end
            text = text .. name .. ", "
        end
        text = text .. "..."
    end
    return prefix .. text .. suffix
end

function M.draw(rng, prepare)
    local n = M.count()
    if n == 0 then return end
    local i = (rng or math.random)(n)
    for _, e in pairs(entries) do
        i = i - 1
        if i == 0 then
            if prepare and not prepare(e, n) then
                print("Could not prepare nickname draw: cannot save winner")
                return
            end
            if not save({}) then
                if prepare then os.remove(Nick.winner_file()) end
                print("Could not prepare nickname draw: cannot clear entries")
                return
            end
            entries = {}
            return e, n
        end
    end
end

return M
