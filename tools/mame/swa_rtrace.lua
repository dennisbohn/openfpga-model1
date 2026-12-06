-- Star Wars Arcade: log reads of RAM (ADDR_LO..ADDR_HI, hex) with frame and V60 PC between frames F1 and F2 of a new game
-- (coins at 1000/1100, START at 1300). Each (PC, address) pair once, with its first frame and a count. -> rtrace_<TAG>.txt
local m = manager.machine
local cpu = m.devices[":maincpu"]
local prog = cpu.spaces["program"]
local lo = tonumber(os.getenv("ADDR_LO") or "40f7ce", 16)
local hi = tonumber(os.getenv("ADDR_HI") or "40f7cf", 16)
local f1 = tonumber(os.getenv("F1") or "1250")
local f2 = tonumber(os.getenv("F2") or "2600")
local tag = os.getenv("TAG") or "x"
local frames = 0
local seen, order = {}, {}
rtap = prog:install_read_tap(lo, hi, "rt", function(o, d, mask)
    if frames < f1 or frames > f2 then return end
    local key = string.format("%06x %06x %04x", cpu.state["PC"].value, o, mask & 0xffff)
    if not seen[key] then seen[key] = { frames, 0, d & 0xffff }; order[#order + 1] = key end
    seen[key][2] = seen[key][2] + 1
end)
local fields = {}
for _, port in pairs(m.ioport.ports) do for name, f in pairs(port.fields) do fields[name] = f end end
local function press(name, on) if on then fields[name]:set_value(1) else fields[name]:clear_value() end end
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if os.getenv("STATE") then
        -- (STATE: loaded at frame 60 (-state_directory!), START at 100 (continue) and 330 (pilot))
        if frames == 60 then m:load(os.getenv("STATE")) end
        if frames == 100 or frames == 330 then press("1 Player Start", true) end
        if frames == 108 or frames == 338 then press("1 Player Start", false) end
    else
        if frames == 1000 or frames == 1100 then press("Coin 1", true) end
        if frames == 1008 or frames == 1108 then press("Coin 1", false) end
        if frames == 1300 then press("1 Player Start", true) end
        if frames == 1308 then press("1 Player Start", false) end
    end
    if frames >= f2 then
        local out = io.open("rtrace_" .. tag .. ".txt", "w")
        out:write("pc     addr   mask first_frame count value\n")
        for _, k in ipairs(order) do out:write(string.format("%s %d %d %04x\n", k, seen[k][1], seen[k][2], seen[k][3])) end
        out:close(); m:exit()
    end
end)
