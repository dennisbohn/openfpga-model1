-- Star Wars Arcade: reach the CONTINUE screen and dump RAM 400000-40FFFF / 500000-53FFFF there.
-- MODE=new: a new game (two coins, start); once its timer counts (stage 1), the timer is set to
--           TIMER_SET (40F774, 30 ticks a second) so that the mission ends soon.
-- MODE=cont: load STATE after LOAD_AT frames (the user's corridor save ends at the continue screen).
-- The dump is taken DUMP_AFTER frames after the CONTINUE screen was found (palette-independent check:
-- the timer stops and stays; here simply a fixed frame: DUMP_AT). Files ram_<TAG>_400000.bin etc.
-- Snapshots every SNAP_EVERY frames. Log: contdump_<TAG>.txt (frame, timer).
local m = manager.machine
local prog = m.devices[":maincpu"].spaces["program"]
local mode = os.getenv("MODE") or "new"
local tag = os.getenv("TAG") or "x"
local dump_at = tonumber(os.getenv("DUMP_AT") or "5000")
local timer_set = tonumber(os.getenv("TIMER_SET") or "60")
local st_name = os.getenv("STATE") or "taste06"
local load_at = tonumber(os.getenv("LOAD_AT") or "60")
local snap_every = tonumber(os.getenv("SNAP_EVERY") or "0")
local fields = {}
for _, port in pairs(m.ioport.ports) do for name, f in pairs(port.fields) do fields[name] = f end end
local function press(name, on) if on then fields[name]:set_value(1) else fields[name]:clear_value() end end
local frames, set_done, prev_t = 0, false, nil
local log = io.open("contdump_" .. tag .. ".txt", "w")
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if mode == "new" then
        if frames == 1000 or frames == 1100 then press("Coin 1", true) end
        if frames == 1008 or frames == 1108 then press("Coin 1", false) end
        if frames == 1300 then press("1 Player Start", true) end
        if frames == 1308 then press("1 Player Start", false) end
        local t = prog:read_u16(0x40f774)
        -- the stage's timer runs once it changes from one frame to the next
        if not set_done and prev_t and t ~= prev_t and t < 6000 and frames > 3000 then
            prog:write_u16(0x40f774, timer_set); set_done = true
            log:write(string.format("%d timer set to %d\n", frames, timer_set))
        end
        prev_t = t
    else
        if frames == load_at then m:load(st_name) end
    end
    if frames % 100 == 0 then log:write(string.format("%d timer %d\n", frames, prog:read_u16(0x40f774))) end
    if snap_every > 0 and frames % snap_every == 0 then m.video:snapshot() end
    if frames == dump_at then
        for _, r in ipairs({{0x400000, 0x10000}, {0x500000, 0x40000}}) do
            local f = assert(io.open(string.format("ram_%s_%06x.bin", tag, r[1]), "wb"))
            for a = r[1], r[1] + r[2] - 2, 2 do f:write(string.pack("<I2", prog:read_u16(a))) end
            f:close()
        end
        m.video:snapshot()
        log:close()
        m:exit()
    end
end)
