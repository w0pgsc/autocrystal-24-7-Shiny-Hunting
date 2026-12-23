-- One snapshot per rematch, including up to seven completed days with wins.
local M = {}
local Paths = require("data.paths")
local path = Paths.log_path("joey_stats.txt")
local fields = {"wins", "earned", "day", "dayWins", "dayMoney", "week", "weekWins", "weekMoney", "first", "next"}
local stats

local function dates(now)
    -- Identify the ISO week by its local Monday, even across DST and New Year.
    local d = os.date("*t", now)
    d.day, d.hour, d.isdst = d.day - (d.wday + 5) % 7, 12, nil
    return tonumber(os.date("%Y%m%d", now)), tonumber(os.date("%Y%m%d", os.time(d)))
end

local function initial(now, gained)
    local s = {wins = 0, earned = 0, next = 1, daily = {}, dayWins = 0, dayMoney = 0, weekWins = 0, weekMoney = 0}
    s.day, s.week = dates(now)
    local f = io.open(LAUNCHER_JOEY_FILE or Paths.ROOT .. "modules/data/play_joey_money.txt", "r")
    if not f then return s end
    s.earned = tonumber(f:read("l")) or 0
    s.wins = tonumber(f:read("l")) or math.floor(s.earned / gained + 0.5)
    -- The launcher retains individual prizes for the last 24 hours only.
    for line in f:lines() do
        local t, amount = line:match("^(%d+) (%d+)$")
        if t then
            local day, week = dates(tonumber(t))
            if day == s.day then s.dayWins, s.dayMoney = s.dayWins + 1, s.dayMoney + tonumber(amount) end
            if week == s.week then s.weekWins, s.weekMoney = s.weekWins + 1, s.weekMoney + tonumber(amount) end
        end
    end
    f:close()
    return s
end

local function load_stats(now, gained)
    local s = {daily = {}}
    local f, _, code = io.open(path, "r")
    if not f and code == 2 then
        f, _, code = io.open(path .. ".bak", "r")
        if not f and code == 2 then
            return initial(now, gained)
        end
    end
    if not f then return end
    for _, key in ipairs(fields) do s[key] = f:read("n") end
    -- Ignore old timestamp/balance pairs from interval-based saves.
    for line in f:lines() do
        local amount = line:match("^daily (%d+)$")
        if amount then table.insert(s.daily, tonumber(amount)) end
    end
    f:close()
    if s.next == 7 then s.next = 1 end -- Former balance message.
    if s.next and s.next >= 1 and s.next <= 6 then return s end
end

local function save(s)
    local tmp, backup = path .. ".tmp", path .. ".bak"
    local f = io.open(tmp, "w")
    if not f then return false end
    local values = {}
    for i, key in ipairs(fields) do values[i] = s[key] end
    local ok = f:write(table.concat(values, " "), "\n")
    for _, amount in ipairs(s.daily) do
        ok = ok and f:write("daily ", amount, "\n")
    end
    if not f:close() or not ok then return false end
    if os.rename(tmp, path) then return true end
    -- Windows cannot rename over an existing file.
    os.remove(backup)
    if not os.rename(path, backup) then return false end
    if not os.rename(tmp, path) then
        os.rename(backup, path)
        return false
    end
    os.remove(backup)
    return true
end

local function number(n)
    local digits = tostring(n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (digits:gsub("^,", ""))
end

local function wins(n)
    return number(n) .. (n == 1 and " win" or " wins")
end

function M.record(gained, price, balance, now)
    now = now or os.time()
    stats = stats or load_stats(now, gained)
    local s = stats
    local prefix = "Beat Joey again: +$" .. number(gained)
    if not s then
        print("Could not read Joey stats from " .. path)
        return prefix .. "."
    end

    local day, week = dates(now)
    if day ~= s.day then
        if s.dayWins > 0 then
            table.insert(s.daily, s.dayMoney)
            if #s.daily > 7 then table.remove(s.daily, 1) end
        end
        s.day, s.dayWins, s.dayMoney = day, 0, 0
    end
    if week ~= s.week then s.week, s.weekWins, s.weekMoney = week, 0, 0 end
    s.first = s.first or now
    s.wins, s.earned = s.wins + 1, s.earned + gained
    s.dayWins, s.dayMoney = s.dayWins + 1, s.dayMoney + gained
    s.weekWins, s.weekMoney = s.weekWins + 1, s.weekMoney + gained

    local total = 0
    for _, amount in ipairs(s.daily) do total = total + amount end
    local pace = #s.daily > 0 and math.floor(total / #s.daily + 0.5)
    local balls = s.dayMoney // price
    local prize = "+$" .. number(gained)
    -- Leading +$ triggers the launcher's legacy session-line rewrite.
    local lines = {
        wins(s.wins) .. " in total, " .. prize,
        wins(s.dayWins) .. " today, $" .. number(s.dayMoney) .. " earned",
        wins(s.weekWins) .. " this week, $" .. number(s.weekMoney) .. " earned",
        "$" .. number(s.earned) .. " from Joey in total",
        pace and pace > 0 and "about $" .. number(pace) .. " a day on average, " .. prize,
        balls > 0 and number(balls) .. (balls == 1 and " Poke Ball's" or " Poke Balls'") .. " worth today, " .. prize,
    }
    local line
    repeat
        line = lines[s.next]
        s.next = s.next % #lines + 1
    until line
    if not save(s) then print("Could not save Joey stats to " .. path) end
    return "Beat Joey again: " .. line .. "."
end

return M
