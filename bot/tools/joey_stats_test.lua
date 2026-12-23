package.path = "bot/modules/?.lua;" .. package.path
local path = os.tmpname()
if package.config:sub(1, 1) == "\\" and not path:match("^%a:") then path = os.getenv("TEMP") .. path .. "joey.txt" end
os.remove(path)
LAUNCHER_JOEY_FILE = path .. ".legacy"
package.loaded["data.paths"] = {log_path = function() return path end}

local function win(now, amount, expected)
    package.loaded["data.joey_stats"] = nil
    local line = require("data.joey_stats").record(amount, 250, 1108, now)
    assert(line == "Beat Joey again: " .. expected .. ".", line)
    local f = assert(io.open(path))
    local values = {}
    for value in f:read("l"):gmatch("%d+") do table.insert(values, tonumber(value)) end
    f:close()
    return values
end

local t = os.time{year = 2020, month = 12, day = 31, hour = 20}
win(t, 64, "1 win in total, +$64")
win(t + 3600, 64, "2 wins today, $128 earned")
win(t + 7200, 64, "3 wins this week, $192 earned")
win(t + 10800, 1024, "$1,216 from Joey in total")
win(t + 14400, 64, "about $1,216 a day on average, +$64")
local s = win(t + 18000, 400, "1 Poke Ball's worth today, +$400")
assert(s[1] == 6 and s[2] == 1680 and s[4] == 2 and s[5] == 464)
assert(s[7] == 6 and s[8] == 1680 and s[9] == t)
assert(s[10] == 1)
-- Simulate an older save pointing at the removed seventh message.
local old = assert(io.open(path, "r+"))
local header = old:read("l")
old:seek("set", 0)
old:write((header:gsub(" 1$", " 7")))
old:close()
local monday = os.time{year = 2021, month = 1, day = 4, hour = 0}
s = win(monday, 64, "7 wins in total, +$64")
assert(s[4] == 1 and s[5] == 64 and s[7] == 1 and s[8] == 64)
win(monday, 64, "2 wins today, $128 earned")
win(monday, 64, "3 wins this week, $192 earned")
win(monday, 64, "$1,936 from Joey in total")
-- Skip the empty weekend and exclude Monday.
win(monday, 64, "about $840 a day on average, +$64")
assert(os.remove(path))

local legacy = assert(io.open(LAUNCHER_JOEY_FILE, "w"))
legacy:write("640\n10\n", t, " 64\nexp 100\n")
legacy:close()
s = win(t, 10, "11 wins in total, +$10")
assert(s[2] == 650 and s[4] == 2 and s[8] == 74)
win(t, 10, "3 wins today, $84 earned")
win(t, 10, "4 wins this week, $94 earned")
win(t, 10, "$680 from Joey in total")
-- Skip both missing completed days and too little money for a ball.
win(t + 1200, 10, "15 wins in total, +$10")
assert(os.remove(path))
assert(os.remove(LAUNCHER_JOEY_FILE))
package.loaded["data.joey_stats"] = nil
-- Eight completed days, then the fifth message on day nine.
for i = 1, 8 do
    require("data.joey_stats").record(i * 100, 250, 1108, monday + i * 86400)
end
for i = 1, 2 do
    require("data.joey_stats").record(64, 250, 1108, monday + 9 * 86400)
end
win(monday + 9 * 86400, 64, "about $500 a day on average, +$64")
assert(os.remove(path))
print("OK Joey stats")
