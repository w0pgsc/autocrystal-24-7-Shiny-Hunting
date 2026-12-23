-- relay_watch.lua (lives in data/)
-- The relays look after themselves for a run of years. Each
-- relay writes "<unix time> <pid> <version>" into its heartbeat file every
-- couple of seconds (-HeartbeatFile). M.due() says which ones to start again:
-- no heartbeat, one older than M.STALE seconds (died or hung), or an older
-- version (BizHawk not restarted since an update). The new one is started
-- with -Takeover: it stops the old copy on its port itself - PowerShell's
-- work, never the emulator's. At most one start per relay every M.GAP s.
--
-- M.due(now, relays, read) -> {name, ...}. relays: {{name, file, version,
-- startedAt (when this launcher last started it)}}; read(file) -> text|nil.
-- An unreadable heartbeat counts only at the M.MISSES-th check in a row.
-- Plain - tested offline; the launcher does the starting.

local M = {}

M.STALE = 45          -- s without a heartbeat: dead or hung
M.GAP = 120           -- s at least between two starts of one relay (it needs time to come up)
-- Unreadable heartbeats in a row (checks 15 s apart) before a relay that
-- has beaten before is taken for gone. One alone is no proof: read at the
-- instant a relay rewrote it, the file was empty - 9 working relays were
-- started again for nothing between 2026-11-20 and 12-03, each with a
-- yellow alert. A relay never seen beating (the launcher just started) is
-- started at the first miss, as before.
M.MISSES = 2

function M.parse(text)
    local t, pid, ver = tostring(text or ""):match("^(%d+)%s+(%d+)%s+(%d+)")
    if not t then return nil end
    return {time = tonumber(t), pid = tonumber(pid), version = tonumber(ver)}
end

-- Why a relay needs starting (nil: it's fine).
-- (r.misses, r.seen: kept on r - see M.MISSES)
function M.why(now, r, read)
    if r.startedAt and now - r.startedAt < M.GAP then r.misses = 0; return nil end
    local hb = M.parse(read(r.file))
    if not hb then
        r.misses = (r.misses or 0) + 1
        if r.seen and r.misses < M.MISSES then return nil end
        return "no heartbeat"
    end
    r.misses, r.seen = 0, true
    if now - hb.time > M.STALE then return string.format("no heartbeat for %d s", now - hb.time) end
    if (hb.version or 0) < (r.version or 0) then return string.format("an old version (%d, %d wanted)", hb.version or 0, r.version) end
    return nil
end

function M.due(now, relays, read)
    local out = {}
    for _, r in ipairs(relays) do
        local why = M.why(now, r, read)
        if why then out[#out + 1] = {name = r.name, why = why} end
    end
    return out
end

return M
