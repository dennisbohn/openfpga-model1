-- Does a credit survive a restart (backup RAM 400000-40FFFF = MAME's nvram = the core's .sav)?
-- COINS=n coins at 1000, 1100, ...; screenshot credit_<TAG>.png at SHOT; exit at SHOT+2 (MAME writes nvram on exit).
local m = manager.machine
local coins = tonumber(os.getenv("COINS") or "0")
local shot = tonumber(os.getenv("SHOT") or "1400")
local tag = os.getenv("TAG") or "x"
local fields = {}
for _, port in pairs(m.ioport.ports) do for name, f in pairs(port.fields) do fields[name] = f end end
local frames = 0
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    for i = 0, coins - 1 do
        if frames == 1000 + 100 * i then fields["Coin 1"]:set_value(1) end
        if frames == 1008 + 100 * i then fields["Coin 1"]:clear_value() end
    end
    if frames == shot then m.screens[":screen"]:snapshot("credit_" .. tag .. ".png") end
    if frames >= shot + 2 then m:exit() end
end)
