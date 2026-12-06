-- The reference for the sound board's 68000 (":m1audio:sndcpu"): every instruction MAME executes
-- from reset, with checksums of the registers, the status register and MAME's cycle count before
-- it, and every access the program makes to a device (UART, the two MultiPCM, their banks, the
-- YM3438, and anything unmapped). Needs -debug -debugger none. Files in the directory MAME was
-- started in:
--   m68ref.tr          "<sumD> <sumA> <SR> <cycles> <PC>: <instruction>" per instruction, before
--                      it executes; behind it "R|W <address> <data> <mask> <cycles>" per device
--                      access the instruction made, and the debugger's lines
--                      "(interrupted at ..., IRQ n)"
--   m68ref_init.txt    the sound CPU's registers at the start
-- sumD is the sum of Dk * (2k + 3), sumA the same over A0..A7 (A7 = the active stack pointer),
-- both to 32 bits. <cycles> is MAME's total cycle count of the CPU: at an instruction, the cycle
-- it starts; at an access, the cycle its bus cycle starts.
-- Environment:
--   REF_FRAMES=N       frames recorded (default 1500)
--   PLAY="400:Coin 1:8,..."   inputs, as tools/mame/play.lua takes them
local last = tonumber(os.getenv("REF_FRAMES") or "1500")
local cpu = manager.machine.devices[":m1audio:sndcpu"]
local prog = cpu.spaces["program"]
local dbg = manager.machine.debugger

-- the expressions are evaluated for the debugger's visible CPU
dbg.visible_cpu = cpu
dbg:command("focus :m1audio:sndcpu")

local function sum(prefix, last_name)
    local t = {}
    for k = 0, 7 do
        local n = (k == 7 and last_name) or (prefix .. k)
        t[#t + 1] = string.format("%s*%x", n, 2 * k + 3)
    end
    return "(" .. table.concat(t, "+") .. ")&ffffffff"
end
dbg:command('trace m68ref.tr,:m1audio:sndcpu,noloop,{tracelog "%08X %08X %04X %X ",' ..
            sum("d") .. ',' .. sum("a", "sp") .. ',sr,totalcycles}')

local function note(kind, offset, data, mask)
    dbg:command(string.format('tracelog "%s %06X %04X %04X %%X\\n",totalcycles', kind, offset, data, mask))
end

-- everything that is not ROM or RAM
local devices = {
    {0x040000, 0x07ffff}, {0x0a0000, 0xefffff}, {0xf10000, 0xffffff},
}
taps = {}
for _, r in ipairs(devices) do
    taps[#taps + 1] = prog:install_read_tap(r[1], r[2], "m68r", function(offset, data, mask)
        note("R", offset, data, mask)
    end)
    taps[#taps + 1] = prog:install_write_tap(r[1], r[2], "m68w", function(offset, data, mask)
        note("W", offset, data, mask)
    end)
end

do
    local f = assert(io.open("m68ref_init.txt", "w"))
    for name, st in pairs(cpu.state) do
        f:write(string.format("%s %X\n", name, st.value))
    end
    f:close()
end

-- inputs
local fields = {}
for tag, port in pairs(manager.machine.ioport.ports) do
    for name, field in pairs(port.fields) do fields[name] = field end
end
local plan = {}
for item in string.gmatch(os.getenv("PLAY") or "", "[^,]+") do
    local at, name, held, value = string.match(item, "^(%d+):([^:]+):(%d+):?(%-?%d*)$")
    local f = fields[name]
    if not f then error("no input field named " .. tostring(name)) end
    plan[#plan + 1] = {from = tonumber(at), to = tonumber(at) + tonumber(held), field = f,
                       value = tonumber(value) or 1}
end

local frames = 0
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    for _, p in ipairs(plan) do
        if frames == p.from then p.field:set_value(p.value) end
        if frames == p.to then p.field:clear_value() end
    end
    if frames >= last then
        dbg:command("trace off,:m1audio:sndcpu")
        print(string.format("reference written, %d frames", frames))
        manager.machine:exit()
    end
end)
