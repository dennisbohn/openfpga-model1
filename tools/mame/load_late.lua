-- Load a saved state (STATE, from the -state_directory) after LOAD_AT frames of a normal boot, then
-- count the V60's display list writes per frame and note its PC, to see whether the game runs on.
-- Snapshots SNAP_AFTER frames after the load (comma list). Output: load_late.txt.
local m = manager.machine
local cpu = m.devices[":maincpu"]
local prog = cpu.spaces["program"]
local st = os.getenv("STATE") or "taste06"
local at = tonumber(os.getenv("LOAD_AT") or "60")
local last = tonumber(os.getenv("RUN_AFTER") or "300")
local snaps = {}
for f in string.gmatch(os.getenv("SNAP_AFTER") or "50,250", "%d+") do snaps[tonumber(f)] = true end
local lw = 0
t1 = prog:install_write_tap(0x600000, 0x61ffff, "lists", function() lw = lw + 1 end)
local frames, loaded_at = 0, nil
local out = io.open("load_late.txt", "w")
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if frames == at then m:load(st) ; loaded_at = frames end
    if loaded_at then
        local k = frames - loaded_at
        out:write(string.format("%d list_writes %d pc %06x time %d\n", k, lw, cpu.state["PC"].value, prog:read_u16(0x40f774)))
        if snaps[k] then m.video:snapshot() end
        if k >= last then out:close(); m:exit() end
    end
    lw = 0
end)
