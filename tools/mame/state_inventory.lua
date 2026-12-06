-- List what a MAME machine holds for the running game -> state_inventory.txt: devices (tag, type); the state entries of
-- the devices named in STATE_OF (comma list of tags); the main CPU's address map (ranges and handler types).
-- Everything inside pcall, and MAME always exits (a script error must not leave MAME running).
local m = manager.machine
local at = tonumber(os.getenv("AT") or "300")
local frames = 0
local function body(o)
    o:write("== devices\n")
    for tag, dev in pairs(m.devices) do o:write(string.format("%-36s %s\n", tag, tostring(dev.shortname))) end
    for tag in string.gmatch(os.getenv("STATE_OF") or ":tgp", "[^,]+") do
        o:write("== state of " .. tag .. "\n")
        local dev = m.devices[tag]
        if not dev then o:write("   (no such device)\n") else
            local ok, st = pcall(function() return dev.state end)
            if ok and st then
                for name, e in pairs(st) do
                    local okv, v = pcall(function() return e.value end)
                    o:write(string.format("    %-14s %s\n", name, okv and string.format("%x", v) or "?"))
                end
            end
            local oks, sp = pcall(function() return dev.spaces end)
            if oks and sp then for sname, s in pairs(sp) do o:write(string.format("    space %s: %s-bit data, %s-bit address\n", sname, tostring(s.data_width), tostring(s.address_width))) end end
        end
    end
    o:write("== maincpu program map\n")
    local sp = m.devices[":maincpu"].spaces["program"]
    for _, e in ipairs(sp.map.entries) do
        o:write(string.format("  %06x-%06x  read %s  write %s  share %s  region %s\n", e.address_start, e.address_end,
            tostring(e.read and e.read.handlertype), tostring(e.write and e.write.handlertype), tostring(e.share), tostring(e.region)))
    end
end
n = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if frames ~= at then return end
    local o = io.open("state_inventory.txt", "w")
    local ok, err = pcall(body, o)
    if not ok then o:write("ERROR: " .. tostring(err) .. "\n") end
    o:close()
    m:exit()
end)
