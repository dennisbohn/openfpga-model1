-- Star Wars Arcade: start a game (two coins, start) and hold RAM words at given values from frame
-- POKE_FROM to POKE_TO, to find which word selects the stage; snapshots at SNAPS frames.
--   POKES="40f740=5,40f72a=7"  POKE_FROM=1300  POKE_TO=1700  SNAPS="1500,1800,2100"  LAST=2200
-- Snapshots go to snap/swa/ in the run directory (build/mamerun_swa).
local m = manager.machine
local prog = m.devices[":maincpu"].spaces["program"]
local pokes = {}
for a, v in string.gmatch(os.getenv("POKES") or "", "(%x+)=(%x+)") do
    pokes[#pokes + 1] = { tonumber(a, 16), tonumber(v, 16) }
end
local from = tonumber(os.getenv("POKE_FROM") or "1300")
local to = tonumber(os.getenv("POKE_TO") or "1700")
local last = tonumber(os.getenv("LAST") or "2200")
local snaps = {}
for f in string.gmatch(os.getenv("SNAPS") or "1500,1800,2100", "%d+") do snaps[tonumber(f)] = true end
local fields = {}
for _, port in pairs(m.ioport.ports) do for name, f in pairs(port.fields) do fields[name] = f end end
local plan = {
    [1000] = { "Coin 1", 1 }, [1008] = { "Coin 1", 0 }, [1100] = { "Coin 1", 1 }, [1108] = { "Coin 1", 0 },
    [1300] = { "1 Player Start", 1 }, [1308] = { "1 Player Start", 0 },
}
local frames = 0
local log = io.open("stage_poke.txt", "w")
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    local p = plan[frames]
    if p then if p[2] == 1 then fields[p[1]]:set_value(1) else fields[p[1]]:clear_value() end end
    if frames >= from and frames <= to then
        for _, pk in ipairs(pokes) do prog:write_u16(pk[1], pk[2]) end
    end
    if frames % 100 == 0 then
        log:write(string.format("%d 40f726=%x 40f72a=%x 40f738=%x 40f740=%x time=%d\n", frames,
            prog:read_u16(0x40f726), prog:read_u16(0x40f72a), prog:read_u16(0x40f738), prog:read_u16(0x40f740),
            prog:read_u16(0x40f774)))
    end
    if snaps[frames] then m.video:snapshot() end
    if frames >= last then log:close(); m:exit() end
end)
