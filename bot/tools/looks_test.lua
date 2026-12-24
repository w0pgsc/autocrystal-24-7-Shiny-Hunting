-- The looks before a pace (data/walker.lua look_key ... looks_over): one
-- that found nothing isn't made again until something changed, they're
-- spread over tiles once a frame is busy, and the party's health comes
-- first after a battle. Run from the repository root with Lua 5.4.
local Walker = dofile("bot/modules/data/walker.lua")
local Budget = require("data.frame_budget")
local clock = 1000
os.time = function() return clock end
local function no() return false end
local pos = {map="C", x=0, y=0}
local party, bag = "p1", "b1"
memory = {hash_region = function(at) return at == 0xDCD7 - 0xC000 and party or bag end}
local State = {where=function() return pos end, facing=function() return "Right" end, flag_checker=function() return no end,
    surfing=no, script_running=no, in_battle=no, people=function() return {} end}
local World = {data={}, map=function(k) return {name=k, objs={}} end, describe=function() return "" end}
function World.route(_, dest) return {{map="C", x=dest.x, y=0, dir="Right", kind="step"}} end
Walker.setup(World, State, nil, {RegisterROMHook=no})
local function stub(name, fn)
    for i = 1, 200 do
        local n = debug.getupvalue(Walker.go, i)
        if not n then break end
        if n == name then debug.setupvalue(Walker.go, i, fn); return end
    end
    error(name)
end
stub("data_matches", function() return true end)
stub("interruptions", no)
stub("do_move", function(mv) pos = mv; return "ok" end)
local spent, cost, ran, did = 0, 0, {}, nil
local function look(name) return function()
    ran[#ran+1] = name; spent = spent + cost
    if did == name then did = nil; bag = bag .. "+" end
end end
stub("look_after_party", look("party"))
Walker.bag = {}
Walker.supply = {short=function() look("supply")() end}
Walker.tms, Walker.held = look("tms"), look("held")
Budget.enabled, Budget.tick = true, 1
Budget.spent = function() return spent end
Budget.check, Budget.exhausted = function() end, no
local onMoving
-- One pace in a frame of its own that has had `busy` seconds already.
local function pace(busy, busyAfter)
    Budget.tick, spent, ran = Budget.tick + 1, busy or 0, {}
    -- (the looks at the tile it lands on: a new frame)
    local goal = {map="C", x=1 - pos.x, y=0, pacing=true, onMoving=onMoving}
    stub("do_move", function(mv) pos = mv; Budget.tick, spent = Budget.tick + 1, busyAfter or busy or 0; return "ok" end)
    assert(Walker.go(goal, {catch=true, noTopUp=true, slack=1, say=no, bike=false, cut=true}))
    return table.concat(ran, " ")
end
local function is(got, want) assert(got == want, "got '" .. got .. "', wanted '" .. want .. "'") end
-- Cheap looks in a quiet frame: all at once, then none.
is(pace(), "party supply tms held")
is(pace(), "")
-- Five seconds on: all again, once.
clock = clock + 5
is(pace(), "party supply tms held"); is(pace(), "")
-- Something in the bag changed.
bag = "b2"
is(pace(), "party supply tms held"); is(pace(), "")
-- The round's thinking starts: only the balls are looked at again.
onMoving = no
is(pace(), "supply"); is(pace(), "")
-- Looks that take their time: one a frame, in order.
cost = 0.005; bag = "b3"
is(pace(), "party supply"); is(pace(), "tms held"); is(pace(), "")
-- A busy frame after a battle: health at once, the rest later.
Walker.battles, party = (Walker.battles or 0) + 1, "p2"
is(pace(0.02, 0), "party supply"); is(pace(), "tms held")
-- Never a quiet frame: put off three frames, then one after another.
bag = "b4"
local all, paces = {}, 0
repeat
    paces = paces + 1
    for w in pace(0.02):gmatch("%S+") do all[#all+1] = w end
until #all >= 4 or paces > 20
is(table.concat(all, " "), "party supply tms held")
assert(paces <= 8, paces)
is(pace(0), "")
-- A look that did something: all of them again.
cost, did = 0, "tms"; clock = clock + 5
is(pace(), "party supply tms held party supply tms held"); is(pace(), "")
-- Off the pacing (or Gold / Silver): every one, every time.
State.gs_where = no
is(pace(), "party supply tms held party supply tms held")
-- The background plans leave a frame alone whose frame-end jobs took long,
-- never two in a row.
do
    local ran, frame = 0, 0
    emu = {frameadvance = function() frame = frame + 1; Budget.frameEnd = 0.008 end, framecount = function() return frame end}
    Budget.start()
    Budget.idle = function() ran = ran + 1 end
    Budget.frameEnd = 0
    for _ = 1, 9 do emu.frameadvance() end
    assert(ran == 5, ran)
    Budget.stop()
end
print("looks_test passed")
