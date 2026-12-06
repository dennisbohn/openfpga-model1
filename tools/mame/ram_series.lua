-- The V60's RAM as a series of snapshots over a PLAYED run (the play of tools/mame/dump_play.lua: same inputs, same
-- seed), to find where a game keeps a value that is seen on the screen (energy, time, lives).
--   GAME=wingwar SERIES_FROM=2700 SERIES_EVERY=30 SERIES_LAST=9600 sh tools/mame_run.sh tools/mame/ram_series.lua
-- ram_series.bin: per snapshot the backup RAM (400000, 64 KB) and the work RAM (500000, 256 KB); ram_series.txt:
-- the frame of each snapshot. A screenshot goes with every tenth one (snap/).
-- POKE="address:value[:size],..." (hex; size 1, 2 or 4 bytes, default 2) writes these every frame from SERIES_FROM
-- on - to try a find.
local from = tonumber(os.getenv("SERIES_FROM") or "2700")
local every = tonumber(os.getenv("SERIES_EVERY") or "30")
local last = tonumber(os.getenv("SERIES_LAST") or "9600")
local machine = manager.machine
local prog = machine.devices[":maincpu"].spaces["program"]
local fields = {}
for _, port in pairs(machine.ioport.ports) do
    for name, field in pairs(port.fields) do fields[name] = field end
end
local function press(name, v)
    local f = fields[name]
    if f then if v then f:set_value(1) else f:clear_value() end end
end
local function analog(name, v)
    local f = fields[name]
    if f then f:set_value(v) end
end
local pokes = {}
for item in string.gmatch(os.getenv("POKE") or "", "[^,]+") do
    local a, v, s = string.match(item, "^(%x+):(%x+):?(%d*)$")
    pokes[#pokes + 1] = {tonumber(a, 16), tonumber(v, 16), tonumber(s) or 2}
end
local buttons = {"Machine Gun", "Missile", "Smoke", "P1 Button 1", "P1 Button 2", "P1 Button 3"}
math.randomseed(4711)
local frames, shots = 0, 0
local out = assert(io.open("ram_series.bin", "wb"))
local log = assert(io.open("ram_series.txt", "w"))
local sx, sy = 128, 128
local regions = {{0x400000, 0x10000}, {0x500000, 0x40000}}
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    local c = frames % 900
    if c == 300 then press("Coin 1", true) elseif c == 308 then press("Coin 1", false) end
    if frames % 400 == 340 then press("1 Player Start", true) elseif frames % 400 == 352 then press("1 Player Start", false) end
    if frames > 400 then
        if frames % 6 == 0 then
            for _, b in ipairs(buttons) do press(b, math.random(3) == 1) end
        end
        if frames % 30 == 0 then
            sx = math.max(16, math.min(240, sx + math.random(-60, 60)))
            sy = math.max(16, math.min(240, sy + math.random(-60, 60)))
            analog("AD Stick X", sx); analog("AD Stick Y", sy)
            analog("P1 Pedal 1", math.random(60, 255))
        end
    end
    if frames >= from then
        for _, p in ipairs(pokes) do
            if p[3] == 1 then prog:write_u8(p[1], p[2]) elseif p[3] == 4 then prog:write_u32(p[1], p[2]) else prog:write_u16(p[1], p[2]) end
        end
    end
    if frames >= from and (frames - from) % every == 0 then
        for _, r in ipairs(regions) do
            local a = r[1]
            while a < r[1] + r[2] do
                local t = {}
                for k = 0, 2047 do t[#t + 1] = string.pack("<I2", prog:read_u16(a + 2 * k)) end
                out:write(table.concat(t))
                a = a + 4096
            end
        end
        log:write(string.format("%d\n", frames))
        shots = shots + 1
        if shots % 10 == 1 then machine.video:snapshot() end
    end
    if frames >= last then
        out:close(); log:close()
        machine:exit()
    end
end)
