-- Dump the V60's RAMs at the end of frame DUMP_FRAME (default 240: the settings screen a
-- board without backup RAM shows while it starts), take a snapshot of the picture, and quit.
-- Files in the directory MAME was started in: mem_<frame>_<address>.bin, one per RAM, bytes
-- in the order of the addresses; the picture goes to snap/vr/.
--   400000 backup RAM     500000 work RAM       600000 display lists    700000 tile RAM
--   780000 character RAM  900000 palette        910000 colour table
local at = tonumber(os.getenv("DUMP_FRAME") or "240")
local prog = manager.machine.devices[":maincpu"].spaces["program"]
local rams = {
    {0x400000, 0x10000}, {0x500000, 0x40000}, {0x600000, 0x20000}, {0x700000, 0x10000},
    {0x780000, 0x80000}, {0x900000, 0x4000}, {0x910000, 0xc000},
}
local frames = 0
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if frames == at then
        for _, r in ipairs(rams) do
            local f = assert(io.open(string.format("mem_%d_%06x.bin", at, r[1]), "wb"))
            local a = r[1]
            while a < r[1] + r[2] do
                local t = {}
                for k = 0, 2047 do t[#t + 1] = string.pack("<I2", prog:read_u16(a + 2 * k)) end
                f:write(table.concat(t))
                a = a + 4096
            end
            f:close()
        end
        manager.machine.video:snapshot()
        print(string.format("memories dumped at frame %d", frames))
        manager.machine:exit()
    end
end)
