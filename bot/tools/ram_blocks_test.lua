-- Many RAM reads in one frame come from one block (data/game_state.lua): the
-- same bytes as reading each, never an old one.
local calls={b=0,s=0}
local ram={} for i=0,0x7FFF do ram[i]=(i*7+3)%256 end
memory={getmemorydomainlist=function() return {"WRAM","System Bus"} end,
 readbyte=function(a,d) calls.b=calls.b+1; return ram[d=="WRAM" and a or a-0xC000] or 0 end,
 writebyte=function(a,v,d) ram[d=="WRAM" and a or a-0xC000]=v end,
 read_bytes_as_binary_string=function(o,n,d) calls.s=calls.s+1; local t={} for i=0,n-1 do t[#t+1]=string.char(ram[o+i]) end return table.concat(t) end}
local n,ended=0,nil
event={onframeend=function(f) ended=f; return 1 end}
emu={framecount=function() return n end, frameadvance=function()
  local St=package.loaded["data.game_state"]
  n=n+1; for i=0,0x1FFF do ram[i]=(ram[i]+1)%256 end
  if raw and ended then ended() end
  -- a hook in mid-frame must see the live byte
  if St and not raw then for i=0,40 do assert(St.read8(0xDCD7+i)==ram[0x1CD7+i],"hook saw an old byte") end end
end}
rawAdvance=emu.frameadvance
package.path=BOT.."/modules/?.lua;"..package.path
package.preload["data.paths"]=function() return {log_path=function() return nil end} end
local B=require("data.frame_budget"); local St=require("data.game_state")
local function all() for a=0xC000,0xDFFF do assert(St.read8(a)==ram[a-0xC000],string.format("%X",a)) end end
all(); assert(calls.s==0,"off: no blocks")
B.start(); emu.frameadvance(); calls.b,calls.s=0,0; all(); assert(calls.s==32 and calls.b==128,calls.s.." "..calls.b)
St.write8(0xDCD8,99); assert(St.read8(0xDCD8)==99); all()
for _=1,5 do emu.frameadvance(); all() end
raw=true; emu.frameadvance(); all(); rawAdvance(); all(); rawAdvance(); all(); raw=false
B.stop(); assert(B.tick==nil); ram[5]=200; assert(St.read8(0xC005)==200)
print("snapshot test ok")
