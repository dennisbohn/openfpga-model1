-- Trace the V60 between two frames (needs -debug -debugger none). Environment:
--   TR_FROM, TR_TO   first and last frame of the window (default 400, 410)
--   TR_FILE          trace file, in the directory MAME was started in (default v60.tr)
--   TR_NOLOOP=1      every instruction, loops not folded (large: 2 million lines a second)
local from = tonumber(os.getenv("TR_FROM") or "400")
local to = tonumber(os.getenv("TR_TO") or "410")
local file = os.getenv("TR_FILE") or "v60.tr"
local opt = os.getenv("TR_NOLOOP") and ",noloop" or ""
local frames = 0
local dbg = manager.machine.debugger
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if frames == from then
        dbg:command("trace " .. file .. ",maincpu" .. opt)
        print("trace on at frame " .. frames)
    end
    if frames == to then
        dbg:command("trace off,maincpu")
        print("trace off at frame " .. frames)
        manager.machine:exit()
    end
end)
