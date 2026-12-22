--   Copyright (C) 2026 PCSX-Redux authors
--
--   This program is free software; you can redistribute it and/or modify
--   it under the terms of the GNU General Public License as published by
--   the Free Software Foundation; either version 2 of the License, or
--   (at your option) any later version.
--
--   This program is distributed in the hope that it will be useful,
--   but WITHOUT ANY WARRANTY; without even the implied warranty of
--   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
--   GNU General Public License for more details.
--
--   You should have received a copy of the GNU General Public License
--   along with this program; if not, write to the
--   Free Software Foundation, Inc.,
--   51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.

-- This needs the GUI's OpenGL context, so it runs with a window (xvfb-run in CI).
-- Soft -> OpenGL, a blue rectangle drawn by the OpenGL GPU, OpenGL -> soft, a green one drawn by
-- the soft GPU. Both have to be in VRAM at the end, so VRAM crossed both switches.

local frames = 0
local function fail(c, msg) print(msg) PCSX.quit(c) end
local function later(f)
    PCSX.pauseEmulator()
    local t = luv.new_timer()
    t:start(1, 0, function() t:close() f() end)
end
-- A timer can still fire from the update() that vsync runs inside Execute(), where the switch is
-- only queued. The emulator is paused, so nothing runs before the main loop applies it.
local function switched(cond, k, tries)
    tries = tries or 0
    if cond() then return k() end
    if tries == 100 then return fail(5, 'backend did not switch') end
    local t = luv.new_timer()
    t:start(1, 0, function() t:close() switched(cond, k, tries + 1) end)
end
local function plant(words)
    local code = { 'lui $t0, 0x1f80' }
    for _, w in ipairs(words) do
        code[#code + 1] = string.format('lui $t1, 0x%x', bit.rshift(w, 16))
        code[#code + 1] = string.format('ori $t1, $t1, 0x%x', bit.band(w, 0xffff))
        code[#code + 1] = 'sw $t1, 0x1810($t0)'
    end
    code[#code + 1] = 'beq $zero, $zero, -1'
    code[#code + 1] = 'nop'
    PCSX.Assembler.New():parse(table.concat(code, '\n')):compileToMemory(PCSX.getMemPtr(), 0x80100000, 0x80000000)
    PCSX.invalidateCache()
    later(function() PCSX.getRegisters().pc = 0x80100000 PCSX.resumeEmulator() end)
end
local function pixel(x, y)
    local v = tostring(PCSX.GPU.getVRAM())
    local o = (y * 1024 + x) * 2 + 1
    return v:byte(o) + v:byte(o + 1) * 256
end
local function swap(want)
    local a, b = tostring(PCSX.createSaveState()), tostring(PCSX.createSaveState())
    if a ~= b then return fail(4, 'two saves in a row differ') end
    PCSX.settings.emulator.HardwareRenderer = want
    if not PCSX.applyBackendSettings() then return fail(5, 'gpu switch refused') end
    switched(function() return PCSX.GPU.isOpenGL() == want end, function()
        if tostring(PCSX.createSaveState()) ~= a then return fail(6, 'state changed across the switch') end
        PCSX.resumeEmulator()
    end)
end
local env = { 0xe1000400, 0xe3000000, 0xe407ffff, 0xe5000000, 0xe6000000 }
LiveSwapListener = PCSX.Events.createEventListener('GPU::Vsync', function()
    frames = frames + 1
    if frames == 30 then
        later(function() swap(true) end)
    elseif frames == 32 then
        env[6], env[7], env[8] = 0x60ff0000, 0x012c0064, 0x00100010
        plant(env)
    elseif frames == 34 then
        if pixel(104, 304) ~= 0x7c00 then return fail(7, 'OpenGL GPU did not draw') end
        later(function() swap(false) end)
    elseif frames == 36 then
        plant({ 0x6000ff00, 0x012c00c8, 0x00100010 })
    elseif frames == 38 then
        if pixel(104, 304) ~= 0x7c00 then return fail(8, 'VRAM lost across OpenGL -> soft') end
        if pixel(204, 304) ~= 0x03e0 then return fail(9, 'soft GPU did not draw after the switch') end
        PCSX.quit(0)
    end
end)
