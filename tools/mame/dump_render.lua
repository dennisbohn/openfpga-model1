-- Capture everything MAME's Model 1 renderer (model1_v.cpp) reads when it draws a frame, for
-- tools/render_ref.py, and the picture MAME made of it.
--   DUMP_FRAMES=420,1000,5312 sh tools/mame_run.sh tools/mame/dump_render.lua
-- DUMP_FRAMES is a list of frame numbers (counted like the other instruments: the n-th call of
-- the frame notifier); an entry may also be a range, 5300-5330, or a range with a step,
-- 400-5400/200. DUMP_FRAME=<n> is accepted for a single frame. MAME quits after the last one.
-- DUMP_DIR=<name> names the output directory instead of "render"; PLAY=<plan> presses buttons
-- (see below). For every frame n a directory render/<n>/ is made in the directory MAME was
-- started in (build/mamerun), holding
--   600000.bin  both display lists          700000.bin  tile RAM
--   780000.bin  character RAM               900000.bin  palette
--   910000.bin  colour table                (bytes in the order of the V60 addresses)
--   tgpram.bin  the renderer's colour RAM (m_tgp_ram, 16-bit words from address 0x40000 on),
--               as it was BEFORE this frame was rendered; trailing zero words left out
--   polyram.bin the renderer's polygon RAM (m_poly_ram, 32-bit words), likewise
--   state.txt   the list control words, the screen's frame number, and the state the list
--               walk carries from frame to frame as it was before this frame was rendered
--   snap.png    MAME's picture of this frame
--
-- Why this is consistent: the screen is drawn at the end of the vertical blanking
-- (VIDEO_UPDATE_AFTER_VBLANK) and the frame notifier runs right after that with no CPU time in
-- between, so the RAMs read here are exactly what screen_update just used. The colour RAM and
-- the view state are changed by the renderer itself while it walks the list; they are
-- therefore taken one notifier earlier, after the previous frame's rendering. The view state
-- (light parameters of command 6, mode word of command 7, the last viewport, zoom, light
-- vector and view shift) is not reachable from Lua; this script follows it by walking, every
-- frame from the reset on, the same list MAME renders.
local wanted = {}
local last = 0
for item in string.gmatch(os.getenv("DUMP_FRAMES") or os.getenv("DUMP_FRAME") or "5312", "[^,]+") do
    local a, b, step = string.match(item, "^(%d+)-(%d+)/(%d+)$")
    if not a then a, b = string.match(item, "^(%d+)-(%d+)$") end
    if not a then a = string.match(item, "^(%d+)$"); b = a end
    assert(a, "DUMP_FRAMES: cannot read '" .. item .. "'")
    for n = tonumber(a), tonumber(b), tonumber(step or "1") do
        wanted[n] = true
        if n > last then last = n end
    end
end

local machine = manager.machine

-- PATCHES="0c7f64:6569cdcd...,0c2a8c:5e70...": bytes written over the ROM copy (region :maincpu) at the start
-- (for research only, e.g. to keep a recording in step; the test aids that were patched games are gone since 2026-12-06).
if os.getenv("PATCHES") and os.getenv("PATCHES") ~= "" then
    local region = machine.memory.regions[":maincpu"]
    for a, hex in string.gmatch(os.getenv("PATCHES"), "(%x+):(%x+)") do
        local addr = tonumber(a, 16)
        for i = 0, #hex // 2 - 1 do region:write_u8(addr + i, tonumber(hex:sub(2 * i + 1, 2 * i + 2), 16)) end
    end
end

-- PLAY presses buttons, as in tools/mame/play.lua: "420:Coin 1:8,560:1 Player Start:8" is
-- frame:field name:frames held, and frame:name:frames:value sets an analogue field.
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

local prog = machine.devices[":maincpu"].spaces["program"]
local screen = machine.screens[":screen"]
local items = machine.devices[":"].items
local tgp_ram = emu.item(items["0/m_tgp_ram"])
local poly_ram = emu.item(items["0/m_poly_ram"])
local lfs = require("lfs")
local cwd = lfs.currentdir()
local out = os.getenv("DUMP_DIR") or "render"

-- the state MAME's view_t keeps between frames, as the raw words of the last commands
local lightparam = {}                 -- index -> word of command 6
local spec = 0                        -- bit 0 of the last command 7
local viewport = {0, 0, 0, 0, 0, 0}   -- 16-bit words at +4 .. +14 of the last command 3
local zoom = {0, 0}                   -- command 9
local light = nil                     -- command 0xa; nil: never set (MAME starts with 0,0,0)
local trans = {0, 0}                  -- command 0xc
local rendered = 0                    -- frames in which the renderer walked a list

-- WALK_STATS=<file>: per walked list one line "frame objects parts other" (command 2 = an object, its parts =
-- the entries of its loop) - a cheap measure of the geometry's work in each frame
local wstats = os.getenv("WALK_STATS") and io.open(os.getenv("WALK_STATS"), "w")
local w_obj, w_part, w_other = 0, 0, 0
local function walk(base)
    local function rd(x) return prog:read_u16(base + 2 * (x & 0x7fff)) end
    local function ri(x) return rd(x) | (rd(x + 1) << 16) end
    local off, guard = 0, 0
    w_obj, w_part, w_other = 0, 0, 0
    while guard < 40000 do
        guard = guard + 1
        local t = ri(off)
        if t == 0 then off = off + 2
        elseif t == 1 or t == 0x41 then off = off + 8
        elseif t == 2 then
            w_obj = w_obj + 1
            off = off + 18
            local g2 = 0
            while g2 < 40000 do
                g2 = g2 + 1
                local st = ri(off + 2) & 3
                if st == 0 then break end
                w_part = w_part + 1
                off = off + ((st == 2) and 12 or 20)
            end
            off = off + 4
        elseif t == 3 then
            for k = 0, 5 do viewport[k + 1] = rd(off + 4 + 2 * k) end
            off = off + 16
        elseif t == 4 then off = off + 6 + ((ri(off + 4) + 1) & 0xfffff) * 2
        elseif t == 5 then off = off + 6 + (ri(off + 4) & 0xfffff) * 2
        elseif t == 6 then
            local adr, n = ri(off + 2), ri(off + 4) & 0xfffff
            for k = 0, n - 1 do lightparam[(adr + k) & 0xff] = ri(off + 6 + 2 * k) end
            off = off + 6 + n * 2
        elseif t == 7 then spec = ri(off + 2) & 1; off = off + 4
        elseif t == 8 then off = off + 4
        elseif t == 9 then zoom = {ri(off + 2), ri(off + 4)}; off = off + 6
        elseif t == 0xa then light = {ri(off + 2), ri(off + 4), ri(off + 6)}; off = off + 8
        elseif t == 0xb then off = off + 26
        elseif t == 0xc then trans = {ri(off + 2), ri(off + 4)}; off = off + 6
        else break end
    end
end

local function state_text()
    local t = {}
    t[#t + 1] = string.format("spec_enable %d", spec)
    t[#t + 1] = string.format("viewport %04x %04x %04x %04x %04x %04x", table.unpack(viewport))
    t[#t + 1] = string.format("zoom %08x %08x", zoom[1], zoom[2])
    if light then t[#t + 1] = string.format("light %08x %08x %08x", light[1], light[2], light[3]) end
    t[#t + 1] = string.format("trans %08x %08x", trans[1], trans[2])
    for k = 0, 255 do
        if lightparam[k] then t[#t + 1] = string.format("lightparam %d %08x", k, lightparam[k]) end
    end
    t[#t + 1] = string.format("frames_rendered_before %d", rendered)
    return table.concat(t, "\n") .. "\n"
end

-- an item's content without its trailing zero bytes (rounded up to whole words)
local function trimmed(item)
    local s = item:read_block(0, item.size * item.count)
    local n = #s
    while n > 0 and string.byte(s, n) == 0 do n = n - 1 end
    n = (n + item.size - 1) // item.size * item.size
    return string.sub(s, 1, n)
end

local function write(path, data)
    local f = assert(io.open(path, "wb"))
    f:write(data)
    f:close()
end

local rams = {{0x600000, 0x20000}, {0x700000, 0x10000}, {0x780000, 0x80000},
              {0x900000, 0x4000}, {0x910000, 0xc000}}
-- what was taken one notifier before a wanted frame; for frame 1 that is the reset state
local before = wanted[1] and {tgp = "", poly = "", state = state_text()} or nil
local frames = 0

notif = emu.add_machine_frame_notifier(function()
    frames = frames + 1
    for _, p in ipairs(plan) do
        if frames == p.from then p.field:set_value(p.value) end
        if frames == p.to then p.field:clear_value() end
    end
    local ctl0, ctl1 = prog:read_u16(0x680000), prog:read_u16(0x680002)
    if wanted[frames] then
        local dir = string.format("%s/%s/%d", cwd, out, frames)
        lfs.mkdir(cwd .. "/" .. out)
        lfs.mkdir(dir)
        for _, r in ipairs(rams) do
            write(string.format("%s/%06x.bin", dir, r[1]),
                  prog:read_range(r[1], r[1] + r[2] - 1, 16, 2))
        end
        write(dir .. "/tgpram.bin", before.tgp)
        write(dir .. "/polyram.bin", before.poly)
        write(dir .. "/state.txt", string.format("frame %d\nframe_number %d\nlistctl %04x %04x\n",
              frames, screen:frame_number(), ctl0, ctl1) .. before.state)
        screen:snapshot(dir .. "/snap.png")
        print(string.format("frame %d dumped, listctl %04x %04x", frames, ctl0, ctl1))
        before = nil
    end
    -- follow the renderer: it walks the list bit 6 selects when the low five bits of the
    -- second control word are set (the read of 680000 already shows the latched bit 6)
    if (ctl1 & 0x1f) == 0x1f then
        rendered = rendered + 1
        walk(((ctl0 & 0x40) ~= 0) and 0x610000 or 0x600000)
        if wstats then wstats:write(string.format("%d %d %d\n", frames, w_obj, w_part)) end
    end
    if wanted[frames + 1] then
        before = {tgp = trimmed(tgp_ram), poly = trimmed(poly_ram), state = state_text()}
    end
    if frames >= last then machine:exit() end
end)
