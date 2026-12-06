-- Star Wars Arcade: a new game whose stage-1 timer is cut short, then at the CONTINUE screen a coin,
-- RAM words set (POKES="40f05a=1,40be80=3", hex) from POKE_FROM to POKE_TO, START (continue) at CONT_AT,
-- START again at CONT_AT + 230 (pilot selection). Snapshots at SNAPS; ends at LAST.
local m = manager.machine
local prog = m.devices[":maincpu"].spaces["program"]
local pokes = {}
-- (a "b" before the address: a byte, e.g. POKES="b40f7b7=1")
for b, a, v in string.gmatch(os.getenv("POKES") or "", "(b?)(%x+)=(%x+)") do pokes[#pokes + 1] = { tonumber(a, 16), tonumber(v, 16), b == "b" } end
local pf = tonumber(os.getenv("POKE_FROM") or "4250")
local pt = tonumber(os.getenv("POKE_TO") or "4320")
local cont_at = tonumber(os.getenv("CONT_AT") or "4300")
local last = tonumber(os.getenv("LAST") or "5600")
local snaps = {}
for f in string.gmatch(os.getenv("SNAPS") or "5100,5350,5600", "%d+") do snaps[tonumber(f)] = true end
local fields = {}
for _, port in pairs(m.ioport.ports) do for name, f in pairs(port.fields) do fields[name] = f end end
local function press(name, on) if on then fields[name]:set_value(1) else fields[name]:clear_value() end end
local frames, set_done, prev_t = 0, false, nil
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if frames == 1000 or frames == 1100 or frames == cont_at - 50 then press("Coin 1", true) end
    if frames == 1008 or frames == 1108 or frames == cont_at - 42 then press("Coin 1", false) end
    if frames == 1300 or frames == cont_at or frames == cont_at + 230 then press("1 Player Start", true) end
    if frames == 1308 or frames == cont_at + 8 or frames == cont_at + 238 then press("1 Player Start", false) end
    local t = prog:read_u16(0x40f774)
    if not set_done and prev_t and t ~= prev_t and t < 6000 and frames > 3000 then
        prog:write_u16(0x40f774, 60); set_done = true
    end
    prev_t = t
    if frames >= pf and frames <= pt then
        for _, pk in ipairs(pokes) do if pk[3] then prog:write_u8(pk[1], pk[2]) else prog:write_u16(pk[1], pk[2]) end end
    end
    if snaps[frames] then m.video:snapshot() end
    if frames >= last then m:exit() end
end)
