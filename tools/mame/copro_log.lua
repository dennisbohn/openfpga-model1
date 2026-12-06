-- Everything the V60 exchanges with the coprocessor (D00000-DFFFFF, memory and I/O space) while
-- MAME plays a game by random punches and kicks, for the replay through our coprocessor
-- (sim/tgp/tb_tgp_replay.sv, tools/sim_tgp_replay.sh).
--   GAME=vf LOG_FRAMES=12000 sh tools/mame_run.sh tools/mame/copro_log.lua
-- LOG_FROM=n: nothing is written before frame n (the play still runs from the start), so that
-- a later part of the game fits into a file; the replay then starts from the coprocessor RAM
-- as it is at that frame, which is written to copro_ram.txt.
-- Player 1's energy is kept at its maximum (Virtua Fighter: 4006D2 <- 501182), so that the play
-- reaches later opponents. copro.txt: "<R|W> <m|i> <address> <data> <mask>" per access, hex.
local last = tonumber(os.getenv("LOG_FRAMES") or "6000")
local from = tonumber(os.getenv("LOG_FROM") or "0")
local machine = manager.machine
local cpu = machine.devices[":maincpu"]
local out = assert(io.open("copro.txt", "w"))
local frames = 0
local on = from == 0
-- MAME repeats an access that met an empty result FIFO or a full command FIFO: the access is
-- made (a read gives 0), the V60 is held, and the instruction runs again. Only the access that
-- went through belongs to the traffic. A repeated instruction is known by its state: the same
-- program counter and the same registers as at the access before it to the same FIFO half.
local reg = {}
for k = 0, 28 do reg[#reg + 1] = cpu.state["R" .. k] end
for _, n in ipairs({"AP", "FP", "SP"}) do reg[#reg + 1] = cpu.state[n] end
local pcs = cpu.state["PC"]
local function sig()
    local v = pcs.value
    for k = 1, 32 do v = (v * 31 + reg[k].value) & 0xffffffffffff end
    return v
end
local buf = {}
local last_r, last_r_sig, last_w, last_w_sig = nil, nil, nil, nil     -- the last pair's first entry in buf
dropped_r, dropped_w = 0, 0
local function flush()
    -- (the last pairs stay: a repetition may still take them back)
    local keep = math.min(last_r or #buf + 1, last_w or #buf + 1)
    if keep > 1 then
        out:write(table.concat(buf, "\n", 1, keep - 1), "\n")
        local nb = {}
        for k = keep, #buf do nb[#nb + 1] = buf[k] end
        buf = nb
        if last_r then last_r = last_r - keep + 1 end
        if last_w then last_w = last_w - keep + 1 end
    end
end
local function drop(first)
    table.remove(buf, first + 1); table.remove(buf, first)
    if last_r and last_r > first then last_r = last_r - 2 end
    if last_w and last_w > first then last_w = last_w - 2 end
end
taps = {}
for _, sp in ipairs({{"program", "m"}, {"io", "i"}}) do
    local space = cpu.spaces[sp[1]]
    local tag = sp[2]
    taps[#taps + 1] = space:install_read_tap(0xd00000, 0xdfffff, "r" .. tag, function(offset, data, mask)
        if not on then return end
        if (offset & 0xe0002) == 0x80000 then
            local g = sig()
            if last_r and g == last_r_sig then drop(last_r); dropped_r = dropped_r + 1 end
            last_r = #buf + 1; last_r_sig = g
        end
        buf[#buf + 1] = string.format("R %s %x %x %x", tag, offset, data, mask)
    end)
    taps[#taps + 1] = space:install_write_tap(0xd00000, 0xdfffff, "w" .. tag, function(offset, data, mask)
        if not on then return end
        if (offset & 0xe0002) == 0x80000 then
            local g = sig()
            if last_w and g == last_w_sig then drop(last_w); dropped_w = dropped_w + 1 end
            last_w = #buf + 1; last_w_sig = g
        end
        buf[#buf + 1] = string.format("W %s %x %x %x", tag, offset, data, mask)
    end)
end
local fields = {}
for _, port in pairs(machine.ioport.ports) do
    for name, field in pairs(port.fields) do fields[name] = field end
end
local function press(name, v)
    local f = fields[name]
    if f then if v then f:set_value(1) else f:clear_value() end end
end
local prog = cpu.spaces["program"]
math.randomseed(12345)
local dirs = {"P1 Up", "P1 Down", "P1 Left", "P1 Right"}
notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    if frames == from and not on then
        -- the coprocessor's RAM as MAME has it now: the replay loads it first
        local share = machine.memory.shares[":copro_ram"] or machine.memory.shares[":mr2"]
        local f = assert(io.open("copro_ram.txt", "w"))
        if share then
            for a = 0, share.size - 4, 4 do f:write(string.format("%08x\n", share:read_u32(a))) end
        end
        f:close()
        on = true
    end
    if emu.romname() == "vf" then          -- (the energy is Virtua Fighter's; no other game's memory is touched)
        local max = prog:read_u16(0x501182)
        if max > 0 then prog:write_u16(0x4006d2, max) end
    end
    local c = frames % 900
    if c == 300 then press("Coin 1", true) elseif c == 308 then press("Coin 1", false) end
    if c == 340 then press("1 Player Start", true) elseif c == 348 then press("1 Player Start", false) end
    if frames > 400 then
        if frames % 6 == 0 then
            press("P1 Button 1", math.random(2) == 1)
            press("P1 Button 2", math.random(2) == 1)
            press("P1 Button 3", math.random(8) == 1)
        end
        if frames % 60 == 0 then
            for _, d in ipairs(dirs) do press(d, false) end
            local k = math.random(8)
            if k <= 4 then press(dirs[k], true) end
        end
        if frames % 400 == 0 then press("1 Player Start", true) elseif frames % 400 == 12 then press("1 Player Start", false) end
        -- a machine with a flight stick (Wing War): its buttons, the stick and the throttle too (no other
        -- machine has these fields, so their plays stay as they were)
        if fields["AD Stick X"] then
            if frames % 6 == 3 then
                press("Machine Gun", math.random(3) == 1)
                press("Missile", math.random(6) == 1)
                press("Smoke", math.random(10) == 1)
            end
            if frames % 30 == 15 then
                fields["AD Stick X"]:set_value(math.random(16, 240))
                fields["AD Stick Y"]:set_value(math.random(16, 240))
                if fields["P1 Pedal 1"] then fields["P1 Pedal 1"]:set_value(math.random(40, 255)) end
            end
        end
    end
    if frames % 3000 == 0 then machine.video:snapshot() end
    if frames % 4 == 0 then flush() end
    if frames >= last then
        last_r = nil; last_w = nil; flush()
        print(string.format("copro log: %d repeated reads and %d repeated writes left out", dropped_r, dropped_w))
        out:close()
        machine:exit()
    end
end)
