-- From the repository root: lua bot/tools/position_watch_test.lua
local frame, battle, waiting = 0, false, false
local overworld = true
local tile = {map="1:2", x=3, y=4}
emu = {framecount=function() return frame end}
package.loaded["data.game_state"] = {
    where=function() return tile end,
    overworld=function() return overworld end,
    in_battle=function() assert(emu.framecount() % 30 == 0); return battle end,
}
package.loaded["data.world"] = {data={}, map=function() return {name="Route1"} end}
package.loaded["data.button_wait"] = {waiting=function() return waiting end}
package.loaded["data.screen"] = {menu_waiting=function() return waiting end}
local budget = {passed=0}
package.loaded["data.frame_budget"] = budget
local path = os.tmpname()
if path:sub(1,1) == "\\" then path = os.getenv("TEMP") .. path end
package.loaded["data.paths"] = {log_path=function(name)
    assert(name == "stood_still.txt")
    return path
end}
local watch = dofile("bot/modules/data/position_watch.lua")
local function advance(n, running)
    for i=1,n do
        frame = frame + 1
        watch.tick(running ~= false)
    end
end
local function lines(count)
    local result = {}
    local f = io.open(path, "r")
    if f then
        for line in f:lines() do result[#result+1] = line end
        f:close()
    end
    assert(#result == count, table.concat(result, "\n"))
    return result
end

advance(4200, false)
advance(3600)
advance(90)
tile.x = 7
advance(30)
lines(0)

AutocrystalLastSay = "Talking"
waiting = true
advance(30)
waiting = false
budget.passed = 12
advance(420)
battle = true
advance(30)
assert(lines(1)[1]:find(" 4.5 s standing on Route1 7,4 - Talking, text box, menu, thinking 12 frames", 1, true))
advance(7800)
battle = false
advance(30)
lines(1)

advance(7770)
local reports = lines(3)
assert(reports[2]:match("still standing, 60 s$"))
assert(reports[3]:match("still standing, 120 s$"))
tile.y = 5
advance(30)
assert(lines(4)[4]:find(" 130.0 s standing on Route1 7,4 ", 1, true))
local full = assert(io.open(path, "wb"))
full:write(string.rep("x", 199999))
full:close()
advance(150)
tile.map = "1:3"
advance(30)
assert(lines(1)[1]:find(" 3.0 s standing on Route1 7,5 ", 1, true))
os.remove(path)

-- A stand the game itself made says what it was: a phone call (the walker
-- saw it ring), else any script.
local script = false
package.loaded["data.game_state"].script_running = function() return script end
package.loaded["data.walker"] = {callAt = os.time() + 1}
advance(240)
package.loaded["data.walker"] = {}
tile.x = 6
advance(30)
assert(lines(1)[1]:find(" standing on Route1 7,5 - Talking, phone call", 1, true))
script = true
advance(240)
script = false
tile.x = 7
advance(30)
assert(lines(2)[2]:find(" standing on Route1 6,5 - Talking, script", 1, true))
os.remove(path)

advance(150)
battle = true
advance(3600)
lines(0)
battle = false
advance(30)
overworld = false
advance(300)
overworld = true
advance(30)
tile.x = 8
advance(30)
lines(0)

battle = true
advance(3600)
battle = false
overworld = false
advance(180)
overworld = true
advance(30)
advance(270)
tile.x = 9
advance(30)
assert(lines(1)[1]:find(" 5.0 s standing on Route1 8,5 ", 1, true))
os.remove(path)
-- A stand of the walker's own: what it tried last, where, and who stood there.
package.loaded["data.walker"] = {doing={what="a step Left", map=tile.map, x=8, y=5}, trail_text=function() return "Left >9,5 [blocked, planned 8,5]" end}
package.loaded["data.game_state"].people = function() return {["8,5"]=true} end
advance(600)
tile.x = 10
advance(30)
assert(lines(1)[1]:find("walker's last: a step Left (8,5) - someone stands there, last moves: Left >9,5 [blocked, planned 8,5]", 1, true), lines(1)[1])
os.remove(path)
print("position_watch_test passed")
