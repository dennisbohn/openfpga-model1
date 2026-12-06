-- Star Wars Arcade, test aid "start at the Super Star Destroyer": patch the ROM copy (region :maincpu) like the
-- core's .m1g patch, then a new game (coins 1000/1100, START 1300, START again 1530 for the pilot) with no other
-- input. Screenshots at SHOTS (ssd_<frame>.png); log ssdtest.txt: stage byte 40F7CE, 40F7C0, timer, shields.
-- PATCH=0: the same run unpatched.
local m = manager.machine
local region = m.memory.regions[":maincpu"]
local prog = m.devices[":maincpu"].spaces["program"]
local addr = 0x0C2A8C
local old = { 0x5e, 0x70, 0x09, 0x00, 0x39, 0xce, 0x77, 0x09, 0x80, 0xe1, 0x39, 0xc0, 0x77, 0x09, 0x80, 0xe1 }
local new = { 0x5e, 0x70, 0x09, 0x80, 0xe1, 0x39, 0xce, 0x77, 0xd8, 0x39, 0xc0, 0x77, 0xcd, 0x09, 0x80, 0xe1 }
local log = io.open("ssdtest.txt", "w")
local ok = true
for i = 0, 15 do
    local b = region:read_u8(addr + i)
    if b ~= old[i + 1] then ok = false; log:write(string.format("ROM byte %06x is %02x, expected %02x\n", addr + i, b, old[i + 1])) end
end
log:write(ok and "ROM bytes as expected\n" or "ROM bytes differ - not patched\n")
if ok and os.getenv("PATCH") ~= "0" then
    for i = 0, 15 do region:write_u8(addr + i, new[i + 1]) end
    log:write("patched\n")
end
local shots = {}
for f in string.gmatch(os.getenv("SHOTS") or "2400,3200,4000,5000,6000,7000", "%d+") do shots[tonumber(f)] = true end
local last = tonumber(os.getenv("LAST") or "7000")
local fields = {}
for _, port in pairs(m.ioport.ports) do for name, f in pairs(port.fields) do fields[name] = f end end
local function press(name, on) if on then fields[name]:set_value(1) else fields[name]:clear_value() end end
local frames = 0
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if frames == 1000 or frames == 1100 then press("Coin 1", true) end
    if frames == 1008 or frames == 1108 then press("Coin 1", false) end
    if frames == 1300 or frames == 1530 then press("1 Player Start", true) end
    if frames == 1308 or frames == 1538 then press("1 Player Start", false) end
    if frames % 100 == 0 then
        log:write(string.format("f%d stage %d 77C0 %d timer %d shields %04x\n", frames, prog:read_u8(0x40f7ce),
            prog:read_u8(0x40f7c0), prog:read_u16(0x40f774), prog:read_u16(0x40f772)))
    end
    if shots[frames] then m.screens[":screen"]:snapshot(string.format("ssd%s_%d.png", os.getenv("PATCH") == "0" and "0" or "", frames)) end
    if frames >= last then log:close(); m:exit() end
end)
