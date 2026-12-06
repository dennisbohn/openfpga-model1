-- A played run with the 2D layer's memories dumped at several frames, for tools/sim_video.sh (the 2D layer alone
-- against the reference) on screens of the game itself, not only of its attract mode.
--   GAME=wingwar DUMP_FRAMES=600,900,1500 sh tools/mame_run.sh tools/mame/dump_play.lua
-- Coin at frame 300, start at 340 and every 400 frames, the buttons and the stick at random (seeded: two runs do
-- the same). Files as tools/mame/dump_mem.lua's, of the tile RAM (700000), the character RAM (780000) and the
-- palette (900000) only; a snapshot with each (frames.txt: which snapshot is which frame).
local want = {}
local last = 0
for n in string.gmatch(os.getenv("DUMP_FRAMES") or "600", "%d+") do
    want[tonumber(n)] = true
    if tonumber(n) > last then last = tonumber(n) end
end
local machine = manager.machine
local prog = machine.devices[":maincpu"].spaces["program"]
local rams = {{0x700000, 0x10000}, {0x780000, 0x80000}, {0x900000, 0x4000}}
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
local buttons = {"Machine Gun", "Missile", "Smoke", "P1 Button 1", "P1 Button 2", "P1 Button 3"}
math.randomseed(4711)
local frames, shots = 0, 0
local log = assert(io.open("frames.txt", "w"))
local sx, sy = 128, 128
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
    if want[frames] then
        for _, r in ipairs(rams) do
            local f = assert(io.open(string.format("mem_%d_%06x.bin", frames, r[1]), "wb"))
            local a = r[1]
            while a < r[1] + r[2] do
                local t = {}
                for k = 0, 2047 do t[#t + 1] = string.pack("<I2", prog:read_u16(a + 2 * k)) end
                f:write(table.concat(t))
                a = a + 4096
            end
            f:close()
        end
        machine.video:snapshot()
        shots = shots + 1
        log:write(string.format("%d %d\n", shots, frames))
    end
    if frames >= last then
        log:close()
        machine:exit()
    end
end)
