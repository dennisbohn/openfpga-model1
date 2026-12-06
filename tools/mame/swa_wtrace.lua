-- Star Wars Arcade: log every write to some RAM words (ADDRS, hex, comma list) with frame, V60 PC and
-- value: in a new game (MODE=new, coins and start as usual) or after loading STATE and continuing
-- (MODE=cont, as tools/mame/swa_corridor.lua). Output wtrace_<TAG>.txt. Ends at LAST.
local m = manager.machine
local cpu = m.devices[":maincpu"]
local prog = cpu.spaces["program"]
local mode = os.getenv("MODE") or "new"
local tag = os.getenv("TAG") or "x"
local last = tonumber(os.getenv("LAST") or "4000")
local st_name = os.getenv("STATE") or "taste06"
local load_at = tonumber(os.getenv("LOAD_AT") or "60")
local out = io.open("wtrace_" .. tag .. ".txt", "w")
local frames = 0
wtaps = {}   -- (global: a tap is removed when Lua collects its handler object)
-- (a range "40f700-40f7ff" taps all of it)
for a, b2 in string.gmatch(os.getenv("ADDRS") or "40f05a", "(%x+)%-?(%x*)") do
    local addr = tonumber(a, 16)
    local hi = (b2 ~= "" and tonumber(b2, 16)) or (addr + 1)
    wtaps[#wtaps + 1] = prog:install_write_tap(addr, hi, "w" .. a, function(o, d, mask)
        out:write(string.format("f%d pc %06x [%06x] <- %04x (mask %04x)\n", frames, cpu.state["PC"].value, o, d & 0xffff, mask & 0xffff))
    end)
end
local fields = {}
for _, port in pairs(m.ioport.ports) do for name, f in pairs(port.fields) do fields[name] = f end end
local function press(name, on) if on then fields[name]:set_value(1) else fields[name]:clear_value() end end
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if mode == "new" then
        if frames == 1000 or frames == 1100 then press("Coin 1", true) end
        if frames == 1008 or frames == 1108 then press("Coin 1", false) end
        if frames == 1300 then press("1 Player Start", true) end
        if frames == 1308 then press("1 Player Start", false) end
    else
        if frames == load_at then m:load(st_name) end
        local k = frames - load_at
        if k == 200 or k == 430 then press("1 Player Start", true) end
        if k == 208 or k == 438 then press("1 Player Start", false) end
    end
    if frames >= last then out:close(); m:exit() end
end)
