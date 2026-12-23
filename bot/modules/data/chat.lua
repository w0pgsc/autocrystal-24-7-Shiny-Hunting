-- chat.lua (lives in modules/data/)
-- YouTube chat's commands in the game. The chat itself is read
-- by a helper of its own (chat/youtube_chat.js, started by the launcher
-- like the relays): it writes every command a viewer types as one line into
-- a file,
--   <unix time> TAB <the viewer's channel id> TAB <flags> TAB <command> TAB <name>
-- and this module reads the file's new lines a couple of times a second - a
-- few bytes from a file it keeps open, never a web call the emulator waits
-- on.
--
-- What the commands do - two polls in the overlay's poll box, viewers type
-- an option's number (data/chat_poll.lua: the rules, tested offline):
--   !switchlocation  where the hunt goes next, among the spots it would go
--                    to anyway (data/hunt.lua's switch_info / switch_want)
--   !switchlead      who leads the party (data/hunt.lua's lead_info /
--                    lead_want)
-- One of them at a time: there's one box on the stream (data/overlay.lua's
-- vote -> overlay/scene.html).
--
-- The settings: bot/youtube.txt (the chat reader's file - the API key in it
-- is its business, never kept here), looked at again every M.RELOAD seconds
-- so a change needs no restart:
--   switch_enabled = yes          switch_votes = 5 (votes it takes to count)
--   switch_minutes = 3            switch_cooldown_minutes = 120
--   switch_retry_minutes = 30     switch_hold_minutes = 120 (a pick's time)
--   lead_enabled = yes            lead_minutes = 2
--   lead_min_votes = 2            lead_cooldown_minutes = 60

local M = {}
local Nick = require("data.nickname")
local Poll = require("data.chat_poll")

M.MAX_AGE = 120       -- s: an older line is skipped (the reader catching up after a break)
M.RELOAD = 30         -- s between two looks at the settings
M.CHUNK = 65536
M.enabled = true      -- !switchlocation
M.lead_enabled = true -- !switchlead
M.hold = nil          -- s the hunt keeps chat's spot at most (nil: its own, two hours)
M.place = Poll.new(nil, Poll.PLACE)
M.lead = Poll.new(nil, Poll.LEAD)

local cfg = {every = 30}
local pos = nil                 -- (how far the file is read; nil: not looked at yet)
local fh = nil                  -- (the file, kept open - see new_lines)
local calls, settingsAt, lastView, kept = 0, nil, nil, nil
local function now() return (cfg.now or os.time)() end
local function say(text) if cfg.say then pcall(cfg.say, text) end end

local function read_all(path)
    local f = path and io.open(path, "rb")
    if not f then return nil end
    local t = f:read("a")
    f:close()
    return t
end
local function off(v)
    v = tostring(v or "yes"):lower()
    return v == "no" or v == "off" or v == "0" or v == "false"
end

-- The settings file: key = value lines, # comments. Only the switch_* and
-- lead_* keys are kept (M.settings_seen) - nothing else of the file stays
-- in memory.
function M.reload()
    settingsAt = now()
    local seen = {}
    for line in tostring(read_all(cfg.settings) or ""):gmatch("[^\r\n]+") do
        local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
        if k and (k:match("^switch_") or k:match("^lead_")) then seen[k] = v end
    end
    M.settings_seen = seen
    local function minutes(k) local n = tonumber(seen[k]); return n and n * 60 or nil end
    Poll.configure(M.place, {window = minutes("switch_minutes"), min_votes = seen.switch_votes,
        cooldown = minutes("switch_cooldown_minutes"), retry = minutes("switch_retry_minutes")})
    Poll.configure(M.lead, {window = minutes("lead_minutes"), min_votes = seen.lead_min_votes,
        cooldown = minutes("lead_cooldown_minutes"), retry = minutes("lead_retry_minutes")})
    M.hold = minutes("switch_hold_minutes")
    M.enabled = not off(seen.switch_enabled)
    M.lead_enabled = not off(seen.lead_enabled)
    -- (what the chat reader is doing - its one line, into the log file when
    -- it changes: "reading the chat of ...", "waiting for an API key ...")
    local st = tostring(read_all(cfg.status) or ""):match("^%s*(.-)%s*$")
    if st ~= "" and st ~= M.status then
        M.status = st
        if cfg.log then pcall(cfg.log, "(YouTube chat: " .. st .. ".)") end
    end
end

local function close_file() if fh then pcall(fh.close, fh); fh = nil end end
M.close = function() close_file() end
local function keep_text() return Poll.keep(M.place) .. Poll.keep(M.lead) end

-- Viewers' info commands, answered in the chat: the answer is built from the overlay's latest data
-- (data/overlay_feed.lua's last_state) and written as a file
-- logs/chat_reply_<time>_<n>.txt - linux/clip_service.py posts it with the
-- channel's YouTube sign-in (CHAT_DAILY_MAX a day there).
-- Each command answers once a minute at most; different ones are all
-- answered, however close together.
M.INFO_COOLDOWN = 60
M.ODDS_MAX_AGE = 1800           -- (s: a round with a long catch in it; older - the story, a gym)
local infoLast = {}
local function pname(id) return (PokemonNames and PokemonNames[id]) or ("#" .. tostring(id)) end
local function commas(n)
    local s = tostring(math.floor(tonumber(n) or 0))
    return (s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
end
local function ago(sec)
    sec = math.max(0, sec)
    if sec < 3600 then return math.max(1, math.floor(sec / 60)) .. "min" end
    if sec < 172800 then return math.floor(sec / 3600) .. "h" end
    return math.floor(sec / 86400) .. " days"
end
local function list_names(ids)
    local names = {}
    for _, id in ipairs(ids or {}) do names[#names + 1] = pname(id) end
    if #names <= 1 then return names[1] or "" end
    return table.concat(names, ", ", 1, #names - 1) .. " and " .. names[#names]
end
M.INFO = {
    target = function(st)
        if not st.location then return nil end
        local who = list_names(st.targets)
        return who ~= "" and string.format("Hunting in %s for %s.", st.location, who) or string.format("Hunting in %s.", st.location)
    end,
    shinies = function(st)
        local n = tonumber(st.shinies) or 0
        local last = (st.recent_shinies or {})[1]
        if n == 0 or not last then return "No shiny yet this run - it's coming." end
        local at, took = tonumber(last.time) or os.time(), nil
        for _, h in ipairs(st.history or {}) do
            if h.species == last.species and math.abs((tonumber(h.time) or 0) - at) < 120 then took = tonumber(h.took) break end
        end
        return string.format("Last shiny: %s%s, %s ago%s, %s %s total.{clipof %d}", pname(last.species),
            last.atk and string.format(" (DVs %d/%d/%d/%d)", last.atk, last.def or 0, last.spe or 0, last.spc or 0) or "",
            ago(os.time() - at), (took or 0) > 0 and string.format(" after %s %s", commas(took), took == 1 and "encounter" or "encounters") or "",
            commas(n), n == 1 and "shiny" or "shinies", at)
    end,
    encounters = function(st)
        if not st.total then return nil end
        local t = string.format("%s encounters - %s since the last shiny", commas(st.total), commas(st.since_shiny or 0))
        if st.per_hour then t = t .. string.format(", about %s an hour", commas(st.per_hour)) end
        return t .. "."
    end,
    next = function(st)
        local parts = {}
        if st.next then parts[#parts + 1] = "Next rotation: " .. tostring(st.next) .. "." end
        if st.goal then
            local ph = st.phase
            parts[#parts + 1] = "Goal: " .. tostring(st.goal) .. ((ph and ph.total) and string.format(" (%d/%d shinies).", ph.caught or 0, ph.total) or ".")
        end
        return #parts > 0 and table.concat(parts, " ") or nil
    end,
    locationodds = function()
        local H = package.loaded["data.hunt"]
        local o = H and H.location_odds
        if not o or #o.list == 0 or os.time() - o.at > M.ODDS_MAX_AGE then return "No location odds right now - the bot isn't hunting." end
        local head = ({morn = "Location odds this morning (until 10 AM game time): ", day = "Location odds by day (until 6 PM game time): ",
            nite = "Location odds tonight (until 4 AM game time): "})[o.time] or "Location odds: "
        local text = head
        for i, x in ipairs(o.list) do
            local pct = math.floor(100 * x.share + 0.5)
            local part = (i > 1 and ", " or "") .. x.name .. " " .. (pct < 1 and "<1" or pct) .. "%"
            if #text + #part > 195 then break end       -- (YouTube: 200 letters)
            text = text .. part
        end
        return text .. "."
    end,
    time = function()
        local State = package.loaded["data.game_state"]
        if not (State and State.clock) then return nil end
        local _, hh, mm = State.clock()
        if not hh then return nil end
        local at = hh * 60 + (mm or 0)
        local word, nxt, start = "night", "Morning", 4
        if at >= 240 and at < 600 then word, nxt, start = "morning", "Day", 10
        elseif at >= 600 and at < 1080 then word, nxt, start = "day", "Night", 18 end
        local left = (start * 60 - at) % 1440
        local wait = left >= 60 and (left // 60) .. "h" .. (left % 60 > 0 and " " .. left % 60 .. "min" or "") or left .. "min"
        return string.format("It's %d:%02d %s in the game (%s). %s starts at %d %s, in %s.", (hh + 11) % 12 + 1, mm or 0,
            hh < 12 and "AM" or "PM", word, nxt, (start + 11) % 12 + 1, start < 12 and "AM" or "PM", wait)
    end,
    -- (linux/eta.lua plays the phase out after every catch; the days start today)
    eta = function()
        local dir = cfg.file and cfg.file:match("^(.*[/\\])")
        local phase, days, later = (read_all(dir and dir .. "eta.txt") or ""):match("\n([^|\n]+)|([%d.]+)|([%d.]+)")
        days, later = tonumber(days), tonumber(later)
        if not days or not later then return "Still working out the ETA - try again in a few minutes." end
        local function span(d)
            local m = math.floor(d * 1440 + 0.5)
            local function part(n, word) return commas(n) .. " " .. word .. (n == 1 and "" or "s") end
            return part(m // 1440, "day") .. " " .. part(m % 1440 // 60, "hour") .. " " .. part(m % 60, "minute")
        end
        return string.format("ETA for this phase (%s): %s, around %s. Whole challenge: %s. With average luck.",
            (phase:gsub("^Before", "before")), span(days),
            (os.date(days < 60 and "%B %d, %Y" or "%B %Y", os.time() + math.floor(days * 86400)):gsub(" 0", " ")), span(days + later))
    end,
    discord = function() return "Join the Discord: https://discord.gg/xmR8YGtyCh" end,
    clip = function() return "{clip}" end,     -- (clip_service.py fills in the latest clip)
    nickname = function()
        if Nick.ENABLED then
            return "Type !nickname <name> (10 letters max). When the next shiny is caught, one name from the pool is drawn and it becomes that shiny's nickname. One name per viewer - a new one replaces yours."
        end
    end,
    nicknamepool = function() if Nick.ENABLED then return require("data.name_draw").list() end end,
    commands = function() return "Commands: !target !shinies !encounters !next !locationodds !eta !time !clip !discord" .. (Nick.ENABLED and " !nickname !nicknamepool" or "") end,
}
local replySeq = 0
local function reply(text)
    local dir = cfg.file and cfg.file:match("^(.*[/\\])")
    if not dir or not text then return false end
    replySeq = replySeq + 1
    local path = string.format("%schat_reply_%d_%d.txt", dir, now(), replySeq)
    local f = io.open(path .. ".tmp", "w")
    if not f then return false end
    f:write(text)
    f:close()
    return os.rename(path .. ".tmp", path) and true or false
end
M.reply = reply
function M.appearance(name, wanted)
    if wanted == "gift" then return "A SHINY " .. name .. "! Taking a look at it..." end
    return "A SHINY " .. name .. (wanted and " appeared! Trying to catch it..." or " appeared - not needed anymore, moving on.")
end
local CONFIRM_GAP = 20
local batch, positions, refused, confirmedAt = {}, {}, {}, 0
local function confirm()
    if #batch == 0 then return end
    local action = #batch == 1 and " is in the pool for the next shiny" or " are in the pool"
    local suffix = ("%s - %d %s now."):format(action, batch.count, batch.count == 1 and "entry" or "entries")
    local names = table.concat(batch, ", ")
    if utf8.len(names .. suffix) > 200 then
        names = ("%d viewers"):format(#batch)
    end
    reply(names .. suffix)
    batch, positions, confirmedAt = {}, {}, now()
end

local function enter_name(user, display, raw, t)
    local ok, draw = pcall(require, "data.name_draw")
    if not ok then
        if cfg.log then cfg.log("Could not prepare nickname draw: " .. tostring(draw)) end
        return
    end
    local who = "@" .. draw.safe_display(display):gsub("^@+", "")
    local added, name, old = draw.add(user, display, raw, t)
    if not added then
        -- (too long: told again after a minute - it's an honest try)
        local long = name == "long"
        local key, wait = user .. (long and " long" or ""), long and 60 or 600
        if not refused[key] or t - refused[key] >= wait then
            reply(who .. (long and (" that nickname is too long - %d letters max. Try a shorter one!"):format(Nick.MAX)
                or " that name can't be used - try another one."))
            refused[key] = t
        end
    elseif old ~= name then
        batch.due = batch.due or math.max(t, confirmedAt + CONFIRM_GAP)
        positions[user] = positions[user] or (#batch + 1)
        batch[positions[user]], batch.count = who .. " " .. name, draw.count()
        refused[user .. " same"] = t
    else
        local key = user .. " same"
        if not refused[key] or t - refused[key] >= 60 then
            local n = draw.count()
            reply(("%s %s is already in the pool for the next shiny - %d %s now."):format(who, name, n, n == 1 and "entry" or "entries"))
            refused[key] = t
        end
    end
end

local function info(cmd, t)
    if t - (infoLast[cmd] or 0) < M.INFO_COOLDOWN then return end
    local Feed = package.loaded["data.overlay_feed"]
    local st = Feed and Feed.last_state or {}
    local okT, text = pcall(M.INFO[cmd], st)
    if not okT or not text then return end
    if reply(text) then infoLast[cmd] = t end
end
function M.setup(opts)
    close_file()
    cfg = opts or {}
    cfg.every = cfg.every or 30
    pos, calls, lastView = nil, 0, nil
    M.place, M.lead = Poll.new(nil, Poll.PLACE), Poll.new(nil, Poll.LEAD)
    local text = read_all(cfg.state)
    Poll.restore(M.place, text)
    Poll.restore(M.lead, text)
    kept = keep_text()
    M.reload()
end

-- The file's new whole lines. The first look: only what comes after it.
-- ONE handle, kept open (measured 2026-11-24, the reader appending ten
-- lines a second: opening the file at every look took up to 13 ms - 19 of
-- 486 looks 5 ms or more, the virus scanner looking at a file just written -
-- against 0.0 ms with the handle kept: at 1x that's a stutter per chat
-- command). The reader only ever appends while the bot has it open.
local function new_lines()
    if not fh then
        fh = cfg.file and io.open(cfg.file, "rb")
        if not fh then
            if pos == nil then pos = 0 end     -- (none yet: one made later is read from its start)
            return {}
        end
        if pos == nil then pos = fh:seek("end") or 0; return {} end
    end
    local f = fh
    local size = f:seek("end")
    if not size then pcall(f.close, f); fh = nil; return {} end
    if size < pos then pos = 0 end
    if size == pos then return {} end
    f:seek("set", pos)
    local chunk = f:read(math.min(size - pos, M.CHUNK)) or ""
    local last = chunk:match(".*()\n")
    if not last then
        if #chunk >= M.CHUNK then pos = pos + #chunk end     -- (no line that long is ours)
        return {}
    end
    pos = pos + last
    local lines = {}
    for line in chunk:sub(1, last):gmatch("[^\r\n]+") do lines[#lines + 1] = line end
    return lines
end

local function hunt() return package.loaded["data.hunt"] end
local NOT_HUNTING = "the bot isn't hunting right now"
-- (what the hunt says each poll could do now - and only one box at a time)
local function place_env()
    if M.lead.phase ~= "idle" then return {can = false, why = "the lead poll is running"} end
    local H = hunt()
    return H and H.switch_info or {can = false, why = NOT_HUNTING}
end
local function lead_env()
    if M.place.phase ~= "idle" then return {can = false, why = "the location poll is running"} end
    local H = hunt()
    return H and H.lead_info or {can = false, why = NOT_HUNTING}
end

-- What a poll's call asks for: a line said, its winner asked of the hunt
-- (answered through done - at the next round's start), a winner taken back.
local function act(poll, out)
    local place = poll == M.place
    for _, e in ipairs(out or {}) do
        if e.say then say(e.say) end
        if e.request then
            local H = hunt()
            if not H then
                act(poll, Poll.answered(poll, now(), false, NOT_HUNTING))
            elseif place then
                H.switch_want = {at = now(), id = e.request.id, name = e.request.name, hold = M.hold,
                    done = function(where, why) act(poll, Poll.answered(poll, now(), where ~= nil, why)) end}
            else
                H.lead_want = {at = now(), fp = e.request.fp, name = e.request.name,
                    done = function(ok, why) act(poll, Poll.answered(poll, now(), ok, why)) end}
            end
        end
        if e.cancel then
            local H = hunt()
            if H and place then H.switch_want = nil elseif H then H.lead_want = nil end
        end
    end
end

-- (what the box shows, compared: a line into the overlay's file only when it changed)
local function signature(v)
    if v == nil then return "" end
    local t = {tostring(v.id), tostring(v.ends), tostring(v.result)}
    for _, x in ipairs(v.votes or {}) do t[#t + 1] = tostring(x) end
    return table.concat(t, "|")
end

-- Every frame (the launcher's frame end): every cfg.every-th call does the work.
function M.tick()
    calls = calls + 1
    if calls % cfg.every ~= 0 and cfg.every > 1 then return end
    local t = now()
    if not settingsAt or t - settingsAt >= M.RELOAD then M.reload() end
    for _, line in ipairs(new_lines()) do
        local at, user, _, cmd, display, raw = line:match("^(%d+)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t?([^\t]*)\t?(.*)$")
        at = tonumber(at)
        if at and t - at <= M.MAX_AGE then
            cmd = (cmd or ""):lower()
            if cmd == "shiny" then cmd = "shinies" end
            if Poll.PLACE.commands[cmd] then
                if M.enabled then act(M.place, Poll.command(M.place, t, user, cmd, place_env())) end
            elseif Poll.LEAD.commands[cmd] then
                if M.lead_enabled then act(M.lead, Poll.command(M.lead, t, user, cmd, lead_env())) end
            elseif cmd == "nickname" and Nick.ENABLED and raw ~= "" then
                enter_name(user, display, raw, t)
            elseif M.INFO[cmd] then
                info(cmd, t)
            elseif cmd:match("^[1-9]$") then
                -- (a number: a vote in the poll that's open)
                local poll = (M.place.phase == "open" and M.place) or (M.lead.phase == "open" and M.lead) or nil
                if poll then act(poll, Poll.command(poll, t, user, cmd, nil)) end
            end
        end
    end
    if batch.due and t >= batch.due then confirm() end
    act(M.place, Poll.tick(M.place, t))
    act(M.lead, Poll.tick(M.lead, t))
    -- (the box - at the start "none": one left on the stream by a run
    -- before this one goes. Not posted - the overlay has no file yet, a few
    -- seconds after the start: tried again at the next look)
    local view = Poll.view(M.place) or Poll.view(M.lead)
    local sig = signature(view)
    if sig ~= lastView then
        local okO, Overlay = pcall(require, "data.overlay")
        local okP, sent = pcall(function() return okO and Overlay and Overlay.vote and Overlay.vote(view) end)
        if okP and sent then lastView = sig end
    end
    local text = keep_text()
    if text ~= kept and cfg.state then
        kept = text
        local f = io.open(cfg.state, "w")
        if f then f:write(text); f:close() end
    end
end

return M
