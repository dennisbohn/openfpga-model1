-- Wing War / Star Wars with the OTHER dump of the coprocessor's program 315-5711 (c5ddb8fc instead of MAME's
-- 6a21f304: bit 1 set in the words at bytes 556 and 6648), then the script named by THEN (e.g. ram_series.lua),
-- to see whether the two dumps play differently.  TGP_ALT=0: unchanged (the same run for comparison).
local r = manager.machine.memory.regions[":tgp_copro"]
if os.getenv("TGP_ALT") ~= "0" then
    for _, a in ipairs({556, 6648}) do r:write_u8(a, r:read_u8(a) | 2) end
end
local f = io.open("tgp_alt.txt", "w")
f:write(string.format("tgp bytes 556=%02x 6648=%02x\n", r:read_u8(556), r:read_u8(6648)))
f:close()
dofile(os.getenv("THEN"))
