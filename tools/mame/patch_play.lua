-- Try ROM patches (a test aid's "patches" of games/<aid>/roms.json) in MAME over a PLAYED run (the play of
-- tools/mame/dump_play.lua: same inputs, same seed), before they go into an image.
--   GAME=wingwar PATCHES="1f1e2:d6f300000400cdcd,40000:f01855..." BYTES=40b456,40b856 LAST=9600 \
--       sh tools/mame_run.sh tools/mame/patch_play.lua [-debug -debugger none with DASM="40000,20"]
-- PATCHES: address:hex bytes, written into the ROM region (:maincpu) before the game starts; PATCHES empty: the
-- same run unpatched. BYTES: RAM bytes logged every 60 frames to patch_play.txt. A snapshot every 600 frames.
-- DASM="start,length;..." (needs -debug -debugger none): the patched code as MAME disassembles it -> dasm_<start>.txt.
local m = manager.machine
local region = m.memory.regions[":maincpu"]
local prog = m.devices[":maincpu"].spaces["program"]
local log = assert(io.open("patch_play.txt", "w"))
for item in string.gmatch(os.getenv("PATCHES") or "", "[^,]+") do
    local a, hex = string.match(item, "^(%x+):(%x+)$")
    a = tonumber(a, 16)
    local old = {}
    for i = 0, #hex / 2 - 1 do
        old[#old + 1] = string.format("%02x", region:read_u8(a + i))
        region:write_u8(a + i, tonumber(string.sub(hex, 2 * i + 1, 2 * i + 2), 16))
    end
    log:write(string.format("patched %06x: %s -> %s\n", a, table.concat(old), hex))
end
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
local buttons = {"Machine Gun", "Missile", "Smoke", "P1 Button 1", "P1 Button 2", "P1 Button 3"}
math.randomseed(4711)
local frames = 0
local sx, sy = 128, 128
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if frames == 5 and os.getenv("DASM") then
        for s, l in string.gmatch(os.getenv("DASM"), "(%x+),(%x+)") do
            m.debugger:command(string.format("dasm dasm_%s.txt,0x%s,0x%s", s, s, l))
        end
    end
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
