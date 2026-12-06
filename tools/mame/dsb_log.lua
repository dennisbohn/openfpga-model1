-- Star Wars Arcade: every port write of the music board's Z80 (E0-E9: trigger, start, end, volume, channels) and
-- every byte its receiver gets (reads of F0), with the frame -> dsb_log.txt. PLAY as dump_render.lua; LAST frames.
local m = manager.machine
local cpu = m.devices[":dsbz80:mpegcpu"]
local zio = cpu.spaces["io"]
local out = io.open("dsb_log.txt", "w")
local frames = 0
dsb_wtap = zio:install_write_tap(0xe0, 0xe9, "dsbw", function(o, d, mask)
    out:write(string.format("f%d W %02x %02x\n", frames, o & 0xff, d & 0xff))
end)
dsb_rtap = zio:install_read_tap(0xf0, 0xf0, "dsbr", function(o, d, mask)
    out:write(string.format("f%d RX %02x\n", frames, d & 0xff))
end)
local fields = {}
for _, port in pairs(m.ioport.ports) do for name, f in pairs(port.fields) do fields[name] = f end end
local plan = {}
for item in string.gmatch(os.getenv("PLAY") or "", "[^,]+") do
    local at, name, held = string.match(item, "^(%d+):([^:]+):(%d+)")
    plan[#plan + 1] = { tonumber(at), tonumber(at) + tonumber(held), fields[name] }
end
local last = tonumber(os.getenv("LAST") or "3000")
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    for _, p in ipairs(plan) do
        if frames == p[1] then p[3]:set_value(1) end
        if frames == p[2] then p[3]:clear_value() end
    end
    if frames >= last then out:close(); m:exit() end
end)
