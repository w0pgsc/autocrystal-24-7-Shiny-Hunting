package.path = "bot/modules/?.lua;" .. package.path
local C = require("data.collection")
local count, decoded, version, level = 19, 0, 1, 5
package.loaded["data.family"] = {fp=function() decoded = decoded + 1; return "fp" end}
memory = {
    getmemorydomainlist=function() return {"CartRAM"} end,
    hash_region=function() return tostring(version) end,
    read_bytes_as_binary_string=function(_, size)
        local b = {}
        for i = 1, size do b[i] = 0 end
        b[1], b[count+2] = count, 255
        for i = 1, count do b[i+1], b[23+(i-1)*32] = 16, 16 end
        b[54] = level
        return string.char(table.unpack(b))
    end,
}
memory.read_bytes_as_array = function(off, size)
    return {memory.read_bytes_as_binary_string(off, size):byte(1, size)}
end
C.setup({read8=function() return 0 end})
assert(#C.box(1) == 19 and decoded == 19)
count, decoded, version = 20, 0, 2
local list = C.box(1)
print("appended slot", decoded, "decoded")
assert(#list == 20 and decoded == 1)
list[1].level = 99
level, version = 7, 3
assert(C.box(1)[1].level == 7 and decoded == 2)
