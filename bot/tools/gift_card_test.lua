-- gift_card_test.lua - the overlay's encounter card: a gift at once, a wild one after REVEAL_FRAMES.
local frame, posts = 1000, 0
emu = emu or {}
local realCount = emu.framecount
emu.framecount = function() return frame end
local Feed = require("data.overlay_feed")
local Overlay = package.loaded["data.overlay"] or require("data.overlay")
Overlay.encode, Overlay.post_raw = nil, nil
Overlay.state = function() posts = posts + 1 end
local function wait_for_post()
    posts = 0
    for i = 1, 400 do
        frame = frame + 1
        Feed.tick(true)
        if posts > 0 then return i end
    end
end
wait_for_post()
AutocrystalGiftReceived = true
Feed.note_encounter(158, 4, 15, 0, 9, false, nil)
AutocrystalGiftReceived = nil
local gift = wait_for_post()
Feed.note_encounter(16, 4, 15, 0, 9, false, nil)
local wild = wait_for_post()
emu.framecount = realCount
print("gift after " .. tostring(gift) .. " frames, wild after " .. tostring(wild))
assert(gift and gift <= 2, "the gift's card waited")
assert(wild and wild >= Feed.REVEAL_FRAMES, "the wild one's card came too early")
print("OK")
