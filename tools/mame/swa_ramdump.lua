-- Star Wars Arcade: dump RAM 400000-40FFFF and 500000-53FFFF at frame DUMP_AT, either in a new game
-- (two coins, start; MODE=new) or after loading STATE at LOAD_AT and continuing (MODE=cont, as
-- tools/mame/swa_corridor.lua). Files: ram_<TAG>_400000.bin, ram_<TAG>_500000.bin; a snapshot.
local m = manager.machine
local prog = m.devices[":maincpu"].spaces["program"]
local mode = os.getenv("MODE") or "new"
local at = tonumber(os.getenv("DUMP_AT") or "3400")
local tag = os.getenv("TAG") or "x"
local st_name = os.getenv("STATE") or "taste06"
local load_at = tonumber(os.getenv("LOAD_AT") or "60")
local fields = {}
for _, port in pairs(m.ioport.ports) do for name, f in pairs(port.fields) do fields[name] = f end end
local function press(name, on) if on then fields[name]:set_value(1) else fields[name]:clear_value() end end
local frames = 0
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if mode == "new" then
        if frames == 1000 or frames == 1100 then press("Coin 1", true) end
        if frames == 1008 or frames == 1108 then press("Coin 1", false) end
        if frames == 1300 then press("1 Player Start", true) end
        if frames == 1308 then press("1 Player Start", false) end
    else
        if frames == load_at then m:load(st_name) end
        local k = frames - load_at
        if k == 200 or k == 430 then press("1 Player Start", true) end
        if k == 208 or k == 438 then press("1 Player Start", false) end
    end
    if frames == at then
        for _, r in ipairs({{0x400000, 0x10000}, {0x500000, 0x40000}}) do
            local f = assert(io.open(string.format("ram_%s_%06x.bin", tag, r[1]), "wb"))
            for a = r[1], r[1] + r[2] - 2, 2 do f:write(string.pack("<I2", prog:read_u16(a))) end
            f:close()
        end
        m.video:snapshot()
        m:exit()
    end
end)
