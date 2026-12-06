-- Load STATE at frame 60 (after boot; -state_directory!) and take screenshots <STATE>_k<k>.png at the frames after
-- the load given in KS (default 2,60,180), without input. Also writes stinfo_<STATE>.txt: timer, shields, stage byte.
local m = manager.machine
local prog = m.devices[":maincpu"].spaces["program"]
local st = os.getenv("STATE") or "taste04"
local ks = {}
local kmax = 0
for k in string.gmatch(os.getenv("KS") or "2,60,180", "%d+") do ks[tonumber(k)] = true; kmax = math.max(kmax, tonumber(k)) end
local frames = 0
local o = io.open("stinfo_" .. st .. ".txt", "w")
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    local k = frames - 60
    if k == 0 then m:load(st) end
    if k > 0 and ks[k] then
        m.screens[":screen"]:snapshot(string.format("%s_k%d.png", st, k))
        o:write(string.format("k%d timer %d shields %04x stage %d\n", k, prog:read_u16(0x40f774), prog:read_u16(0x40f772), prog:read_u8(0x40f7ce)))
    end
    if k >= kmax + 1 then o:close(); m:exit() end
end)
