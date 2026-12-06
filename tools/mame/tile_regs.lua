-- the tile generator's registers (tile RAM words 5000-5005: hscr, vscr, ctrl of the pairs 0/1 and 2/3) whenever
-- they change -> tile_regs.txt. LAST frames.
local m = manager.machine
local mem = m.devices[":maincpu"].spaces["program"]
local out = io.open("tile_regs.txt", "w")
local frames, prev = 0, ""
local last = tonumber(os.getenv("LAST") or "7000")
tr_n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    local s = ""
    for i = 0, 7 do s = s .. string.format(" %04x", mem:read_u16(0x70a000 + 2 * i)) end
    if s ~= prev and (frames % 4 == 0 or true) then out:write("f" .. frames .. s .. "\n"); prev = s end
    if frames >= last then out:close(); m:exit() end
end)
