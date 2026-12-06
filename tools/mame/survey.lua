-- Screenshots survey_<n>.png every EVERY frames from FROM to TO (and timer/shields/stage in survey.txt), with the
-- buttons of PLAY (as dump_render.lua) and the ROM patches of PATCHES (as dump_render.lua), from power-on.
local m = manager.machine
if os.getenv("PATCHES") and os.getenv("PATCHES") ~= "" then
    local region = m.memory.regions[":maincpu"]
    for a, hex in string.gmatch(os.getenv("PATCHES"), "(%x+):(%x+)") do
        local addr = tonumber(a, 16)
        for i = 0, #hex // 2 - 1 do region:write_u8(addr + i, tonumber(hex:sub(2 * i + 1, 2 * i + 2), 16)) end
    end
end
local fields = {}
for _, port in pairs(m.ioport.ports) do for name, f in pairs(port.fields) do fields[name] = f end end
local plan = {}
for item in string.gmatch(os.getenv("PLAY") or "", "[^,]+") do
    local at, name, held = string.match(item, "^(%d+):([^:]+):(%d+)")
    plan[#plan + 1] = { tonumber(at), tonumber(at) + tonumber(held), fields[name] }
end
local prog = m.devices[":maincpu"].spaces["program"]
local from, to, every = tonumber(os.getenv("FROM") or "3000"), tonumber(os.getenv("TO") or "10000"), tonumber(os.getenv("EVERY") or "500")
local o = io.open("survey.txt", "w")
local frames = 0
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    for _, p in ipairs(plan) do
        if frames == p[1] then p[3]:set_value(1) end
        if frames == p[2] then p[3]:clear_value() end
    end
    if frames >= from and (frames - from) % every == 0 then
        m.screens[":screen"]:snapshot(string.format("survey_%d.png", frames))
        o:write(string.format("f%d timer %d shields %04x stage %d\n", frames, prog:read_u16(0x40f774), prog:read_u16(0x40f772), prog:read_u8(0x40f7ce)))
    end
    if frames >= to then o:close(); m:exit() end
end)
