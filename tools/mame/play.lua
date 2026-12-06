-- Press buttons at given frames and quit: for runs that need a coin and a start.
--   PLAY="420:Coin 1:8,560:Start 1:8"   frame:field name:frames held, comma separated
--   PLAY_LAST=2400                      the frame to quit at
--   PLAY_LIST=1                         only print the names of all input fields and quit
-- Analogue fields are set with frame:name:frames:value (the value while held).
local last = tonumber(os.getenv("PLAY_LAST") or "2400")
local fields = {}
for tag, port in pairs(manager.machine.ioport.ports) do
    for name, field in pairs(port.fields) do
        fields[name] = field
        if os.getenv("PLAY_LIST") then print(tag, name, field.is_analog and "analog" or "") end
    end
end
if os.getenv("PLAY_LIST") then
    manager.machine:exit()
    return
end
local plan = {}
for item in string.gmatch(os.getenv("PLAY") or "", "[^,]+") do
    local at, name, held, value = string.match(item, "^(%d+):([^:]+):(%d+):?(%-?%d*)$")
    local f = fields[name]
    if not f then error("no input field named " .. tostring(name)) end
    plan[#plan + 1] = {from = tonumber(at), to = tonumber(at) + tonumber(held), field = f,
                       value = tonumber(value) or 1}
end
local frames = 0
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    for _, p in ipairs(plan) do
        if frames == p.from then p.field:set_value(p.value) end
        if frames == p.to then p.field:clear_value() end
    end
    if frames >= last then
        manager.machine:exit()
    end
end)
