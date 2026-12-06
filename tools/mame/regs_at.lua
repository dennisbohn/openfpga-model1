-- The V60's registers whenever the code at BP (hex, the instruction's first word) is fetched after frame FROM,
-- at most MAXN times -> regs_at.txt. PLAY as tools/mame/v60_ref.lua ("<frame>:<field>:<frames>,...").
local bp = tonumber(os.getenv("BP") or "ffe566", 16) & ~3
local from = tonumber(os.getenv("FROM") or "0")
local last = tonumber(os.getenv("LAST") or "1100")
local maxn = tonumber(os.getenv("MAXN") or "40")
local m = manager.machine
local cpu = m.devices[":maincpu"]
local prog = cpu.spaces["program"]
local fields = {}
for _, port in pairs(m.ioport.ports) do for name, f in pairs(port.fields) do fields[name] = f end end
local plan = {}
for item in string.gmatch(os.getenv("PLAY") or "", "[^,]+") do
    local at, name, held = string.match(item, "^(%d+):([^:]+):(%d+)")
    plan[#plan + 1] = {tonumber(at), tonumber(at) + tonumber(held), fields[name]}
end
local out = assert(io.open("regs_at.txt", "w"))
local frames, n = 0, 0
local names = {"PC", "R1", "R2", "R9", "R10", "R11", "R12", "R19", "R20", "R21", "R22", "AP"}
tap = prog:install_read_tap(bp, bp + 3, "regsat", function(offset, data, mask)
    if frames < from or n >= maxn then return end
    n = n + 1
    local t = {}
    for _, k in ipairs(names) do t[#t + 1] = string.format("%s=%x", k, cpu.state[k].value) end
    out:write(string.format("frame %d %s\n", frames, table.concat(t, " ")))
end)
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    for _, p in ipairs(plan) do
        if frames == p[1] then p[3]:set_value(1) end
        if frames == p[2] then p[3]:clear_value() end
    end
    if frames >= last then out:close(); m:exit() end
end)
