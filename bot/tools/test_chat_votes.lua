-- test_chat_votes.lua - YouTube chat's polls, offline: where the hunt goes
-- next (!switchlocation) and who leads (!switchlead) - data/chat_poll.lua's
-- rules, data/chat.lua's reading of the chat reader's file (with stand-ins
-- for the overlay and the hunt), and the spots' short names for the box
-- (data/hunt.lua's short_label). Run it with the replay tests' Lua:
--   powershell -NoProfile -File replay\run_lua.ps1 -LuaDll "<BizHawk>\dll\lua54.dll"
--     -Script bot\tools\test_chat_votes.lua -Prelude "BOT=[[<folder>/bot]] TMP=[[<a folder>]]"
-- Returns "OK n checks" or the failures.

package.path = BOT .. "/modules/?.lua;" .. package.path
local P = dofile(BOT .. "/modules/data/chat_poll.lua")

local fails, checks = {}, 0
local function check(name, cond, got)
    checks = checks + 1
    if not cond then fails[#fails + 1] = name .. (got ~= nil and (" (got " .. tostring(got) .. ")") or "") end
end
local function says(out) local t = {}; for _, e in ipairs(out) do if e.say then t[#t + 1] = e.say end end; return table.concat(t, " | ") end
local function has(out, key) for _, e in ipairs(out) do if e[key] then return true end end return false end
local function request(out) for _, e in ipairs(out) do if e.request then return e.request end end end

-- ---- the lead poll's rules
do
    local env = {can = true, lead = "Totodile", options = {{fp = "f1", name = "Furret", level = 12}, {fp = "f2", name = "Zubat", level = 10},
        {fp = "f3", name = "Zubat", level = 7}, {fp = "f4", name = "Butterfree", level = 15}}}
    local s = P.new({window = 120, min_votes = 2, cooldown = 3600, retry = 900}, P.LEAD)
    check("poll: a number does nothing before a poll", #P.command(s, 10, "a", "1", env) == 0 and s.phase == "idle" and P.view(s) == nil)
    check("poll: the other poll's command does nothing", #P.command(s, 10, "a", "switchlocation", env) == 0 and s.phase == "idle")
    local out = P.command(s, 100, "a", "switchlead", env)
    check("poll: three of the party and NO CHANGE", s.phase == "open" and #s.options == 4 and s.options[4] == "NO CHANGE", table.concat(s.options, ","))
    check("poll: two of a kind get their level", s.options[1] == "FURRET" and s.options[2] == "ZUBAT L10" and s.options[3] == "ZUBAT L7", table.concat(s.options, ","))
    check("poll: said with the numbers", says(out):find("who leads? 1 FURRET, 2 ZUBAT L10, 3 ZUBAT L7, 4 NO CHANGE", 1, true) and says(out):find("2 minutes", 1, true), says(out))
    local v = P.view(s)
    check("poll: the box", v.kind == "poll" and v.question == "WHO LEADS?" and #v.options == 4 and v.votes[1] == 0 and v.result == nil and v.ends == 220
        and v.howto[1] == "Type 1 to 4" and v.howto[2] == "to pick the lead!" and v.id:find("^lead%-"), v.id)
    P.command(s, 110, "a", "1", env); P.command(s, 111, "b", "2", env); P.command(s, 112, "c", "2", env)
    P.command(s, 113, "a", "2", env)       -- (a changes their mind)
    P.command(s, 114, "d", "9", env)       -- (no such option)
    P.command(s, 115, "e", "switchlead", env)
    check("poll: one vote each, the last one counts", s.votes[1] == 0 and s.votes[2] == 3 and P.view(s).votes[2] == 3 and s.votes[4] == 0, s.votes[2])
    check("poll: open till its time", #P.tick(s, 219) == 0 and s.phase == "open")
    out = P.tick(s, 220)
    check("poll: the winner asked of the hunt", s.phase == "passed" and request(out) and request(out).fp == "f2" and says(out):find("ZUBAT L10 into the lead (3 of 3 votes)", 1, true), says(out))
    check("poll: the box shows the winner, counted from 0", P.view(s).result == 1)
    P.command(s, 221, "f", "1", env)
    check("poll: votes after its end don't count", s.votes[1] == 0)
    P.answered(s, 230, true)
    check("poll: done - an hour till the next", s.phase == "done" and s.nextAt == 230 + 3600)
    P.tick(s, 259)
    check("poll: the result stays 30 s", P.view(s) ~= nil)
    P.tick(s, 260)
    check("poll: then gone", P.view(s) == nil)
    out = P.command(s, 300, "a", "switchlead", env)
    check("poll: none during the cooldown", s.phase == "idle" and says(out):find("new lead - the next poll opens in", 1, true), says(out))
    check("poll: the cooldown line only once in a while", #P.command(s, 310, "b", "lead", env) == 0 and #P.command(s, 300 + 600, "b", "lead", env) == 1)
    -- too few
    local t = 230 + 3600
    P.command(s, t, "a", "lead", env)
    check("poll: a new id for a new poll", P.view(s).id ~= v.id)
    P.command(s, t + 1, "a", "1", env)
    out = P.tick(s, t + 120)
    check("poll: too few votes - no change", s.phase == "done" and P.view(s).result == 3 and not has(out, "request") and says(out):find("1 vote (2 needed)", 1, true) and says(out):find("Totodile stays in front", 1, true), says(out))
    check("poll: a shorter wait after no change", s.nextAt == t + 120 + 900)
    -- a tie
    local s2 = P.new({window = 60, min_votes = 2}, P.LEAD)
    P.command(s2, 0, "a", "switchlead", env)
    P.command(s2, 1, "a", "1", env); P.command(s2, 2, "b", "3", env)
    out = P.tick(s2, 60)
    check("poll: a tie - no change", s2.phase == "done" and P.view(s2).result == 3 and says(out):find("a tie", 1, true), says(out))
    -- the last line wins
    local s3 = P.new({window = 60, min_votes = 2}, P.LEAD)
    P.command(s3, 0, "a", "switchlead", {can = true, lead = "Totodile", options = {{fp = "f1", name = "Furret"}}})
    check("poll: one other - two lines", #s3.options == 2 and P.view(s3).howto[1] == "Type 1 or 2", #s3.options)
    P.command(s3, 1, "a", "2", env); P.command(s3, 2, "b", "2", env); P.command(s3, 3, "c", "1", env)
    out = P.tick(s3, 60)
    check("poll: NO CHANGE can win", s3.phase == "done" and P.view(s3).result == 1 and not has(out, "request") and says(out):find("no change", 1, true), says(out))
    -- the bot can't
    local s4 = P.new({window = 60, min_votes = 1}, P.LEAD)
    out = P.command(s4, 0, "a", "switchlead", {can = false, why = "a target here can run away - the trapper leads", options = {}})
    check("poll: not where a target can get away", s4.phase == "idle" and says(out):find("the trapper leads", 1, true), says(out))
    P.command(s4, 5, "a", "switchlead", {can = true, options = {}})
    check("poll: nobody to pick - none", s4.phase == "idle")
    check("poll: no word from the hunt - none", #P.command(s4, 5, "a", "switchlead", nil) == 0 and s4.phase == "idle")
    P.command(s4, 700, "a", "switchlead", env)
    P.command(s4, 701, "a", "1", env)
    out = P.tick(s4, 760)
    check("poll: one vote enough when set so", s4.phase == "passed" and has(out, "request"))
    out = P.answered(s4, 770, false, "the bot is training its team")
    check("poll: the winner couldn't be done", s4.phase == "done" and says(out):find("training its team", 1, true) and s4.nextAt == 770 + 300, says(out))
    local s5 = P.new({window = 60, min_votes = 1}, P.LEAD)
    P.command(s5, 0, "a", "switchlead", env); P.command(s5, 1, "a", "1", env)
    P.tick(s5, 60)
    out = P.tick(s5, 60 + 901)
    check("poll: the hunt never answered - given up", has(out, "cancel") and s5.phase == "done")
    check("spans", P.span(4320) == "1h 12m" and P.span(7200) == "2h" and P.span(600) == "10 minutes" and P.span(20) == "1 minute" and P.span(7199) == "2h", P.span(7199))
    local bad = P.new({min_votes = 0, window = "x"}, P.LEAD)
    check("bad settings fall back", bad.cfg.min_votes == 1 and bad.cfg.window == 120)
end

-- ---- the location poll's rules (the same poll, its own words and numbers)
do
    local env = {can = true, lead = "ROUTE 31", options = {{id = "DARK_CAVE_VIOLET_ENTRANCE", name = "DARK CAVE"}, {id = "ROUTE_30", name = "ROUTE 30"},
        {id = "SPROUT_TOWER_2F", name = "SPROUT 2F"}, {id = "ROUTE_36", name = "ROUTE 36"}}}
    local s = P.new(nil, P.PLACE)
    check("place: its own numbers", s.cfg.window == 180 and s.cfg.min_votes == 5 and s.cfg.cooldown == 7200 and s.cfg.retry == 1800)
    check("place: the lead's command does nothing", #P.command(s, 0, "a", "switchlead", env) == 0 and s.phase == "idle")
    local out = P.command(s, 1000, "a", "switchlocation", env)
    check("place: three spots and STAY HERE", s.phase == "open" and table.concat(s.options, ",") == "DARK CAVE,ROUTE 30,SPROUT 2F,STAY HERE", table.concat(s.options, ","))
    check("place: said", says(out):find("where next? 1 DARK CAVE, 2 ROUTE 30, 3 SPROUT 2F, 4 STAY HERE. Type the number within 3 minutes", 1, true), says(out))
    local v = P.view(s)
    check("place: the box", v.question == "WHERE NEXT?" and v.howto[2] == "to pick the spot!" and v.ends == 1180 and v.id:find("^place%-"), v.id)
    for i, u in ipairs({"a", "b", "c", "d"}) do P.command(s, 1001 + i, u, i <= 3 and "2" or "1", env) end
    out = P.tick(s, 1180)
    check("place: four votes aren't five", s.phase == "done" and not has(out, "request") and says(out):find("4 votes (5 needed) - the hunt stays at ROUTE 31", 1, true), says(out))
    check("place: half an hour till the next", s.nextAt == 1180 + 1800)
    P.tick(s, 1210)
    local t = 1180 + 1800
    P.command(s, t, "a", "switch", env)
    check("place: !switch opens it too", s.phase == "open")
    for i, u in ipairs({"a", "b", "c", "d", "e"}) do P.command(s, t + i, u, i <= 3 and "2" or "1", env) end
    out = P.tick(s, t + 180)
    check("place: the winner asked of the hunt", s.phase == "passed" and request(out) and request(out).id == "ROUTE_30" and says(out):find("Chat voted for ROUTE 30 (3 of 5 votes)", 1, true), says(out))
    P.answered(s, t + 200, true)
    check("place: moved - two hours till the next", s.phase == "done" and s.nextAt == t + 200 + 7200)
    local s2 = P.new({min_votes = 1, window = 60}, P.PLACE)
    P.command(s2, 0, "a", "switchlocation", env); P.command(s2, 1, "a", "4", env)
    out = P.tick(s2, 60)
    check("place: STAY HERE can win", s2.phase == "done" and not has(out, "request") and says(out):find("Chat voted to stay", 1, true), says(out))
    local s3 = P.new({min_votes = 1, window = 60}, P.PLACE)
    out = P.command(s3, 0, "a", "switchlocation", {can = false, why = "a swarm is on", options = {}})
    check("place: not during a swarm", s3.phase == "idle" and says(out):find("Chat asked to switch location - not now: a swarm is on", 1, true), says(out))
    P.command(s3, 700, "a", "switchlocation", env); P.command(s3, 701, "a", "1", env)
    P.tick(s3, 760)
    out = P.answered(s3, 770, false, "that spot has nothing for the bot right now")
    check("place: the winner fell through", s3.phase == "done" and says(out):find("nothing for the bot right now", 1, true) and s3.nextAt == 770 + 300, says(out))
    -- both cooldowns in one file, a line each
    s.nextAt = 111
    local lead = P.new(nil, P.LEAD)
    lead.nextAt = 222
    local text = P.keep(s) .. P.keep(lead)
    local a, b = P.new(nil, P.PLACE), P.new(nil, P.LEAD)
    P.restore(a, text); P.restore(b, text)
    check("the two cooldowns kept apart", a.nextAt == 111 and b.nextAt == 222 and text == "next=111\nlead_next=222\n", text)
    P.restore(a, "lead_next=999\n")
    check("the lead's line isn't the location's", a.nextAt == 111)
end

-- ---- data/chat.lua: the reader's file, the box, the hunt
do
    local posted, said = {}, {}
    package.loaded["data.overlay"] = {vote = function(v) posted[#posted + 1] = v == nil and "off" or v; return true end}
    local hunt = {}
    hunt.switch_info = {can = true, here = "Route 31", lead = "ROUTE 31", options = {{id = "ROUTE_30", name = "ROUTE 30"}, {id = "SPROUT_TOWER_2F", name = "SPROUT 2F"}}}
    hunt.lead_info = {can = true, lead = "Totodile", options = {{fp = "f1", name = "Furret", level = 12}, {fp = "f2", name = "Zubat", level = 10}}}
    package.loaded["data.hunt"] = hunt
    package.loaded["data.chat_poll"] = P
    local Chat = dofile(BOT .. "/modules/data/chat.lua")
    local file, settings, state = TMP .. "/chat_inbox.tsv", TMP .. "/youtube.txt", TMP .. "/chat_votes_state.txt"
    Chat.close()
    os.remove(file); os.remove(state)
    local f = io.open(settings, "w")
    f:write("# test\napi_key = SECRET\nswitch_votes = 2\nswitch_minutes=1\n switch_cooldown_minutes = 3 \nswitch_hold_minutes = 45\nlead_minutes = 1\nlead_min_votes = 2\nlead_cooldown_minutes = 30\n")
    f:close()
    local now = 1000
    local function add(lines) local h = io.open(file, "ab"); h:write(lines); h:close() end
    local function setup() Chat.setup({file = file, settings = settings, state = state, say = function(t) said[#said + 1] = t end, now = function() return now end, every = 1}) end
    add("900\told\t\tswitchlocation\tOld\n")            -- (before it started: never read)
    setup()
    Chat.tick()
    check("chat: lines from before the start aren't read", #said == 0 and Chat.place.phase == "idle")
    check("chat: a box left by an earlier run is switched off at the start", #posted == 1 and posted[1] == "off")
    check("chat: the settings file's numbers", Chat.place.cfg.min_votes == 2 and Chat.place.cfg.window == 60 and Chat.place.cfg.cooldown == 180 and Chat.hold == 45 * 60
        and Chat.lead.cfg.window == 60 and Chat.lead.cfg.cooldown == 1800, Chat.place.cfg.window)
    check("chat: the key never leaves the file", not tostring(Chat.settings_seen and Chat.settings_seen.api_key):find("SECRET", 1, true))
    add("1000\tUCa\t\tswitchlocation\tAsh K.\n1000\tUCb\t\thello\tB\n1000\tUCa\t\t1\tAsh K.\n")
    add("800\tUCz\t\t2\tLate\n")                         -- (an old line: skipped)
    add("1000\tUCc\t\t")                                 -- (half a line: waits)
    Chat.tick()
    check("chat: the location poll opened", Chat.place.phase == "open" and Chat.place.votes[1] == 1 and Chat.place.votes[2] == 0, Chat.place.phase)
    check("chat: its box posted", #posted == 2 and posted[2].kind == "poll" and posted[2].question == "WHERE NEXT?" and #posted[2].options == 3 and posted[2].votes[1] == 1, #posted)
    check("chat: said in the log", #said == 1 and said[1]:find("1 ROUTE 30, 2 SPROUT 2F, 3 STAY HERE", 1, true), said[1])
    now = 1005
    Chat.tick()
    check("chat: nothing new, nothing posted again", #posted == 2)
    add("2\tC\n")
    Chat.tick()
    check("chat: the half line counted once whole", Chat.place.votes[2] == 1 and posted[#posted].votes[2] == 1, Chat.place.votes[2])
    add("1006\tUCd\t\tswitchlead\tD\n1006\tUCd\t\t2\tD\n")
    Chat.tick()
    check("chat: no lead poll while this one runs - and the number is a vote here", Chat.lead.phase == "idle" and Chat.place.votes[2] == 2 and said[#said]:find("the location poll is running", 1, true), said[#said])
    now = 1060
    Chat.tick()
    check("chat: the winner asked of the hunt, with the pick's time", Chat.place.phase == "passed" and hunt.switch_want and hunt.switch_want.id == "SPROUT_TOWER_2F" and hunt.switch_want.hold == 45 * 60, Chat.place.phase)
    check("chat: the box shows the winner", posted[#posted].result == 1)
    now = 1070
    hunt.switch_want.done("Sprout Tower 2F")
    hunt.switch_want = nil
    Chat.tick()
    local kept = io.open(state, "r")
    local text = kept and kept:read("a") or ""
    if kept then kept:close() end
    check("chat: the cooldowns kept in a file", text:find("^next=" .. (1070 + 180) .. "\n") and text:find("lead_next=0", 1, true), text)
    now = 1101
    Chat.tick()
    check("chat: the box switched off after the result", posted[#posted] == "off")
    -- the lead poll, and the location poll held off meanwhile
    add("1101\tUCa\t\tswitchlead\tA\n")
    Chat.tick()
    check("lead: the poll opened", Chat.lead.phase == "open" and posted[#posted].question == "WHO LEADS?" and #posted[#posted].options == 3, Chat.lead.phase)
    now = 1070 + 181
    add(now .. "\tUCb\t\tswitchlocation\tB\n" .. now .. "\tUCa\t\t2\tA\n" .. now .. "\tUCb\t\t2\tB\n" .. now .. "\tUCc\t\t1\tC\n")
    Chat.tick()
    check("lead: no location poll while it runs", Chat.place.phase == "idle" and Chat.lead.votes[2] == 2 and Chat.lead.votes[1] == 1, Chat.lead.votes[2])
    now = 1101 + 60
    Chat.tick()
    check("lead: the winner asked of the hunt", Chat.lead.phase == "passed" and hunt.lead_want and hunt.lead_want.fp == "f2" and hunt.lead_want.name == "Zubat", Chat.lead.phase)
    hunt.lead_want.done(true)
    hunt.lead_want = nil
    Chat.tick()
    kept = io.open(state, "r")
    text = kept and kept:read("a") or ""
    if kept then kept:close() end
    check("lead: both cooldowns in the file", text:find("lead_next=" .. (1161 + 1800), 1, true) and text:find("^next=" .. (1070 + 180) .. "\n"), text)
    -- a restart: the cooldowns read back; a file made later is read from its start
    Chat.close()
    os.remove(file)
    now = 1161 + 1801
    said = {}
    setup()
    check("chat: the cooldowns read back after a restart", Chat.place.nextAt == 1070 + 180 and Chat.lead.nextAt == 1161 + 1800, Chat.place.nextAt)
    Chat.tick()
    add(now .. "\tUCa\t\tswitch\tA\n")
    Chat.tick()
    check("chat: a file made later is read from its start", Chat.place.phase == "open", Chat.place.phase)
    -- the hunt gone (a story step): the winner is taken back when it takes too long
    add(now .. "\tUCa\t\t1\tA\n" .. now .. "\tUCb\t\t1\tB\n")
    Chat.tick()
    now = now + 60
    Chat.tick()
    check("chat: passed again", Chat.place.phase == "passed" and hunt.switch_want ~= nil and hunt.switch_want.id == "ROUTE_30")
    now = now + 901
    Chat.tick()
    check("chat: taken back after 15 minutes", hunt.switch_want == nil and Chat.place.phase == "done" and said[#said]:find("busy for too long", 1, true), said[#said])
    -- the bot not hunting at all
    package.loaded["data.hunt"] = {}
    now = now + 400
    Chat.tick()
    add(now .. "\tUCq\t\tswitchlocation\tQ\n")
    Chat.tick()
    check("chat: no poll while it doesn't hunt", Chat.place.phase == "idle" and said[#said]:find("isn't hunting right now", 1, true), said[#said])
    package.loaded["data.hunt"] = hunt
    -- the settings off: commands do nothing
    local g = io.open(settings, "w"); g:write("switch_enabled = no\nlead_enabled = off\n"); g:close()
    now = now + 4000
    Chat.reload()
    add(now .. "\tUCq\t\tswitchlocation\tQ\n" .. now .. "\tUCq\t\tswitchlead\tQ\n")
    Chat.tick()
    check("chat: switched off in the settings", Chat.place.phase == "idle" and Chat.lead.phase == "idle", Chat.place.phase)
    check("chat: no pick time set - the hunt's own", Chat.hold == nil)
    Chat.close()
end

-- ---- the spots' names for the box (data/hunt.lua's short_label)
do
    package.loaded["data.hunt"] = nil
    local okH, H = pcall(dofile, BOT .. "/modules/data/hunt.lua")
    check("hunt.lua loads offline", okH and type(H) == "table" and type(H.short_label) == "function", tostring(H))
    if okH and type(H) == "table" and H.short_label then
        local names = {ROUTE_31 = "Route31", DARK = "DarkCaveVioletEntrance", SPROUT = "SproutTower2F", ALPH = "RuinsOfAlphInnerChamber", OUT = "RuinsOfAlphOutside",
            UNION = "UnionCave1F", WELL = "SlowpokeWellB1F", PARK = "NationalPark", ILEX = "IlexForest", BURNED = "BurnedTower1F", R29 = "Route29", R32 = "Route32"}
        local function L(map, method, kind) return H.short_label({map = map, method = method, kind = kind}, function(m) return names[m] end) end
        local got = {L("ROUTE_31"), L("DARK"), L("SPROUT"), L("ALPH"), L("OUT"), L("UNION"), L("WELL"), L("PARK"), L("ILEX"), L("BURNED"), L("R32", "fish"), L("R29", "headbutt"), L("DARK", "fish"), L("ILEX", "headbutt", "rare")}
        check("short names", table.concat(got, "|") == "ROUTE 31|DARK CAVE|SPROUT 2F|ALPH CHAMBER|ALPH RUINS|UNION 1F|SLOWPOKE B1F|NATL PARK|ILEX FOREST|BURNED 1F|ROUTE 32 ROD|R29 TREES|DARKCAVE ROD|ILEX TREES", table.concat(got, "|"))
        local long = true
        for _, x in ipairs(got) do if #x > 12 then long = false end end
        check("short names fit the box's 12 letters", long)
    end
end

if #fails > 0 then return "FAILED (" .. #fails .. " of " .. checks .. "):\n  " .. table.concat(fails, "\n  ") end
return "OK " .. checks .. " checks"
