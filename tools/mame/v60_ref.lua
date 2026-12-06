-- The reference for the V60: every instruction MAME executes from reset, with a checksum of
-- the 32 registers and the PSW before it, and every value the program reads from anything
-- that is not plain RAM or ROM. Needs -debug -debugger none. Files in the directory MAME was
-- started in:
--   v60ref.tr          "<checksum> <PSW> <address>: <instruction>" per instruction, after it
--                      "R P|I <address> <data> <mask>" per 16-bit read of a device that the
--                      instruction made (P program space, I the I/O space), and the
--                      debugger's lines "(interrupted at ..., IRQ n)"
--   v60ref_init.txt    the registers at the start
-- REF_FRAMES frames are recorded (default 280: up to the first result the game takes from
-- the TGP).
-- The checksum is the sum of R(k) * (2k + 3) over k = 0..31, its low 32 bits.
--
-- The reads go into the trace file through the debugger, so that they stand behind the
-- instruction that made them: MAME retries an instruction that finds the TGP's FIFO empty,
-- and neither the program counter nor the time tells one execution from the next.
local last = tonumber(os.getenv("REF_FRAMES") or "280")
local cpu = manager.machine.devices[":maincpu"]
local prog = cpu.spaces["program"]
local io = cpu.spaces["io"]
local dbg = manager.machine.debugger

local names = {}
for k = 0, 28 do names[#names + 1] = "r" .. k end
names[#names + 1] = "ap"
names[#names + 1] = "fp"
names[#names + 1] = "sp"
local terms = {}
for k, n in ipairs(names) do terms[#terms + 1] = string.format("%s*%x", n, 2 * (k - 1) + 3) end
local cmd = 'trace v60ref.tr,maincpu,noloop,{tracelog "%08X %08X ",(' .. table.concat(terms, "+") .. ')&ffffffff,psw}'
dbg:command(cmd)

local function note(space, offset, data, mask)
    dbg:command(string.format('tracelog "R %s %06X %04X %04X\\n"', space, offset, data, mask))
end

-- everything in the program space that is not ROM or plain RAM
local devices = {
    {0x300000, 0x3fffff}, {0x410000, 0x4fffff}, {0x540000, 0x5fffff}, {0x620000, 0x6fffff},
    {0x710000, 0x77ffff}, {0x800000, 0x8fffff}, {0x904000, 0x90ffff}, {0x91c000, 0xf7ffff},
}
taps = {}
for _, r in ipairs(devices) do
    taps[#taps + 1] = prog:install_read_tap(r[1], r[2], "ref", function(offset, data, mask)
        note("P", offset, data, mask)
    end)
end
if io then
    taps[#taps + 1] = io:install_read_tap(0, 0xffffff, "refio", function(offset, data, mask)
        note("I", offset, data, mask)
    end)
end

do
    local f = assert(_G.io.open("v60ref_init.txt", "w"))
    for name, st in pairs(cpu.state) do
        f:write(string.format("%s %X\n", name, st.value))
    end
    f:close()
end

-- PLAY="<frame>:<input field>:<frames held>[:<value>],..." presses inputs (as build/play_snap.lua)
local plan = {}
do
    local fields = {}
    for _, port in pairs(manager.machine.ioport.ports) do
        for name, field in pairs(port.fields) do fields[name] = field end
    end
    for item in string.gmatch(os.getenv("PLAY") or "", "[^,]+") do
        local at, name, held, value = string.match(item, "^(%d+):([^:]+):(%d+):?(%-?%d*)$")
        local f = fields[name]
        if not f then error("no input field named " .. tostring(name)) end
        plan[#plan + 1] = {from = tonumber(at), to = tonumber(at) + tonumber(held), field = f,
                           value = tonumber(value) or 1}
    end
end

local frames = 0
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    for _, p in ipairs(plan) do
        if frames == p.from then p.field:set_value(p.value) end
        if frames == p.to then p.field:clear_value() end
    end
    if frames >= last then
        dbg:command("trace off,maincpu")
        print(string.format("reference written, %d frames", frames))
        manager.machine:exit()
    end
end)
