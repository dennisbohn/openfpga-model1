-- Disassemble V60 code with MAME's debugger (run with -debug -debugger none): DASM="0ebe00,200;0f3700,140"
-- (start, length in bytes, hex) into dasm_<start>.txt in the run directory, then quit.
local m = manager.machine
local frames = 0
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if frames == 5 then
        for s, l in string.gmatch(os.getenv("DASM") or "0ebe00,200", "(%x+),(%x+)") do
            m.debugger:command(string.format("dasm dasm_%s.txt,0x%s,0x%s", s, s, l))
        end
    end
    if frames == 10 then m:exit() end
end)
