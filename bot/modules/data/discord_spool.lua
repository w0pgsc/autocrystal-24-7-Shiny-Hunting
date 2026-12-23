-- discord_spool.lua (lives in data/)
-- Discord messages handed to discord_relay.ps1 as files, never by a web call
-- the emulator waits on. The
-- relay picks the files up in its own process, sends them in order, retries
-- the ones Discord failed and drops what it already sent (by key).
--
-- M.put(action, channel, key, json) -> "queued", or nil and why. A file
--   discord_<time>_<n>_<send|edit>_<channel>_<key>.json in M.DIR, written
--   under a .tmp name and renamed when whole (the relay never reads half).
-- M.DIR nil: off (the callers post over the web as before).

local M = {}

M.DIR = nil
local seq = 0

function M.put(action, channel, key, json)
    if not M.DIR then return nil, "no spool folder" end
    if action ~= "send" and action ~= "edit" then return nil, "bad action" end
    if not tostring(channel):match("^[a-z]+$") or not tostring(key):match("^[%w_%-]+$") then return nil, "bad channel or key" end
    seq = seq + 1
    local name = string.format("discord_%d_%06d_%s_%s_%s.json", os.time(), seq % 1000000, action, channel, key)
    local path = M.DIR .. name
    local f, err = io.open(path .. ".tmp", "wb")
    if not f then return nil, tostring(err) end
    f:write(json)
    f:close()
    local ok, why = os.rename(path .. ".tmp", path)
    if not ok then os.remove(path .. ".tmp"); return nil, tostring(why) end
    return "queued"
end

return M
