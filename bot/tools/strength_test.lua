-- Run from the repository root with Lua 5.4.
package.path = "bot/modules/?.lua;" .. package.path
local story = require("data.story")
local rocks = {["5,5"]=true}
local visits, battle, encountered = {}, false, false
local state = {
    where=function() return {map="Ice"} end,
    people=function() return rocks end,
    read8=function() return 1 end,
    moving=function() return false end,
    settle=function() assert(not battle) end,
    in_battle=function() return battle end,
}
local walker = {
    face=function() end,
    go=function(goal, opts)
        assert(opts.slack == 0)
        visits[#visits+1] = goal.tiles[1][3]
        battle = false
        return true
    end,
}
emu = {frameadvance=function() end}
joypad = {set=function(keys)
    assert(not battle)
    if keys.Down then
        rocks = {["5,6"]=true}
    elseif not encountered then
        encountered, battle = true, true
    else
        rocks = {["4,6"]=true}
    end
end}
story.setup({key_of=function(s) return s end, DIRS={Down={dx=0,dy=1}, Left={dx=-1,dy=0}}},
    state, nil, nil, walker)
local pushes = {{5,4,"Down"}, {6,6,"Left"}}
assert(story.run({{name="Ice", actions={{strength={"Ice", pushes}}}}}, {say=function() end}))
assert(rocks["4,6"] and table.concat(visits,",") == "Down,Left,Left")
print("strength_test passed")
