-- overlay.lua (goes in modules/data/ once it joins the bot)
-- The stream's text box: Overlay.say("Heading to Route 30.") puts a line in
-- the Pokemon-style box that overlay_relay.ps1 serves to OBS.
--
-- Never allowed to slow the bot down: comm.httpPost holds the emulator until
-- the relay answers, and when the relay isn't running Windows takes a second
-- or two to refuse the connection. So after a failed post, nothing is sent
-- for RETRY_SECONDS - the lines meant for that time are simply dropped.

local M = {}

M.URL = "http://127.0.0.1:5012/"
M.RETRY_SECONDS = 60
M.enabled = true

local lastText = nil
local offlineUntil = 0

-- The posts as lines in a file the relay reads (overlay_relay.ps1
-- -InboxFile) instead of web calls the emulator waits on - the relay answers
-- slowly while it serves OBS, and not at all when it's down. M.INBOX: the file (the launcher sets
-- it once the relay says it reads one); nil: the web, as before. One open
-- handle, a line and a flush a post; past M.INBOX_MAX it starts a new file.
M.INBOX = nil
M.INBOX_MAX = 2 * 1024 * 1024
local inbox = nil
local function inbox_post(json)
    if not inbox then
        inbox = io.open(M.INBOX, "ab")
        if not inbox then return false end
    end
    local ok = inbox:write(json, "\n")
    if not ok then pcall(inbox.close, inbox); inbox = nil; return false end
    inbox:flush()
    local size = inbox:seek("end")
    if size and size > M.INBOX_MAX then
        inbox:close(); inbox = nil
        os.remove(M.INBOX .. ".old")
        os.rename(M.INBOX, M.INBOX .. ".old")
    end
    return true
end
function M.close_inbox() if inbox then pcall(inbox.close, inbox); inbox = nil end end

local function json_escape(value)
    local s = tostring(value)
    s = s:gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', '\\n'):gsub('\r', '\\r'):gsub('\t', '\\t')
    -- Other control characters can't go into JSON as they are.
    s = s:gsub('[%z\1-\31]', function(c) return string.format('\\u%04x', c:byte()) end)
    return s
end

-- JSON for the state: numbers, booleans, strings, and tables - a table
-- with only 1..n keys is a list, any other an object (keys sorted, so the
-- same state always reads the same). Cycles aren't followed.
local function encode(v, seen)
    local t = type(v)
    if t == "number" then
        if v ~= v or v == math.huge or v == -math.huge then return "null" end
        return (math.type and math.type(v) == "integer") and tostring(v) or string.format("%.14g", v)
    elseif t == "boolean" then return v and "true" or "false"
    elseif t == "table" then
        seen = seen or {}
        if seen[v] then return "null" end
        seen[v] = true
        local n = #v
        local isList = true
        for k in pairs(v) do
            if type(k) ~= "number" or k < 1 or k > n or k % 1 ~= 0 then isList = false break end
        end
        local parts = {}
        if isList and (n > 0 or next(v) == nil) then
            for i = 1, n do parts[i] = encode(v[i], seen) end
            seen[v] = nil
            return "[" .. table.concat(parts, ",") .. "]"
        end
        for k, item in pairs(v) do
            parts[#parts + 1] = '"' .. json_escape(k) .. '":' .. encode(item, seen)
        end
        table.sort(parts)
        seen[v] = nil
        return "{" .. table.concat(parts, ",") .. "}"
    elseif v == nil then return "null"
    else return '"' .. json_escape(v) .. '"' end
end

local function encode_state(state)
    return encode(state)
end

local function post(json)
    if not M.enabled then return false end
    if M.INBOX then return inbox_post(json) end
    if os.time() < offlineUntil then return false end
    local ok, response = pcall(comm.httpPost, M.URL, json)
    if not ok or response ~= "ok" then
        offlineUntil = os.time() + M.RETRY_SECONDS
        return false
    end
    return true
end

-- A line for the text box. The same line twice in a row is only shown once
-- (a loop that keeps saying "Walking the loop" doesn't fill the box).
-- force: show it even if it was the last line.
function M.say(text, force)
    if text == nil or text == "" then return false end
    if text == lastText and not force then return false end
    lastText = text
    return post('{"say":"' .. json_escape(text) .. '"}')
end

-- Replaces what the page knows about the hunt. scene.html reads:
--   location, time_of_day ("MORN"/"DAY"/"NITE"), session_seconds, phase,
--   since_shiny, total, shinies, lowest_dv_sum, longest_streak,
--   current = {species, atk, def, spe, spc, item, shiny, streak},
--   recent_shinies = {{species, atk, def, spe, spc, nickname, namer, time (os.time())}, ...},
--   targets = {species, ...}, section = {caught, total},
--   encounters = {{species, atk, def, spe, spc, item, shiny}, ...},
--   records = (the same shape: the session's best DVs).
function M.state(state)
    return post('{"state":' .. encode_state(state) .. '}')
end
-- (for data/overlay_feed.lua's post sliced over frames: the encoder, and
-- the sending of a whole JSON line)
M.encode = function(v) return encode(v) end
M.post_raw = function(json) return post(json) end

-- The maintenance card over the game (overlay/maint.js): on with why ("a
-- problem, being looked at"), off with nil - gone at once. The
-- relay keeps it through a restart (overlay_relay.ps1's MaintFile).
function M.maint(why)
    if why == nil then return post('{"maint":null}') end
    return post('{"maint":{"why":"' .. json_escape(why) .. '","since":' .. os.time() .. '}}')
end

-- The chat's vote box over the game (data/chat.lua -> overlay/scene.html's
-- "switch" vote; nil: off). Only as a line in the relay's file - never a web
-- call the emulator waits on; false while there's no file yet (the launcher
-- sets M.INBOX a few seconds in): the caller tries again.
function M.vote(v)
    if not M.enabled or not M.INBOX then return false end
    if v == nil then return inbox_post('{"vote":null}') end
    return inbox_post('{"vote":' .. encode(v) .. '}')
end

-- For tests: forget the last line and any back-off.
function M.reset()
    lastText, offlineUntil = nil, 0
end

return M
