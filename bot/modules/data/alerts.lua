-- alerts.lua (lives in data/)
-- The bot's own warnings in a Discord channel of their own:
--   red     the bot stopped / can't go on by itself (a restart is coming, or
--           it needs a person)
--   yellow  it fixed something itself (a recovery, a stall, a relay started
--           again, a daily log given up, memory growing)
-- Who gets pinged (M.mention):
--   * a red one pings unless its caller says ping = false (it's down);
--   * a yellow one never pings by itself (it fixed itself) - but the same
--     kind M.ESCALATE times within an hour does: that's stuck in a loop.
--     That ping goes out even inside the M.REPEAT quiet time, once an hour.
-- Sent as files through the Discord relay's spool (data/discord_spool.lua,
-- channel "alerts" - the webhook is the launcher's play_discord_alerts):
-- never a web call the emulator waits on. No spool: only the log.
-- The same alert (by its kind) at most once every M.REPEAT seconds; at most
-- M.PER_HOUR yellow ones an hour - a loop can't flood the channel.

local M = {}

M.RED, M.YELLOW = 0xED4245, 0xF1C40F
M.REPEAT = 30 * 60
M.PER_HOUR = 12
M.CHANNEL = "alerts"
M.mention = nil           -- "<@id>" / "<@&role>" pinged on a pinging alert (the launcher sets it)
M.ESCALATE = 3            -- the same kind this many times in an hour: pinged
M.recent = {}             -- base kind -> {times} (every call, quiet repeats too)
M.escalated = {}          -- base kind -> last escalation ping
M.log = nil               -- function(text): the bot's log too
M.sent = {}               -- kind -> last time (tests read it)
M.pending = {}            -- {key, json} raised before the spool was there (M.flush)
local hour, inHour = 0, 0
local seq = 0

local function esc(s)
    return (tostring(s):gsub('[%c"\\]', function(ch)
        if ch == '"' then return '\\"' elseif ch == "\\" then return "\\\\" elseif ch == "\n" then return "\\n" end
        return string.format("\\u%04x", ch:byte())
    end))
end

-- The message, as JSON.
function M.build(level, title, text, now, ping)
    local red = level == "red"
    if ping == nil then ping = red end
    local parts = {}
    if M.mention and ping then parts[#parts + 1] = '"content":"' .. esc(M.mention) .. '"' end
    parts[#parts + 1] = string.format('"embeds":[{"color":%d,"title":"%s","description":"%s","timestamp":"%s"}]',
        red and M.RED or M.YELLOW, esc((red and "🚨 " or "⚠️ ") .. title), esc(tostring(text):sub(1, 1800)),
        os.date("!%Y-%m-%dT%H:%M:%SZ", now or os.time()))
    parts[#parts + 1] = ping and '"allowed_mentions":{"parse":["roles","users"]}' or '"allowed_mentions":{"parse":[]}'
    return "{" .. table.concat(parts, ",") .. "}"
end

-- An alert: level "red" | "yellow", kind (what it is - one of a kind every
-- M.REPEAT s), title, text. Returns what happened ("queued", "repeat",
-- "too many", "no spool"). opts: {ping = true/false} - nil: red pings,
-- yellow doesn't (see the top).
function M.raise(level, kind, title, text, now, opts)
    now = now or os.time()
    opts = opts or {}
    if M.log then pcall(M.log, string.format("(Alert, %s: %s - %s)", level, title, tostring(text))) end
    local ping = opts.ping
    if ping == nil then ping = level == "red" end
    -- (the same kind again and again: stuck - "stopped3" counts as "stopped")
    local base = tostring(kind):gsub("%d+$", "")
    local list = M.recent[base] or {}
    M.recent[base] = list
    list[#list + 1] = now
    while list[1] and now - list[1] > 3600 do table.remove(list, 1) end
    local escalate = false
    if not ping and #list >= M.ESCALATE and (not M.escalated[base] or now - M.escalated[base] > 3600) then
        escalate, ping = true, true
        M.escalated[base] = now
        title = title .. string.format(" - %d times in the last hour", #list)
    end
    if not escalate and M.sent[kind] and now - M.sent[kind] < M.REPEAT then return "repeat" end
    if level ~= "red" and not escalate then
        local h = now // 3600
        if h ~= hour then hour, inHour = h, 0 end
        if inHour >= M.PER_HOUR then return "too many" end
        inHour = inHour + 1
    end
    M.sent[kind] = now
    local Spool = package.loaded["data.discord_spool"]
    seq = seq + 1
    local key = string.format("alert%d_%d", now, seq)
    local json = M.build(level, title, text, now, ping)
    -- (no spool yet - the launcher's first seconds, before it has seen the new
    -- Discord relay: kept and sent by M.flush once it has. The watchdog's
    -- "BizHawk was started again" comes exactly then and never reached
    -- Discord; the Linux stream VPS tests, 2026-12-17)
    if not (Spool and Spool.DIR) then
        if #M.pending < 20 then M.pending[#M.pending + 1] = {key = key, json = json} end
        return "waiting for the spool"
    end
    M.flush()
    return Spool.put("send", M.CHANNEL, key, json) or "not queued"
end
-- The alerts kept while there was no spool, sent now (the launcher calls this
-- once the Discord relay takes files). Returns how many were queued.
function M.flush()
    local Spool = package.loaded["data.discord_spool"]
    if not (Spool and Spool.DIR) or #M.pending == 0 then return 0 end
    local list = M.pending
    M.pending = {}
    local n = 0
    for _, a in ipairs(list) do
        if Spool.put("send", M.CHANNEL, a.key, a.json) then n = n + 1 end
    end
    return n
end
function M.red(kind, title, text, now, opts) return M.raise("red", kind, title, text, now, opts) end
function M.yellow(kind, title, text, now, opts) return M.raise("yellow", kind, title, text, now, opts) end

-- The bot's own lines that are worth a yellow alert (on_say feeds them):
-- {pattern, kind, title}. First match wins.
M.LINE_ALERTS = {
    {"^Something went wrong %- recovering", "recover", "Recovered from an error"},
    {"STALL", "stall", "The bot stalled - recovered"},
    {"^%(Recovered:", "recovered", "Recovered"},
    {"^%(Couldn't ", "couldnt", "Something didn't work - left for later"},
    {"given up after", "givenup", "Gave something up"},
}
function M.from_line(text, now)
    local t = tostring(text or "")
    for _, a in ipairs(M.LINE_ALERTS) do
        if t:find(a[1]) then return M.yellow(a[2], a[3], t, now) end
    end
    return nil
end

return M
