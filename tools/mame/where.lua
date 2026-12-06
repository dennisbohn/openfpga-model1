-- Where are the V60 and the TGP? Prints both program counters every 30 frames for 600 frames:
-- a machine that hangs shows the same few addresses again and again.
local frames = 0
local cpu = manager.machine.devices[":maincpu"]
local tgp = manager.machine.devices[":copro_tgp"] or manager.machine.devices[":tgp_copro"]
if not tgp then
    for tag, dev in pairs(manager.machine.devices) do
        if string.find(tag, "tgp") or string.find(tag, "copro") then print("device " .. tag) end
    end
end
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if frames % 30 == 0 then
        local s = string.format("frame %4d  V60 pc=%08X", frames, cpu.state["PC"].value)
        if tgp then s = s .. string.format("  TGP pc=%04X", (tgp.state["CURPC"] or tgp.state["GENPC"]).value) end
        print(s)
    end
    if frames >= 600 then manager.machine:exit() end
end)
