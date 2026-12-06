-- Who writes a RAM value: every write to the watched addresses over a PLAYED run (the play of
-- tools/mame/dump_play.lua: same inputs, same seed), with the frame and the V60's program counter.
--   GAME=wingwar WATCH=401db4,40b456 WATCH_FROM=2700 WATCH_LAST=9000 sh tools/mame_run.sh tools/mame/write_pc.lua
-- watch.txt: "<frame> pc <PC> <address> <- <data> (mask <mask>)" per write that changes the word, at most WATCH_MAX
-- (default 400) lines per address. An address is a byte address; its 16-bit word is watched.
local from = tonumber(os.getenv("WATCH_FROM") or "0")
local last = tonumber(os.getenv("WATCH_LAST") or "9000")
local max = tonumber(os.getenv("WATCH_MAX") or "400")
local machine = manager.machine
local cpu = machine.devices[":maincpu"]
local prog = cpu.spaces["program"]
local pcs = cpu.state["PC"]
local out = assert(io.open("watch.txt", "w"))
local frames = 0
local count, prev = {}, {}
taps = {}
for item in string.gmatch(os.getenv("WATCH") or "", "%x+") do
    local a = tonumber(item, 16) & ~1
    count[a] = 0
    taps[#taps + 1] = prog:install_write_tap(a, a + 1, "w" .. item, function(offset, data, mask)
        if frames < from then return end
        local old = prog:read_u16(a)
        local new = (old & ~mask) | (data & mask)
        if new ~= old and count[a] < max then
            count[a] = count[a] + 1
            out:write(string.format("%d pc %06X %06X <- %04X (mask %04X), was %04X\n", frames, pcs.value, offset, data & mask, mask, old))
        end
    end)
end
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
    if frames >= last then
        out:close()
        machine:exit()
    end
end)
