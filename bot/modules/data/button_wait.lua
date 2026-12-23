-- button_wait.lua (lives in modules/data/)
-- Knows when the game is waiting for A or B, so battle code presses only
-- then instead of every few frames whatever is on screen.
--
-- Every "press A or B to go on" in the game goes through one of four home
-- bank loops, each run every frame while it waits:
--   PromptButton.input_wait_loop    text with the blinking arrow
--   WaitPressAorB_BlinkCursor.loop  the same, outside text (stat boxes)
--   SimpleWaitPressAorB, JoyWaitAorB plain waits for A/B
-- A hook on each records the frame; waiting() is true right after one ran.
-- Menus (battle menu, YES/NO, party) are different code, so a press from
-- here can never pick anything in one - and nothing is pressed while an
-- animation plays (B there would cancel an evolution).
--
-- Addresses from pokecrystal11.sym / pokegold.sym; the bytes below are the
-- start of each loop, checked in Crystal 1.0 and 1.1, Gold and Silver
-- (English). Anything else - the Japanese versions, a ROM hack with other
-- code there - fails the check and gets the old blind presses.

local M = {}
local incomingPos
local letterSite, letterFrame, arrowFrame

local SITES = {
    crystal = {
        {0x0AD9, "CD F5 0A CD 57 0A F0 A7 E6 03"},
        {0x0A8D, "E5 21 06 C6 CD 06 0B E1 CD 57"},
        {0x0AA5, "CD 57 0A F0 A9 E6 03 28 F7 C9"},
        {0x0A36, "CD 5A 04 CD 84 09 F0 A7 E6 03"},
    },
    gs = {
        {0x0A8A, "CD A6 0A CD 08 0A F0 A9 E6 03"},
        {0x0A3E, "E5 21 06 C5 CD B6 0A E1 CD 08"},
        {0x0A56, "CD 08 0A F0 AB E6 03 28 F7 C9"},
        {0x09E7, "CD 2E 03 CD 35 09 F0 A9 E6 03"},
    },
}

M.sites = nil       -- the loaded game's, once setup() checked them
M.lastFrame = -100  -- the last frame one of them ran

local function bytes(hex)
    return (hex:gsub("%s", ""):gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end))
end

-- Once per game: which loops this ROM has. version/region: ROM bytes
-- 0x141/0x142, like the modules read them.
function M.setup(version, region)
    incomingPos = nil
    letterSite, letterFrame, arrowFrame = nil, nil, nil
    M.sites = nil
    local set = (version == 0x54 and SITES.crystal) or ((version == 0x55 or version == 0x58) and SITES.gs) or nil
    if set == nil or region == 0x4A or region == 0x4B then return false end
    for _, s in ipairs(set) do
        local want = bytes(s[2])
        local ok, got = pcall(memory.read_bytes_as_binary_string, s[1], #want, "ROM")
        if not ok or got ~= want then return false end
    end
    -- Crystal 1.1 / 1.0 PrintLetterDelay.updatedelay, once per letter.
    -- Avoid .checkjoypad, which spins many times within a frame.
    if set == SITES.crystal then
        -- Script_ReceivePhoneCall: refreshscreen, callasm RingTwice,
        -- memcall wCallerContact + 9, waitbutton. During the rings
        -- wScriptPos already points to memcall.
        local call = bytes("48 00 0E 24 6F 42 02 48 D0 54")
        if memory.read_bytes_as_binary_string(0x90241, #call, "ROM") == call then
            incomingPos = 0x4247
        end
        local signature = bytes("EA B2 CF CD 84 09 FA D7 C2")
        for _, addr in ipairs({0x3162, 0x3146}) do
            if memory.read_bytes_as_binary_string(addr, #signature, "ROM") == signature then
                letterSite = addr
                break
            end
        end
    end
    M.sites = set
    return true
end

-- With the module's other hooks (they're replaced by name each time).
function M.register(mem)
    if M.sites == nil then return end
    for i, s in ipairs(M.sites) do
        mem.RegisterROMHook(s[1], function()
            M.lastFrame = emu.framecount()
            arrowFrame = i == 1 and M.lastFrame or nil
            letterFrame = nil
        end, "Detect Button Wait " .. i)
    end
    if letterSite then
        mem.RegisterROMHook(letterSite, function()
            letterFrame = emu.framecount()
            arrowFrame = nil
        end, "Detect printing letter")
    end
end

function M.incoming_call(read)
    return incomingPos and read and read(0xD439) == 0x24
        and read(0xD43A) + 256 * read(0xD43B) == incomingPos
end

function M.available() return M.sites ~= nil end

-- True while the game sits in one of the loops (this frame or the last).
function M.waiting()
    if not M.sites then return false end
    local age = emu.framecount() - M.lastFrame
    return age >= 0 and age <= 2
end

-- Only called by overworld dialogue loops. Incoming calls, item finds and
-- trainer conversations can all run nested scripts with different stacks.
function M.advance_text(screen, afterFrame)
    if not (letterFrame or arrowFrame) or not letterSite or not screen then return false end
    local now = emu.framecount()
    local button = arrowFrame and "A" or "B"
    local age = now - (letterFrame or arrowFrame)
    letterFrame, arrowFrame = nil, nil
    -- A ROM hook inside frameadvance can see the previous frame count.
    -- Accept it once on return, never after a longer gap or a state load.
    if age ~= 0 and not (afterFrame and age == 1) then return false end
    if screen.menu_waiting() or screen.yes_no() then return false end
    -- Consume the prompt so waiting() cannot repeat it during its two-frame
    -- grace period. A new hook firing during the press is still observed.
    M.lastFrame = -100
    -- One frame only. A is a new edge even after holding B through text.
    joypad.set({[button] = true})
    emu.frameadvance()
    return true
end

-- One go at moving the battle on: press btn if the game is waiting for it,
-- else let a frame pass. Without the hooks, the old blind frame + press.
-- Returns how many frames that took, for timeouts counted in frames.
function M.advance(press, btn)
    if M.sites == nil then
        emu.frameadvance()
        press(btn)
        return 6
    end
    if M.waiting() then
        press(btn)
        return 5
    end
    emu.frameadvance()
    return 1
end

return M
