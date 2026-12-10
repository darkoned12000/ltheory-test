#!/usr/bin/env luajit
-- Canvas cursor policy: showCursor is the single authority for pointer drawing.
-- Fullscreen map widgets need the pointer even when no child owns UI focus.

local src = debug.getinfo(1, 'S').source:match('^@(.+)$') or '.'
if src:sub(1, 1) ~= '/' then src = (io.popen('pwd'):read('*l') or '.') .. '/' .. src end
local root = src:gsub('/tools/validate_canvas_cursor%.lua$', '')
if root == src then root = '.' end
package.path = root .. '/script/?.lua;' .. package.path

local lines, points = 0, 0
package.loaded['UI.Bindings'] = {}
package.loaded['UI.Container'] = { __index = {} }
package.loaded['UI.State'] = {}
package.loaded['UI.DrawEx'] = {
  Line = function () lines = lines + 1 end,
  Point = function () points = points + 1 end,
}
_G.Color = function (r, g, b, a) return { r = r, g = g, b = b, a = a } end

local failures, checks = 0, 0
local function check (name, ok, detail)
  checks = checks + 1
  if ok then print('ok   - ' .. name .. (detail and ('  -- ' .. tostring(detail)) or ''))
  else failures = failures + 1; print('FAIL - ' .. name .. (detail and ('  -- ' .. tostring(detail)) or '')) end
end

local loaded, Canvas = pcall(require, 'UI.Canvas')
check('Canvas module loads', loaded, Canvas)
if not loaded then os.exit(1) end

local canvas = setmetatable({ showCursor = true }, { __index = Canvas })
canvas:drawCursor({ mousePosX = 100, mousePosY = 120 })
check('showCursor draws the pointer without widget focus',
  lines == 14 and points == 1,
  tostring(lines) .. ' lines, ' .. tostring(points) .. ' points')

lines, points = 0, 0
canvas.showCursor = false
canvas:drawCursor({ mousePosX = 100, mousePosY = 120 })
check('hidden cursor draws nothing', lines == 0 and points == 0)

if failures == 0 then
  print(string.format('canvas cursor: %d checks passed', checks))
  os.exit(0)
end
print(string.format('canvas cursor: %d/%d checks failed', failures, checks))
os.exit(1)
