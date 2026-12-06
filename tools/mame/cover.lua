-- Which program bytes a game's two CPUs read while it is played by random inputs: to find
-- instructions our small CPUs (v60u, m68u) have no microprogram for, without a trace of
-- every instruction (which runs at 2 % speed and fills the disk).
--   GAME=vf COVER_FRAMES=36000 sh tools/mame_run.sh tools/mame/cover.lua
-- Every COVER_COIN frames (default 900) a coin and a start; in between punch and kick are pressed
-- at random and the stick moves now and then (fixed seed); a snapshot every 6,000 frames shows
-- how far the play got. Written when done, and every 3,000 frames in case
-- the run is stopped: cover_v60.txt and cover_m68.txt in MAME's directory, one line per
-- distinct program counter seen at an instruction fetch (hex). tools/cover_check.py reads them.
local last = tonumber(os.getenv("COVER_FRAMES") or "36000")
local coin_every = tonumber(os.getenv("COVER_COIN") or "900")
local machine = manager.machine
local fields = {}
for _, port in pairs(machine.ioport.ports) do
    for name, field in pairs(port.fields) do fields[name] = field end
end
local function press(name, on)
    local f = fields[name]
    if f then if on then f:set_value(1) else f:clear_value() end end
end

touched = {v60 = {}, m68 = {}}
taps = {}   -- (global: a tap that Lua collects stops working)
local function tap(key, tag, first, lastaddr)
    local dev = machine.devices[tag]
    if not dev then return end
    local space = dev.spaces["program"]
    local t = touched[key]
    local pc = dev.state["PC"]
    taps[#taps + 1] = space:install_read_tap(first, lastaddr, key .. first, function(offset, data, mask)
        -- a read close behind the program counter is an instruction fetch: note the instruction's
        -- address (the V60's PC is the instruction's; the 68000's runs a word or two ahead)
        local p = pc.value & 0xffffff
        if offset >= p - 4 and offset < p + 24 and t[p] == nil then t[p] = 1 end
    end)
end
tap("v60", ":maincpu", 0x000000, 0x0fffff)
tap("v60", ":maincpu", 0x200000, 0x2fffff)
tap("v60", ":maincpu", 0xfc0000, 0xffffff)
tap("m68", ":m1audio:sndcpu", 0x000000, 0x03ffff)
tap("m68", ":m1audio:sndcpu", 0x080000, 0x09ffff)

local function dump()
    for key, t in pairs(touched) do
        local f = assert(io.open("cover_" .. key .. ".txt", "w"))
        for offset, mask in pairs(t) do f:write(string.format("%x %x\n", offset, mask)) end
        f:close()
    end
end

math.randomseed(12345)
local dirs = {"P1 Up", "P1 Down", "P1 Left", "P1 Right"}
local buttons = {"P1 Button 1", "P1 Button 2", "P1 Button 3"}
local held = {}
local frames = 0
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    local c = frames % coin_every
    if c == 300 then press("Coin 1", true) elseif c == 308 then press("Coin 1", false) end
    if c == 340 then press("1 Player Start", true) elseif c == 348 then press("1 Player Start", false) end
    if frames > 400 then
        -- (punch and kick at random beat the first opponents; a start now and then continues)
        if frames % 6 == 0 then
            press("P1 Button 1", math.random(2) == 1)
            press("P1 Button 2", math.random(2) == 1)
            press("P1 Button 3", math.random(8) == 1)
        end
        if frames % 60 == 0 then
            for _, d in ipairs(dirs) do press(d, false) end
            local k = math.random(8)
            if k <= 4 then press(dirs[k], true) end
        end
        if frames % 400 == 0 then press("1 Player Start", true) elseif frames % 400 == 12 then press("1 Player Start", false) end
    end
    if frames % 6000 == 0 then machine.video:snapshot() end
    if frames % 3000 == 0 then
        dump()
        print(string.format("cover: frame %d", frames))
    end
    if frames >= last then
        dump()
        machine:exit()
    end
end)
