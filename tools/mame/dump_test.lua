-- The test switch ("Service Mode") held for 12 frames from frame TEST_AT (default 300), the 2D layer's memories
-- (700000 tile RAM, 780000 characters, 900000 palette) dumped at DUMP_FRAMES, with a snapshot each.
local at = tonumber(os.getenv("TEST_AT") or "300")
local want, last = {}, 0
for n in string.gmatch(os.getenv("DUMP_FRAMES") or "330,360,400", "%d+") do want[tonumber(n)] = true; last = math.max(last, tonumber(n)) end
local m = manager.machine
local prog = m.devices[":maincpu"].spaces["program"]
local field
for _, port in pairs(m.ioport.ports) do for name, f in pairs(port.fields) do if name == "Service Mode" then field = f end end end
local frames = 0
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if field then
        if frames == at then field:set_value(1) elseif frames == at + 12 then field:clear_value() end
    end
    if want[frames] then
        for _, r in ipairs({{0x700000, 0x10000}, {0x780000, 0x80000}, {0x900000, 0x4000}}) do
            local f = assert(io.open(string.format("mem_%d_%06x.bin", frames, r[1]), "wb"))
            for a = r[1], r[1] + r[2] - 2, 2 do f:write(string.pack("<I2", prog:read_u16(a))) end
            f:close()
        end
        m.video:snapshot()
    end
    if frames >= last then m:exit() end
end)
