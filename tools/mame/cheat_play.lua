-- A game's cheat file (games/<game>/cheats.xml, copied to build/cheat/<game>.xml) tried in MAME over a PLAYED run
-- (the play of tools/mame/dump_play.lua), with MAME's own cheat plugin reading the file:
--   GAME=wingwar CHEATS=1 CHEAT_ON=2700 CHEAT_OFF=0 BYTES=40b456,40b856 LAST=9600 \
--       sh tools/mame_run.sh tools/mame/cheat_play.lua -plugin cheat -cheatpath <build/cheat as a Windows path>
-- CHEATS: the numbers of the cheats to turn on (in the file's order, from 1) at frame CHEAT_ON, and off again at
-- CHEAT_OFF (0: never). BYTES: RAM bytes logged every 60 frames to cheat_play.txt. A snapshot every 600 frames.
local m = manager.machine
local prog = m.devices[":maincpu"].spaces["program"]
local log = assert(io.open("cheat_play.txt", "w"))
local on_at = tonumber(os.getenv("CHEAT_ON") or "2")
local off_at = tonumber(os.getenv("CHEAT_OFF") or "0")
local which = {}
for n in string.gmatch(os.getenv("CHEATS") or "1", "%d+") do which[#which + 1] = tonumber(n) end
local bytes = {}
for item in string.gmatch(os.getenv("BYTES") or "", "%x+") do bytes[#bytes + 1] = tonumber(item, 16) end
local last = tonumber(os.getenv("LAST") or "9600")
local fields = {}
for _, port in pairs(m.ioport.ports) do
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
local function switch(state)
    for _, n in ipairs(which) do
        local c = emu.plugin.cheat.get(n)
        if c then
            c.set_enabled(state)
            log:write(string.format("cheat %d \"%s\" %s at frame\n", n, tostring(c.desc), state and "on" or "off"))
        else
            log:write(string.format("there is no cheat %d\n", n))
        end
    end
end
local buttons = {"Machine Gun", "Missile", "Smoke", "P1 Button 1", "P1 Button 2", "P1 Button 3"}
math.randomseed(4711)
local frames = 0
local sx, sy = 128, 128
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if frames == on_at then switch(true) end
    if frames == off_at then switch(false) end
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
    if frames % 60 == 0 and #bytes > 0 then
        local t = {}
        for _, a in ipairs(bytes) do t[#t + 1] = string.format("%02x", prog:read_u8(a)) end
        log:write(string.format("%d %s\n", frames, table.concat(t, " ")))
    end
    if frames % 600 == 0 then m.video:snapshot() end
    if frames >= last then
        log:close()
        m:exit()
    end
end)
