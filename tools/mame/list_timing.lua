-- When, within a frame, does the game write its display lists and the list control word?
--   LT_LAST=5400 sh tools/mame_run.sh tools/mame/list_timing.lua
-- Write taps on 600000-61FFFF (both display lists) and 680000-680003 (list control) note the
-- time of every write. One line per frame goes to list_timing.txt (LT_OUT names another file)
-- in the directory MAME was started in:
--   frame  n0 first0 last0  n1 first1 last1  ctl: time=value ...  ctl2: time=value ...
-- frame is the number of the frame notifier that FOLLOWS the writes (the same count the other
-- instruments use: notifier n draws picture n). n0/n1 are the words written into list 0/1
-- since the previous notifier, first/last the times of the first and last of them (-1: none).
-- A time is in hundredths of a scanline since the previous notifier: the notifier runs
-- at the start of line 0 (end of the vertical blanking, where MAME draws the picture), lines
-- 0-383 are shown, 384-423 are the blanking; a frame is 424 lines of 656 clocks of 16 MHz.
-- "ctl" lists the writes to 680000 (the low byte's value is shown); "ctl2" those to 680002.
-- PLAY presses buttons as in tools/mame/play.lua.
local last = tonumber(os.getenv("LT_LAST") or "5400")
local machine = manager.machine
local prog = machine.devices[":maincpu"].spaces["program"]
local out = assert(io.open(os.getenv("LT_OUT") or "list_timing.txt", "w"))

local plan = {}
if os.getenv("PLAY") then
    local fields = {}
    for _, port in pairs(machine.ioport.ports) do
        for name, field in pairs(port.fields) do fields[name] = field end
    end
    for item in string.gmatch(os.getenv("PLAY"), "[^,]+") do
        local at, name, held, value = string.match(item, "^(%d+):([^:]+):(%d+):?(%-?%d*)$")
        local f = fields[name]
        if not f then error("no input field named " .. tostring(name)) end
        plan[#plan + 1] = {from = tonumber(at), to = tonumber(at) + tonumber(held), field = f,
                           value = tonumber(value) or 1}
    end
end

-- the time since the previous notifier in hundredths of a scanline
local t0 = machine.time:as_double()
local function now()
    return math.floor((machine.time:as_double() - t0) * 16000000.0 / 656.0 * 100.0 + 0.5)
end

local n = {0, 0}
local first = {-1, -1}
local lastw = {-1, -1}
local ctl, ctl2 = {}, {}

tap_lists = prog:install_write_tap(0x600000, 0x61ffff, "lists", function(offset, data, mask)
    local k = (offset >= 0x610000) and 2 or 1
    local t = now()
    n[k] = n[k] + 1
    if first[k] < 0 then first[k] = t end
    lastw[k] = t
end)
tap_ctl = prog:install_write_tap(0x680000, 0x680003, "listctl", function(offset, data, mask)
    if offset < 0x680002 then
        ctl[#ctl + 1] = string.format("%d=%02x", now(), data & 0xff)
    else
        ctl2[#ctl2 + 1] = string.format("%d=%02x", now(), data & 0xff)
    end
end)

local frames = 0
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    for _, p in ipairs(plan) do
        if frames == p.from then p.field:set_value(p.value) end
        if frames == p.to then p.field:clear_value() end
    end
    out:write(string.format("%d  %d %d %d  %d %d %d  ctl: %s  ctl2: %s\n", frames,
              n[1], first[1], lastw[1], n[2], first[2], lastw[2],
              table.concat(ctl, " "), table.concat(ctl2, " ")))
    n = {0, 0}
    first = {-1, -1}
    lastw = {-1, -1}
    ctl, ctl2 = {}, {}
    t0 = machine.time:as_double()
    if frames >= last then
        out:close()
        machine:exit()
    end
end)
