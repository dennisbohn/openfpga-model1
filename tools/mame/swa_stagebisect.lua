-- Star Wars Arcade: find the stage variable by transplanting RAM bytes into the stage-1 CONTINUE screen.
-- MODE=make: new game, stage-1 timer cut short, coin at 4250, state "s1cont" saved at 4290 (-state_directory!).
-- MODE=run: load s1cont at LOAD_AT, write the bytes of POKEFILE ("addr value" hex per line) for 3 frames,
--           START at LOAD_AT+40 (continue) and +270 (pilot), screenshot <TAG>.png at LOAD_AT+40+800 (briefing).
-- DUMP=1 (run): RAM dumps ram_<TAG>_<region>.bin one frame after the load (before any poke).
local m = manager.machine
local prog = m.devices[":maincpu"].spaces["program"]
local mode = os.getenv("MODE") or "run"
local tag = os.getenv("TAG") or "x"
local load_at = tonumber(os.getenv("LOAD_AT") or "60")
local shot_after = tonumber(os.getenv("SHOT_AFTER") or "800")
local st = os.getenv("STATE") or "s1cont"
local s1 = tonumber(os.getenv("START1") or "40")
local fields = {}
for _, port in pairs(m.ioport.ports) do for name, f in pairs(port.fields) do fields[name] = f end end
local function press(name, on) if on then fields[name]:set_value(1) else fields[name]:clear_value() end end
local pokes = {}
if os.getenv("POKEFILE") then
    for line in io.lines(os.getenv("POKEFILE")) do
        local a, v = line:match("(%x+)%s+(%x+)")
        if a then pokes[#pokes + 1] = { tonumber(a, 16), tonumber(v, 16) } end
    end
end
local regions = { { 0x400000, 0x10000 }, { 0x500000, 0x40000 } }
local function dump(t)
    for _, r in ipairs(regions) do
        local f = assert(io.open(string.format("ram_%s_%06x.bin", t, r[1]), "wb"))
        for a = r[1], r[1] + r[2] - 2, 2 do f:write(string.pack("<I2", prog:read_u16(a))) end
        f:close()
    end
end
local frames, set_done, prev_t = 0, false, nil
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if mode == "make" then
        if frames == 1000 or frames == 1100 or frames == 4250 then press("Coin 1", true) end
        if frames == 1008 or frames == 1108 or frames == 4258 then press("Coin 1", false) end
        if frames == 1300 then press("1 Player Start", true) end
        if frames == 1308 then press("1 Player Start", false) end
        local t = prog:read_u16(0x40f774)
        if not set_done and prev_t and t ~= prev_t and t < 6000 and frames > 3000 then
            prog:write_u16(0x40f774, 60); set_done = true
        end
        prev_t = t
        if frames == 4290 then m:save("s1cont") end
        if frames == 4300 then m.screens[":screen"]:snapshot(tag .. "_made.png") end
        if frames >= 4310 then m:exit() end
        return
    end
    local k = frames - load_at
    if k == 0 then m:load(st) end
    if k == 1 and os.getenv("DUMP") == "1" then dump(tag) end
    if k >= 1 and k <= 3 then for _, p in ipairs(pokes) do prog:write_u8(p[1], p[2]) end end
    if k == s1 or k == s1 + 230 then press("1 Player Start", true) end
    if k == s1 + 8 or k == s1 + 238 then press("1 Player Start", false) end
    if k == s1 + shot_after then m.screens[":screen"]:snapshot(tag .. ".png") end
    if k >= s1 + shot_after + 2 then m:exit() end
end)
