-- Write both display lists (600000-61FFFF) and the list control word at frame DUMP_FRAME
-- (default 5312, the heaviest frame of the attract mode) to dlist_<frame>.bin in the directory
-- MAME was started in, then quit.
local want = tonumber(os.getenv("DUMP_FRAME") or "5312")
local frames = 0
local sp = manager.machine.devices[":maincpu"].spaces["program"]
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if frames == want then
        local f = io.open(string.format("dlist_%d.bin", want), "wb")
        local t = {}
        for a = 0x600000, 0x61fffe, 2 do
            local w = sp:read_u16(a)
            t[#t + 1] = string.char(w & 0xff, w >> 8)
            if #t == 4096 then f:write(table.concat(t)); t = {} end
        end
        f:write(table.concat(t))
        f:close()
        print(string.format("lists written at frame %d, listctl %04x %04x", frames,
                            sp:read_u16(0x680000), sp:read_u16(0x680002)))
        manager.machine:exit()
    end
end)
