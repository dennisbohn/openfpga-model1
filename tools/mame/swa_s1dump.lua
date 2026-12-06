-- Star Wars Arcade: a new game; dump RAM 400000-40FFFF and 500000-53FFFF at the frames in DUMPS (tag s1_<frame>).
local m = manager.machine
local prog = m.devices[":maincpu"].spaces["program"]
local dumps = {}
for f in string.gmatch(os.getenv("DUMPS") or "3900,4100", "%d+") do dumps[tonumber(f)] = true end
local last = tonumber(os.getenv("LAST") or "4100")
local fields = {}
for _, port in pairs(m.ioport.ports) do for name, f in pairs(port.fields) do fields[name] = f end end
local function press(name, on) if on then fields[name]:set_value(1) else fields[name]:clear_value() end end
local frames = 0
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if frames == 1000 or frames == 1100 then press("Coin 1", true) end
    if frames == 1008 or frames == 1108 then press("Coin 1", false) end
    if frames == 1300 then press("1 Player Start", true) end
    if frames == 1308 then press("1 Player Start", false) end
    if dumps[frames] then
        for _, r in ipairs({{0x400000, 0x10000}, {0x500000, 0x40000}}) do
            local f = assert(io.open(string.format("ram_s1_%d_%06x.bin", frames, r[1]), "wb"))
            for a = r[1], r[1] + r[2] - 2, 2 do f:write(string.pack("<I2", prog:read_u16(a))) end
            f:close()
        end
    end
    if frames >= last then m:exit() end
end)
