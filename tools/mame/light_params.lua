-- Print every light parameter upload (display list command 6) and every mode word (command
-- 7) the game issues, once per distinct content, up to frame LP_UNTIL (default 6000).
-- The display list walk follows tools/mame_vr_drive.lua of alphanu1's sega-model1-mister
-- (https://github.com/alphanu1/sega-model1-mister, GPL-3.0-or-later).
local last = tonumber(os.getenv("LP_UNTIL") or "6000")
local sp = manager.machine.devices[":maincpu"].spaces["program"]
local seen = {}
local frames = 0

local function walk(base)
    local function rd(x) return sp:read_u16(base + 2 * (x & 0x7fff)) end
    local function ri(x) return rd(x) | (rd(x + 1) << 16) end
    local off, guard = 0, 0
    while guard < 40000 and off < 0x8000 do
        guard = guard + 1
        local t = ri(off)
        if t == 0 then off = off + 2
        elseif t == 1 or t == 0x41 then off = off + 8
        elseif t == 2 then
            off = off + 18
            while true do
                local st = ri(off + 2) & 3
                if st == 0 then break end
                off = off + ((st == 2) and 12 or 20)
            end
            off = off + 4
        elseif t == 3 then off = off + 16
        elseif t == 4 then off = off + 6 + ((ri(off + 4) + 1) & 0xffff) * 2
        elseif t == 5 then off = off + 6 + (ri(off + 4) & 0xffff) * 2
        elseif t == 6 then
            local adr, n = ri(off + 2), ri(off + 4) & 0xffff
            local s = string.format("cmd6 adr=%d n=%d:", adr, n)
            for k = 0, n - 1 do s = s .. string.format(" %08x", ri(off + 6 + 2 * k)) end
            if not seen[s] then seen[s] = true; print(string.format("frame %d %s", frames, s)) end
            off = off + 6 + n * 2
        elseif t == 7 then
            local s = string.format("cmd7 %08x", ri(off + 2))
            if not seen[s] then seen[s] = true; print(string.format("frame %d %s", frames, s)) end
            off = off + 4
        elseif t == 8 then off = off + 4
        elseif t == 9 or t == 0xc then off = off + 6
        elseif t == 0xa then off = off + 8
        elseif t == 0xb then off = off + 26
        else break end
    end
end

notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    walk(0x600000)
    walk(0x610000)
    if frames >= last then manager.machine:exit() end
end)
