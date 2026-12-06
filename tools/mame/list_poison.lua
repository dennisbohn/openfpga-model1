-- Does the game ever rely on what a display list held before it writes it again? (2026-11-27, for the
-- core's plan to give each writing of a list its own copy.) POISON=1: when the V60 begins to write a
-- list again after a pause (POISON_GAP ms, default 8), the whole list is zeroed first. Snapshots every
-- SNAP_EVERY frames from SNAP_FROM to SNAP_LAST into snap/; compare a run with POISON=1 with one without.
--   PLAY="1000:Coin 1:8,..." as tools/mame/play.lua
local poison = os.getenv("POISON") == "1"
local gap = tonumber(os.getenv("POISON_GAP") or "8") / 1000
local every = tonumber(os.getenv("SNAP_EVERY") or "25")
local from = tonumber(os.getenv("SNAP_FROM") or "1000")
local last = tonumber(os.getenv("SNAP_LAST") or "4100")
local prog = manager.machine.devices[":maincpu"].spaces["program"]
local fields = {}
for tag, port in pairs(manager.machine.ioport.ports) do
    for name, field in pairs(port.fields) do fields[name] = field end
end
local plan = {}
for item in string.gmatch(os.getenv("PLAY") or "", "[^,]+") do
    local at, name, held = string.match(item, "^(%d+):([^:]+):(%d+)$")
    plan[#plan + 1] = {from = tonumber(at), to = tonumber(at) + tonumber(held), field = fields[name]}
end
local frames = 0
local lastw = {[0] = -1, [1] = -1}
local busy = false
bursts = 0
local function hit(offset)
    if busy then return end
    local l = (offset >> 16) & 1
    local t = manager.machine.time:as_double()
    if poison and frames > 900 and t - lastw[l] > gap then
        busy = true
        local base = 0x600000 + l * 0x10000
        for a = base, base + 0xfffc, 4 do prog:write_u32(a, 0) end
        busy = false
        bursts = bursts + 1
    end
    lastw[l] = t
end
wtap = prog:install_write_tap(0x600000, 0x61ffff, "lists", function(offset, data, mask) hit(offset) end)
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    for _, p in ipairs(plan) do
        if frames == p.from then p.field:set_value(1) end
        if frames == p.to then p.field:clear_value() end
    end
    if frames >= from and frames % every == 0 then manager.machine.video:snapshot() end
    if frames >= last then print("lists zeroed before a writing: " .. bursts); manager.machine:exit() end
end)
