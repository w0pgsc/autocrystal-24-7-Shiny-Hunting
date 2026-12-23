-- Run with replay/run_lua.ps1 from the repo root. BASE may point to a
-- different checkout's bot/modules. Uses synthetic RAM and no emulator.
package.path = (BASE or "bot/modules") .. "/?.lua;" .. package.path
-- (the standstill log: a stand-in - a test never writes the bot's own logs)
package.loaded["data.paths"] = {log_path = function(name) return "mock-log:" .. tostring(name) end}
do
    local open = io.open
    io.open = function(path, ...)
        if type(path) ~= "string" or path:sub(1, 9) ~= "mock-log:" then return open(path, ...) end
        return {seek = function() return 0 end, close = function() end, write = function() end,
            read = function() return nil end, lines = function() return function() return nil end end}
    end
end
local Hunt = require "data.hunt"
local C = require "data.collection"
local B = require "data.frame_budget"
local Goals = require "data.goals"
local Sweet = require "data.sweet_spot"
local Fighter = require "data.fighter"
local data = require "data.battle_data"
local section = require("data.sections")[1]
local function noop() end
local world = require "data.world"
world.load(require "data.world_data")
local key = assert(world.key_of("SproutTower2F"))
local map = world.map(key)
local function flag() return false end
local pair = assert(world.pace_pair(key,nil,flag))
local here
local state = {read8=function() return 0 end, flag_checker=function() return flag end, facing=noop,
    where=function() return here end, time_of_day=function() return "NITE" end}
local wram = {[0xDC73]=0, [0xDD02]=100}
local bytes = {20}
for i=2,C.BOX_BYTES do bytes[i]=0 end
for i=1,20 do bytes[i+1],bytes[23+32*(i-1)]=16,16 end
bytes[22]=255
local raw=string.char(table.unpack(bytes,1,C.BOX_BYTES))
memory={readbyte=function() return 20 end, getmemorydomainlist=function() return {"CartRAM"} end,
    hash_region=function(off) return "stable" end, read_bytes_as_binary_string=function() return raw end}
C.setup(state, data.charmap)
require("data.family").setup(data.evos)
Goals.setup(data)
Fighter.setup(data,state)
Sweet.setup(data,Fighter)
local walker={battles=0}
Hunt.setup(world,state,walker,Goals,C,noop)
Hunt.prepare_rotation=noop
-- (the limit these checks were written for; the live one is longer)
Hunt.PLAN_PACES=12
local choose=Hunt.choose
Hunt.choose=function(...)
    local _, scored=choose(...)
    for _,s in ipairs(scored) do if s.map==map.const and s.time=="nite" then return s,scored end end
    error("tower missing")
end
-- Exercise the two team reads and catcher simulation without the menus.
Hunt.role_species=function() C.for_team({}) end
Hunt.role_catch=function() C.for_team({}) end
Hunt.training={next=function()
    local need={}
    for _,c in ipairs(Goals.plan(section,C.all(),{}).catch) do need[c.species]=c.need>0 end
    Sweet.band({species=12,level=17,dvs={42,170},moves={33,93,79}},Sweet.targets(section,need))
end}
local framesAdvanced, nested = 0, false
emu={frameadvance=function()
    local _, main = coroutine.running()
    if not main then
        nested=true
        error("frameadvance inside a worker")
    end
    framesAdvanced=framesAdvanced+1
end}
B.quiet=true
B.BUDGET=0.003/3
-- Measure from the run callback returning through planning the next route.
-- One local millisecond models three milliseconds on the VPS.
local function run(pace,kind)

    here={map=key,x=pair[1],y=pair[2]}
    math.randomseed(745)
    local n, started, frames, elapsed, plans=0,nil,nil,nil,0
    Hunt.side_trip=function() if started then plans=plans+1 end end
    walker.go=function(target,o)
        if started then assert(world.route(here,target,{flag=flag})) end
        here={map=key,x=target.x,y=target.y}
        n=n+1
        if n==pace then
            if kind~="walk" then walker.battles=(walker.battles or 0)+1 end
            if kind=="catch" then o.on_caught(16,5,true)
            elseif kind=="shiny" then o.on_shiny(16,5,true)
            elseif kind=="run" then o.on_battle_over(16,5)
            end
            started=os.clock()
            B.quiet=false
            B.mark()
            B.enabled,B.quiet,B.passed=true,true,0
        elseif started then
            frames,elapsed=B.passed,os.clock()-started
            B.enabled=false
            return false,"done"
        end
        return true
    end
    local _,why=Hunt.run(section,{should_stop=function() return n>pace end})
    assert(why=="done",tostring(why))
    return frames,elapsed,plans
end
for _,case in ipairs({{1,"run"},{30,"run"},{30,"walk"},{30,"catch"},{30,"shiny"}}) do
    local frames,time=0,0
    for i=1,20 do
        local f,t,p=run(table.unpack(case))
        frames,time=frames+f,time+t
        if not BASE then
            local unchanged=case[1]<Hunt.PACES
            assert(p==(unchanged and 0 or 1),case[2])
        end
    end
    print(case[2],case[1],frames.." yields/20",time*1000/20 .." ms local mean")
end

-- Two pace steps per simulated second. Reset the budget at each landing,
-- as the emulator does. Include the catch callback. Count routing
-- separately: it starts inside Walker.go, after the round boundary.
local realTime = os.time
local n, plans, reminders, runs, routes = 0, 0, 0, 0, 0
local active = 0x2D10
local partial = string.char(19)..raw:sub(2,20)..string.char(255)..raw:sub(22)
local caught, phase = false, nil
local dv = 23+32*19+21
local shinyBox = raw:sub(1,dv-1)..string.char(42,170)..raw:sub(dv+2)
state.read8=function(addr) return wram[addr] or 0 end
local health, orders, centers = 0,0,0
walker.bag={party=function()
    health=health+1
    return {{species=16,hp=wram[0xDD02],maxhp=100,status=0}}
end}
walker.nearest_center=function() return {key=key} end
walker.center_name=function() return "test Center" end
walker.heal_at=function() centers=centers+1; wram[0xDD02]=100 end
Hunt.training.ensure_order=function() orders=orders+1 end
memory.readbyte=function() return caught and 20 or 19 end
memory.read_bytes_as_binary_string=function(off)
    if off==active then return caught and shinyBox or partial end
    return raw
end
memory.hash_region=function(off,size,domain)
    if off==active then return caught and "full" or "partial" end
    if domain=="WRAM" then
        local hash="stable"
        for addr,value in pairs(wram) do
            local delta=addr-0xC000-off
            if delta>=0 and delta<size then hash=hash.."|"..value end
        end
        return hash
    end
    return "stable"
end
os.time=function() return 10000+n//2 end
state.clock=function() return 1,1,n//120 end
local minutesLeft=Hunt.minutes_left
Hunt.minutes_left=function(...)
    reminders=reminders+1
    return minutesLeft(...)
end
-- Observe the inputs without introducing another collection scan.
local plan, counts=Goals.plan, {}
local refreshed, reserveWindows = nil, {}
walker.supply = {refresh=function(owned)
    if B.worker then
        refreshed = owned
        reserveWindows[os.time() // 300] = true
    end
end}
Goals.plan=function(sec,owned,opts)
    if refreshed then
        assert(owned == refreshed, "reserve and hunt must share ownership")
        refreshed = nil
    end
    local result=plan(sec,owned,opts)
    counts[result]=#owned
    return result
end
local seen={}
local original=Hunt.choose
Hunt.choose=function(...)
    if select(3,...)=="nite" then
        plans=plans+1
        seen[plans]={pace=n, count=counts[select(2,...)]}
    end
    return original(...)
end
Hunt.side_trip=noop
-- NORMAL_BENCH skips the deliberate stall for measuring ordinary cap hits.
-- Otherwise force the first check to span a battle even on a fast host.
local slow=not NORMAL_BENCH
local initialCaps=Hunt.planFallbacks or 0
Hunt.side_due=function()
    if slow and B.worker then
        for i=1,96 do coroutine.yield() end
        slow=false
    end
    return false
end
here={map=key,x=pair[1],y=pair[2]}
math.randomseed(745)
B.enabled=false
local slices=0
local initialFrames=framesAdvanced
local check=B.check
B.check=function()
    if B.worker and B.exhausted() then slices=slices+1 end
    check()
end
walker.go=function(target,o)
    local before=B.passed
    if n>0 then assert(world.route(here,target,{flag=flag,pacing=true})) end
    routes=routes+B.passed-before
    if target.onMoving then
        for i=1,6 do
            B.quiet=false
            B.mark()
            B.quiet=true
            target.onMoving()
        end
    end
    if n==1200 then return false,"done" end
    here={map=key,x=target.x,y=target.y}
    n=n+1
    B.quiet=false
    B.mark()
    B.enabled,B.quiet=true,true
    wram[0xDC73]=(wram[0xDC73]+1)%256
    if n==1 then B.passed=0 end
    if n==120 and not BASE then
        assert(not slow and plans>=2 and health>=2,"step and battle changes starved the next round")
    end
    if n==330 then
        local beforeCatch=C.catch_counts and C.catch_counts()
        caught=true
        if beforeCatch then assert(C.catch_counts()==beforeCatch+1) end
        local old=phase
        o.on_shiny(16,5,true)
        assert(phase==old+1,"needed shiny must count before on_shiny returns")
    elseif n%15==0 then
        runs=runs+1
        if n==810 then wram[0xDD02]=1
        elseif wram[0xDD02]>1 then wram[0xDD02]=wram[0xDD02]==99 and 98 or 99 end
        walker.battles=walker.battles+1
        o.on_battle_over(16,5)
    end
    return true
end
local _,why=Hunt.run(section,{on_phase=function(value) phase=value end})
walker.supply = nil
B.enabled=false
os.time=realTime
assert(why=="done",tostring(why))
print("600 seconds",n.." paces",runs.." runs",plans.." plans",reminders.." clock checks",(B.passed-routes).." boundary yields",routes.." route yields",slices.." worker yields")
if not BASE then
    assert(reserveWindows[34] and reserveWindows[35], "missed moving reserve refresh")
    local caps=(Hunt.planFallbacks or 0)-initialCaps
    print("Planning fallbacks",caps,"fallback frames",framesAdvanced-initialFrames-B.passed)
    if not NORMAL_BENCH then assert(caps>=1,"forced delay missed the cap") end
    print("Round duties",health,orders,centers)
    assert(not slow and plans>=10 and reminders>=10 and health>=plans and orders>=2 and centers==1)
    assert(seen[#seen].count==seen[1].count+1)
end
walker.bag,walker.heal_at,Hunt.training.ensure_order=nil,nil,nil
Hunt.PACES=1

-- Invalidate a running job on the very next landing. No stale plan may
-- be published after a priority request: the round starts over there and
-- then, thought out while the player paces on - never standing - and with
-- the party and the box full not a pace more.
if not BASE then
    -- Keep work pending until the priority event lands.
    -- (the budget itself isn't what's tested here: never used up - with the
    -- real clock's 1 ms steps a slice was skipped now and then, and an
    -- event "was late" one run in ten)
    local landed
    local exhaustedWas = B.exhausted
    B.exhausted = function() return false end
    Hunt.side_due=function() coroutine.yield(); return landed end
    for _,event in ipairs({"rotation","chat","Joey","box","Center","midnight","retry","rematch","swarm"}) do
        local steps, day, time, ready=0,1,"NITE",false
        landed=false
        here={map=key,x=pair[1],y=pair[2]}
        os.time=function() return 10000+steps end
        state.time_of_day=function() return time end
        state.clock=function() return day,1,0 end
        Hunt.joey={look_after=noop,ready=function() return ready end,
            RETRY_MINUTES=1,state={joeyTriedAt=event=="retry" and 9942 or nil}}
        Hunt.callers={TRAINERS={ralph={ready={},swarm={}}},look_after=noop,
            ready=function() return event=="rematch" and steps>=2 end,
            swarm_on=function() return event=="swarm" and steps>=2 end}
        Hunt.side_trip=function()
            if landed then return "priority" end
        end
        walker.go=function(target,o)
            steps=steps+1
            assert(steps<=(event=="box" and 2 or 3),event.." was late")
            here={map=key,x=target.x,y=target.y}
            if steps==1 then
                B.enabled=true
            elseif steps==3 then
                -- (the new round's own thinking: a pace on, not a stand)
                assert(target.onMoving,event.." stood still to think")
                B.quiet=false
                B.mark()
                B.quiet=true
                target.onMoving()
            else
                assert(target.onMoving)
                B.quiet=false
                B.mark()
                B.quiet=true
                target.onMoving()
                landed=true
                if event=="rotation" then time="DAY"
                elseif event=="chat" then Hunt.switch_want={}
                elseif event=="Joey" then ready=true
                elseif event=="Center" then Hunt.needCenter="test"
                elseif event=="midnight" then day=2
                elseif event=="box" then
                    state.read8=function(addr) return addr==0xDCD7 and 6 or 0 end
                    o.on_shiny(16,5,true)
                end
            end
            return true
        end
        local _,reason=Hunt.run(section,{})
        assert(reason=="priority",event)
        B.enabled=false
        state.read8=function() return 0 end
        Hunt.switch_want,Hunt.needCenter=nil,nil
    end
    os.time=realTime
    B.exhausted = exhaustedWas
    print("Priority checks passed")
end

-- Chat's vote for another spot is answered at the next round's start - not
-- after that round's thinking has had its paces (kept going here until
-- the vote is answered): a battle met on one of them must not keep chat
-- waiting. With nothing else new it's a yes from the last round's own view,
-- before any thinking; with something caught since, that one round thinks
-- on the spot first (as every round with a request did before) - either
-- way without a pace in between.
if not BASE then
    local exhaustedWas, roleWas = B.exhausted, Hunt.role_species
    B.exhausted = function() return false end
    -- "off the grass": it's on another map when the vote comes (on its way back
    -- from a trip) - from the answer on not one pace goes to the old spot.
    -- "rolled meanwhile": that round's own roll lands on chat's spot too -
    -- still a move, not "there already". "caught on a trip": what was caught
    -- after the plan was made counts as something caught since.
    local chooseWas=Hunt.choose
    for _,case in ipairs({"vote","caught meanwhile","off the grass","rolled meanwhile","caught on a trip"}) do
        local away=case=="off the grass" and assert(world.key_of("VioletCity"))
        local tripped=false
        if case=="caught on a trip" then
            Hunt.joey={ready=function() return false end,look_after=function(jo)
                if not tripped then tripped=true; jo.on_caught(16,5,true) end
            end}
        end
        Hunt.choose=function(...)
            local s,scored=chooseWas(...)
            if case=="rolled meanwhile" and Hunt.switch_want then
                for _,e in ipairs(scored) do if e.id==Hunt.switch_want.id and e.time=="nite" then s=e end end
            end
            return s,scored
        end
        local steps, answer, said, yields, votedAt, looks = 0, nil, nil, 0, nil, 0
        here={map=key,x=pair[1],y=pair[2]}
        os.time=function() return 10000+steps end
        state.time_of_day=function() return "NITE" end
        state.clock=function() return 1,1,0 end
        if case~="caught on a trip" then Hunt.joey=nil end
        Hunt.callers,Hunt.side_trip=nil,nil
        Hunt.switch_want,Hunt.switch_info=nil,nil
        local votes=case=="caught on a trip" and 1 or 3
        Hunt.side_due=function()
            while votedAt and not answer and yields<60 do yields=yields+1; coroutine.yield() end
            return false
        end
        -- (a round's own look, after the vote: the team read)
        Hunt.role_species=function(...)
            if votedAt and not answer then looks=looks+1 end
            -- (the round after the answer goes on thinking for a few paces)
            if away and answer and B.worker then for _=1,30 do coroutine.yield() end end
            return roleWas(...)
        end
        walker.go=function(target,o)
            steps=steps+1
            assert(steps<40,case..": the vote was never answered")
            here={map=target.map,x=target.x,y=target.y}
            B.enabled=true
            if away and answer then
                assert(target.map~=key,"walked back to the old spot after the answer")
                answer.paces=(answer.paces or 0)+1
                here={map=away,x=20+answer.paces%2,y=20}
                if target.onMoving then
                    B.quiet=false
                    B.mark()
                    B.quiet=true
                    target.onMoving()
                end
                if answer.paces<4 then return true,"paused" end
            end
            if answer then
                -- (where it walks once chat has its yes: the spot voted for)
                answer.went=target.map
                return false,"answered"
            end
            if away and steps>=2 then here={map=away,x=20,y=20} end
            if steps==votes then
                local info=assert(Hunt.switch_info,"no poll data after a round")
                assert(info.can and info.options[1],"nowhere else to vote for: "..tostring(info.why))
                if case=="caught meanwhile" or case=="rolled meanwhile" then o.on_caught(16,5,true) end
                votedAt=steps
                Hunt.switch_want={id=info.options[1].id,name=info.options[1].name,
                    done=function(where,why) answer={where=where,why=why,step=steps,yields=yields,looks=looks} end}
            end
            if target.onMoving then
                B.quiet=false
                B.mark()
                B.quiet=true
                target.onMoving()
            end
            return true
        end
        local okRun,_,why=pcall(Hunt.run,section,{say=function(t) if tostring(t):find("^Chat voted to switch location: leaving") then said=t end end})
        B.enabled=false
        assert(okRun,tostring(_))
        assert(why=="answered",case..": "..tostring(why))
        assert(answer.where and said,case..": the vote wasn't taken ("..tostring(answer.why)..")")
        assert(answer.step==votedAt and answer.yields<60,string.format("%s: the vote waited for the round's paces (%d steps, %d slices)",case,answer.step-votedAt,answer.yields))
        -- (the roll here always says "the tower": chat's spot is put there all the same)
        assert(answer.went and answer.went~=key,case..": told chat yes and stayed")
        if case=="vote" or away then
            assert(answer.looks==0,"a plain vote waited for the round to look again")
        else
            assert(answer.looks>=1,"a vote after a catch was taken from the old view")
        end
    end
    Hunt.role_species,Hunt.choose,Hunt.joey=roleWas,chooseWas,nil
    Hunt.switch_want,Hunt.switch_info=nil,nil
    B.exhausted = exhaustedWas
    os.time=realTime
    print("Chat vote checks passed")

    -- The spot kept across a restart: chat's pick ends when it would have,
    -- and a roll from another day isn't taken up again.
    local file=(TMP or os.getenv("TEMP") or "."):gsub("\\","/").."/hunt_pace_roll.txt"
    local clockWas=state.clock
    state.clock=function() return 1,20,0 end
    os.time=function() return 2000000 end
    local began=2000000-16*3600         -- (4 AM, at 8 PM)
    Hunt.ROLL_FILE=file
    local function restart(text)
        if text then
            local f=assert(io.open(file,"w")); f:write(text,"\n"); f:close()
        end
        local ended,poll=false,nil
        here={map=key,x=pair[1],y=pair[2]}
        walker.go=function() return false,"done" end
        local _,why=Hunt.run(section,{say=function(t) if tostring(t):find("^Chat's pick has had its time") then ended=true end end})
        assert(why=="done",tostring(why))
        local f=assert(io.open(file,"r")); local line=f:read("l"); f:close()
        return ended,line
    end
    local head=section.name.."|nite|"..map.const.."|"
    assert(restart(head.."1999999|"..began),"chat's pick from before the restart never ended")
    local ended,line=restart(head.."2003000|"..began)
    assert(not ended and line==head.."2003000|"..began,"chat's pick lost its limit: "..line)
    ended,line=restart(head.."1999999|"..(began-86400))
    assert(not ended and line==head.."0|"..began,"yesterday's roll was used again: "..line)
    Hunt.ROLL_FILE=nil
    os.remove(file)
    os.time,state.clock=realTime,clockWas
end

if not BASE then
    -- Give every moving frame zero budget. The second round still has to
    -- reach training, and the rest of that round must run synchronously.
    local steps, caps = 0, Hunt.planFallbacks or 0
    local exhausted = B.exhausted
    Hunt.joey,Hunt.callers,Hunt.side_trip=nil,nil,nil
    local fallbackFrames=framesAdvanced
    Hunt.side_due=function() B.check(); return false end
    here={map=key,x=pair[1],y=pair[2]}
    walker.go=function(target)
        steps=steps+1
        here={map=key,x=target.x,y=target.y}
        if steps==1 then
            B.enabled=true
            B.exhausted=function() return true end
        elseif steps<=13 then
            assert(target.onMoving)
            target.onMoving()
        else
            assert(not target.onMoving and Hunt.planFallbacks==caps+1)
            return false,"bounded"
        end
        return true
    end
    local _,reason=Hunt.run(section,{})
    assert(reason=="bounded",reason)
    assert(not nested and framesAdvanced>fallbackFrames,"fallback must advance on main")
    B.enabled,B.exhausted=false,exhausted

    -- With enough budget, even a full round should use no extra step.
    steps=0
    local fast=false
    B.exhausted=function() return false end
    Hunt.side_due=function() fast=B.worker~=nil; return false end
    walker.go=function(target)
        steps=steps+1
        assert(not target.onMoving,"fast calculation consumed a pace")
        here={map=key,x=target.x,y=target.y}
        B.enabled=true
        if steps==2 then return false,"fast" end
        return true
    end
    local _,quick=Hunt.run(section,{})
    assert(quick=="fast" and fast)
    B.enabled=false

    -- The next step after an errand should still carry background work.
    -- A full box goes straight to the Center - once; the round's thinking
    -- comes with the paces after it, never standing.
    B.exhausted=function() return false end
    Hunt.side_due=function() coroutine.yield(); return false end
    for _,event in ipairs({"Joey","retry","day","full box"}) do
        local day, ready, handled, visits=1,true,false,0
        steps=0
        here={map=key,x=pair[1],y=pair[2]}
        state.clock=function() return day,1,0 end
        os.time=function() return handled and 10005 or 10000 end
        Hunt.role_catch=function()
            if handled and B.worker then coroutine.yield() end
        end
        local calls=event=="retry" and {ralph={at=9945}} or {}
        Hunt.joey={ready=function() return ready end,look_after=function(jo)
            if steps==0 or handled then return end
            handled=true
            if event=="Joey" then ready=false
            elseif event=="day" then day=2
            elseif event=="full box" then
                state.read8=function(addr) return addr==0xDCD7 and 6 or 0 end
                jo.on_shiny(16,5,true)
            end
        end}
        Hunt.callers={state={calls=calls},CALL_RETRY_MINUTES=1,look_after=function()
            if handled and event=="retry" then calls.ralph.at=os.time() end
        end}
        walker.bag={party=function() return {} end}
        walker.heal_at=function()
            visits=visits+1
            state.read8=function() return 0 end
        end
        walker.go=function(target)
            steps=steps+1
            assert(steps<12,event)
            here={map=key,x=target.x,y=target.y}
            B.enabled=true
            if handled then
                assert(target.onMoving,event.." caused a synchronous round")
                if event=="full box" then assert(visits==1) end
                return false,"resumed"
            end
            if target.onMoving then
                B.quiet=false
                B.mark()
                B.quiet=true
                target.onMoving()
            end
            return true
        end
        local _,why=Hunt.run(section,{})
        assert(why=="resumed",tostring(why))
        B.enabled=false
    end
    B.exhausted=exhausted
    os.time=realTime
    print("Planning limit and errand checks passed")
end

assert(not nested,"nested frameadvance was caught by pcall")
