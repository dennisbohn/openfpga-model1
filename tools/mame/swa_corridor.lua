-- Star Wars Arcade, the Death Star reactor corridor: boot, load the user's save STATE (default
-- taste06, from -state_directory) at frame LOAD_AT, answer the CONTINUE screen with START, and log
-- per frame when the V60 writes the display lists, the 3D palette (1000-13FF, 0) and the list
-- control, in scanlines from the frame notifier (as build/swa_writes.lua):
--   k  l0:n,first,last  l1:n,first,last  pal:n,changed,first,last  shown:s  ctlw:n  time:t
-- Fire is pressed now and then. Snapshots every SNAP_EVERY frames. Output: corridor_writes.txt.
local m = manager.machine
local cpu = m.devices[":maincpu"]
local prog = cpu.spaces["program"]
local st_name = os.getenv("STATE") or "taste06"
local load_at = tonumber(os.getenv("LOAD_AT") or "60")
local cont_at = tonumber(os.getenv("CONT_AT") or "200")      -- frames after the load
local last = tonumber(os.getenv("RUN_AFTER") or "2000")
local snap_every = tonumber(os.getenv("SNAP_EVERY") or "100")
local t0 = m.time:as_double()
local function line() return math.floor((m.time:as_double() - t0) * 16000000.0 / 656.0) end
local st = {}
local function reset()
    st = { l0 = { 0, -1, -1 }, l1 = { 0, -1, -1 }, pal = { 0, 0, -1, -1 }, ctlw = 0 }
end
reset()
local function note(t, ln)
    t[1] = t[1] + 1
    if t[2] < 0 then t[2] = ln end
    t[3] = ln
end
t1 = prog:install_write_tap(0x600000, 0x60ffff, "l0", function() note(st.l0, line()) end)
t2 = prog:install_write_tap(0x610000, 0x61ffff, "l1", function() note(st.l1, line()) end)
t3 = prog:install_write_tap(0x900000, 0x903fff, "pal", function(o, d, mask)
    if (o >= 0x902000 and o <= 0x9027ff) or o <= 0x900001 then
        local ln = line()
        st.pal[1] = st.pal[1] + 1
        local old = prog:read_u16(o & ~1)
        if ((old ~ d) & mask & 0xffff) ~= 0 then st.pal[2] = st.pal[2] + 1 end
        if st.pal[3] < 0 then st.pal[3] = ln end
        st.pal[4] = ln
    end
end)
t4 = prog:install_write_tap(0x680000, 0x680003, "ctl", function() st.ctlw = st.ctlw + 1 end)
local fields = {}
for _, port in pairs(m.ioport.ports) do for name, f in pairs(port.fields) do fields[name] = f end end
local out = io.open("corridor_writes.txt", "w")
local frames, loaded = 0, nil
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if frames == load_at then m:load(st_name); loaded = frames end
    if loaded then
        local k = frames - loaded
        if k == cont_at then fields["1 Player Start"]:set_value(1) end
        if k == cont_at + 8 then fields["1 Player Start"]:clear_value() end
        -- the pilot selection after the CONTINUE: START again instead of its countdown
        if k == cont_at + 230 then fields["1 Player Start"]:set_value(1) end
        if k == cont_at + 238 then fields["1 Player Start"]:clear_value() end
        if k > cont_at + 300 and k % 30 == 0 then fields["P1 Button 1"]:set_value(1) end
        if k > cont_at + 300 and k % 30 == 10 then fields["P1 Button 1"]:clear_value() end
        local shown = (prog:read_u16(0x680000) >> 6) & 1
        out:write(string.format("%d l0:%d,%d,%d l1:%d,%d,%d pal:%d,%d,%d,%d shown:%d ctlw:%d time:%d\n", k,
            st.l0[1], st.l0[2], st.l0[3], st.l1[1], st.l1[2], st.l1[3],
            st.pal[1], st.pal[2], st.pal[3], st.pal[4], shown, st.ctlw, prog:read_u16(0x40f774)))
        if snap_every > 0 and k % snap_every == 0 then m.video:snapshot() end
        if k >= last then out:close(); m:exit() end
    end
    reset()
    t0 = m.time:as_double()
end)
