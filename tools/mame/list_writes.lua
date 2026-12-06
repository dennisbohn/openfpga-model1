-- Per frame and list: how many writes the V60 made into it and from where to where (LW_FROM..LW_TO frames).
local from = tonumber(os.getenv("LW_FROM") or "3600")
local to = tonumber(os.getenv("LW_TO") or "3700")
local prog = manager.machine.devices[":maincpu"].spaces["program"]
local fields = {}
for tag, port in pairs(manager.machine.ioport.ports) do for name, field in pairs(port.fields) do fields[name] = field end end
local plan = {}
for item in string.gmatch(os.getenv("PLAY") or "", "[^,]+") do
    local at, name, held = string.match(item, "^(%d+):([^:]+):(%d+)$")
    plan[#plan + 1] = {from = tonumber(at), to = tonumber(at) + tonumber(held), field = fields[name]}
end
local frames = 0
cnt = {[0] = 0, [1] = 0}; lo = {[0] = 0xfffff, [1] = 0xfffff}; hi = {[0] = 0, [1] = 0}
wtap = prog:install_write_tap(0x600000, 0x61ffff, "lists", function(o, d, mask)
    local l = (o >> 16) & 1; local a = o & 0xffff
    cnt[l] = cnt[l] + 1
    if a < lo[l] then lo[l] = a end
    if a > hi[l] then hi[l] = a end
end)
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    for _, p in ipairs(plan) do
        if frames == p.from then p.field:set_value(1) end
        if frames == p.to then p.field:clear_value() end
    end
    if frames >= from then
        print(string.format("f%d ctl %04x | list0 %d writes %04x-%04x | list1 %d writes %04x-%04x", frames,
              prog:read_u16(0x680000), cnt[0], lo[0], hi[0], cnt[1], lo[1], hi[1]))
    end
    cnt = {[0] = 0, [1] = 0}; lo = {[0] = 0xfffff, [1] = 0xfffff}; hi = {[0] = 0, [1] = 0}
    if frames >= to then manager.machine:exit() end
end)
