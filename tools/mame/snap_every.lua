-- Save a snapshot every SNAP_EVERY frames (default 300) until SNAP_LAST (default 3600), then
-- quit. The pictures land in snap/vr/ of the directory MAME was started in.
local every = tonumber(os.getenv("SNAP_EVERY") or "300")
local last = tonumber(os.getenv("SNAP_LAST") or "3600")
local frames = 0
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if frames % every == 0 then
        manager.machine.video:snapshot()
        print(string.format("snapshot at frame %d", frames))
    end
    if frames >= last then
        manager.machine:exit()
    end
end)
