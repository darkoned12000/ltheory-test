-- Pure Holo camera/layout math. No UI or renderer dependencies.

local HoloLayout = {}

local function clamp (value, low, high)
  return math.max(low, math.min(high, value))
end

function HoloLayout.project (cam, x, y, z, vx, vy, vsx, vsy)
  z = z or 0
  local zoom = cam.zoom or 1
  local dx = (x - (cam.x or 0)) * zoom
  local dy = (y - (cam.y or 0)) * zoom
  local dz = z * zoom

  local cy, sy = math.cos(cam.yaw or 0), math.sin(cam.yaw or 0)
  local rx = dx * cy - dy * sy
  local ry = dx * sy + dy * cy

  local cp, sp = math.cos(cam.pitch or 0), math.sin(cam.pitch or 0)
  local py = ry * cp - dz * sp
  local pz = ry * sp + dz * cp

  local focal = cam.fovDist or 900
  local depth = focal + pz
  if depth < 40 then return nil end
  local scale = focal / depth
  return vx + vsx * 0.5 + rx * scale,
         vy + vsy * 0.5 + py * scale,
         scale, depth
end

local function finite (value)
  return value == value and math.abs(value) < math.huge
end

function HoloLayout.unproject (cam, mx, my, vx, vy, vsx, vsy)
  if not finite(mx) or not finite(my) or not finite(vx) or not finite(vy)
    or not finite(vsx) or not finite(vsy) or not finite(cam.pitch or 0)
    or not finite(cam.yaw or 0) or not finite(cam.fovDist or 900)
    or not finite(cam.zoom or 1) then return nil end

  local nx = mx - (vx + vsx * 0.5)
  local ny = my - (vy + vsy * 0.5)
  local cp, sp = math.cos(cam.pitch or 0), math.sin(cam.pitch or 0)
  local focal = cam.fovDist or 900
  local denom = cp * focal - ny * sp
  -- Near the horizon the z=0 ray is almost parallel to the graph plane;
  -- inversion is mathematically valid but produces world-space camera jumps.
  local horizonEpsilon = math.max(1e-4, math.abs(focal) * 0.01)
  if not finite(denom) or math.abs(denom) < horizonEpsilon then return nil end

  local ry = ny * focal / denom
  local depth = focal + ry * sp
  if not finite(depth) or depth < 40 then return nil end
  local scale = focal / depth
  local rx = nx / scale
  local cy, sy = math.cos(-(cam.yaw or 0)), math.sin(-(cam.yaw or 0))
  local dx = rx * cy - ry * sy
  local dy = rx * sy + ry * cy
  local zoom = cam.zoom or 1
  local wx, wy = (cam.x or 0) + dx / zoom, (cam.y or 0) + dy / zoom
  if not finite(wx) or not finite(wy) then return nil end
  return wx, wy
end

function HoloLayout.pan (cam, fromX, fromY, toX, toY, vx, vy, vsx, vsy)
  local ax, ay = HoloLayout.unproject(cam, fromX, fromY, vx, vy, vsx, vsy)
  local bx, by = HoloLayout.unproject(cam, toX, toY, vx, vy, vsx, vsy)
  if not ax or not bx then return false end
  cam.x = (cam.x or 0) - (bx - ax)
  cam.y = (cam.y or 0) - (by - ay)
  return true
end

function HoloLayout.zoomAt (cam, mx, my, factor, vx, vy, vsx, vsy)
  if not finite(factor) or factor <= 0 then return false end
  local wx, wy = HoloLayout.unproject(cam, mx, my, vx, vy, vsx, vsy)
  if not wx then return false end
  cam.zoom = clamp((cam.zoom or 1) * factor, 0.25, 4.5)
  local nx, ny = HoloLayout.unproject(cam, mx, my, vx, vy, vsx, vsy)
  if not nx then return false end
  cam.x = (cam.x or 0) + (wx - nx)
  cam.y = (cam.y or 0) + (wy - ny)
  return true
end

function HoloLayout.projectRadius (cam, radius, scale)
  return math.max(1.0, (radius or 1) * (cam.zoom or 1) * (scale or 1))
end

function HoloLayout.radial (children)
  local n = #children
  if n == 0 then return end
  local perRing, baseRadius, ringGap = 12, 170, 105
  for i = 1, n do
    local ring = math.floor((i - 1) / perRing)
    local slot = (i - 1) % perRing
    local count = math.min(perRing, n - ring * perRing)
    local angle = -math.pi * 0.5 + math.pi * 2 * slot / count
    local radius = baseRadius + ring * ringGap
    children[i].tx = math.cos(angle) * radius
    children[i].ty = math.sin(angle) * radius
    children[i].tz = 0
  end
end

function HoloLayout.cardinal (children)
  local n = #children
  local angles = { -math.pi * 0.5, 0, math.pi * 0.5, math.pi }
  for i = 1, n do
    local angle
    if n == 2 then
      angle = i == 1 and math.pi or 0
    else
      local layer = math.floor((i - 1) / 4)
      angle = angles[((i - 1) % 4) + 1] + layer * 0.35
    end
    local radius = 190 + math.floor((i - 1) / 4) * 90
    children[i].tx = math.cos(angle) * radius
    children[i].ty = math.sin(angle) * radius
    children[i].tz = 0
  end
end

function HoloLayout.rectilinear (children)
  local n = #children
  if n == 0 then return end
  local cols = math.max(2, math.ceil(math.sqrt(n)))
  local rows = math.ceil(n / cols)
  for i = 1, n do
    local col = (i - 1) % cols
    local row = math.floor((i - 1) / cols)
    children[i].tx = (col - (cols - 1) * 0.5) * 150
    children[i].ty = (row - (rows - 1) * 0.5) * 85
    children[i].tz = 0
  end
end

function HoloLayout.spiral (children)
  local golden = 2.399963229728653
  for i = 1, #children do
    local radius = 48 * math.sqrt(i)
    local angle = i * golden
    children[i].tx = math.cos(angle) * radius
    children[i].ty = math.sin(angle) * radius
    children[i].tz = math.sin(i * 0.5) * 14
  end
end

local function planeOf (child)
  return child.wx or child.x or 0, child.wz or child.y or 0, child.wy or child.z or 0
end

--[[ The scale for a SPATIAL layout that does not collapse the map onto the hub.

  The original rule divided every position by the SINGLE farthest node. In the
  live sector one far gate ghost sits a full sector radius out (GraphProvider
  places it there on purpose), so every station within a few thousand units
  landed within a few layout units of the hub -- the pile in the screenshots.
  The demo never showed it because its mock coordinates all live in one band.

  So a robust mode (opted into by the live view) uses:

    * the context's OWN extent when the caller knows it (a sector's radius, a
      region's reach) instead of the data's extent;
    * a trimmed percentile otherwise, so one outlier cannot set the scale;
    * a logarithmic tail: inside `soft` the map is proportional (near bodies
      keep their real spacing), beyond it distance compresses smoothly up to
      the rim. Far things stay far without crushing near things.

  `heightK` keeps the world Y (height) proportional to the compressed plane, so
  the 3D tilt still reads. ]]
function HoloLayout.spatialConfig (children, opts)
  opts = opts or {}
  local radius = opts.radius or 320
  local ds, hasSpatial, maxD = {}, false, 1
  for i = 1, #children do
    local wx, wz = planeOf(children[i])
    if children[i].wx or children[i].wz then hasSpatial = true end
    local distance = math.sqrt(wx * wx + wz * wz)
    ds[#ds + 1] = distance
    if distance > maxD then maxD = distance end
  end
  if not hasSpatial then return nil end
  table.sort(ds)
  local function percentile (p)
    return ds[math.max(1, math.min(#ds, math.ceil(#ds * p)))] or 0
  end
  local extent = opts.extent
  if not extent or extent <= 0 then
    extent = math.max(1, percentile(0.5), percentile(0.9) * 1.25)
    -- A compact cloud should fill the disc rather than be blown up by a made
    -- up extent: only trim when the farthest point really is an outlier.
    if maxD <= extent * 1.5 then extent = math.max(1, maxD) end
  end
  local soft = opts.soft or math.max(1, extent * (opts.softFrac or 0.02))
  local k = radius / math.log(1 + extent / soft)
  return {
    extent = extent, soft = soft, k = k, radius = radius,
    heightK = radius / extent * 0.35,
  }
end

function HoloLayout.spatialPoint (cfg, dx, dz, dy)
  local distance = math.sqrt(dx * dx + dz * dz)
  local r = cfg.k * math.log(1 + distance / cfg.soft)
  if r > cfg.radius then r = cfg.radius end
  local s = distance > 1e-6 and r / distance or 0
  return dx * s, dz * s, (dy or 0) * cfg.heightK
end

function HoloLayout.spatial (children, opts)
  if opts and opts.robust then
    local cfg = HoloLayout.spatialConfig(children, opts)
    if not cfg then return HoloLayout.radial(children) end
    for i = 1, #children do
      local child = children[i]
      local wx, wz, wy = planeOf(child)
      child.tx, child.ty, child.tz = HoloLayout.spatialPoint(cfg, wx, wz, wy)
    end
    return cfg
  end
  local maxRadius, hasSpatial = 1, false
  for i = 1, #children do
    local child = children[i]
    if child.wx or child.wz then
      hasSpatial = true
      local distance = math.sqrt((child.wx or 0)^2 + (child.wz or 0)^2)
      if distance > maxRadius then maxRadius = distance end
    end
  end
  if not hasSpatial then return HoloLayout.radial(children) end
  local norm = 320 / maxRadius
  for i = 1, #children do
    local child = children[i]
    child.tx = (child.wx or child.x or 0) * norm
    child.ty = (child.wz or child.y or 0) * norm
    child.tz = (child.wy or child.z or 0) * norm * 0.35
  end
end

function HoloLayout.apply (mode, children, opts)
  if mode == 'spatial' then return HoloLayout.spatial(children, opts)
  elseif mode == 'cardinal' then HoloLayout.cardinal(children)
  elseif mode == 'rectilinear' then HoloLayout.rectilinear(children)
  elseif mode == 'spiral' then HoloLayout.spiral(children)
  else HoloLayout.radial(children) end
end

--[[ Push overlapping graph nodes apart in layout space.

  Two rings drawn on top of each other are ONE ring. This is a small
  position-based relaxation: every pair closer than the sum of their visual
  radii plus a gap is pushed apart, while a spring pulls each node back toward
  its layout anchor so a place never drifts off its true bearing. The hub (the
  context centre) is an obstacle, not a participant: a node sitting exactly on
  it is pushed out instead of swallowing it.

  Deterministic by array order -- the live view sorts its nodes by id first. ]]
function HoloLayout.separate (children, opts)
  opts = opts or {}
  local n = #children
  if n == 0 then return end
  local gap = opts.gap or 70
  local iterations = opts.iterations or 24
  local anchor = opts.anchor or 0.02
  local hubRadius = opts.hubRadius or 0
  local radiusScale = opts.radiusScale or 1
  local ox, oy = {}, {}
  for i = 1, n do ox[i], oy[i] = children[i].tx or 0, children[i].ty or 0 end
  local function sepRadius (child)
    return math.max(4, (child.sepRadius or child.radius or 12) * radiusScale)
  end
  local function sepMobility (child)
    return math.max(0, child.sepMobility or 1)
  end
  for _ = 1, iterations do
    if hubRadius > 0 then
      for i = 1, n do
        local c = children[i]
        local x, y = c.tx or 0, c.ty or 0
        local d = math.sqrt(x * x + y * y)
        local minD = hubRadius + sepRadius(c) + gap * 0.5
        if d < minD then
          if d < 1e-3 then x, y, d = minD, 0, minD end
          local push = minD - d
          c.tx = x + x / d * push
          c.ty = y + y / d * push
        end
      end
    end
    for i = 1, n - 1 do
      local a = children[i]
      local ax, ay, ar = a.tx or 0, a.ty or 0, sepRadius(a)
      for j = i + 1, n do
        local b = children[j]
        local bx, by, br = b.tx or 0, b.ty or 0, sepRadius(b)
        local dx, dy = bx - ax, by - ay
        local minD = ar + br + gap
        local d2 = dx * dx + dy * dy
        if d2 < minD * minD then
          local d = math.sqrt(d2)
          if d < 1e-4 then
            local angle = (i * 2.399963229728653 + j * 0.618033988749895)
              % (math.pi * 2)
            dx, dy, d = math.cos(angle), math.sin(angle), 1
          end
          local push = (minD - d) * 0.5
          local ux, uy = dx / d, dy / d
          local ma, mb = sepMobility(a), sepMobility(b)
          local total = ma + mb
          if total <= 1e-6 then total, ma, mb = 2, 1, 1 end
          a.tx, a.ty = ax - ux * push * 2 * ma / total, ay - uy * push * 2 * ma / total
          b.tx, b.ty = bx + ux * push * 2 * mb / total, by + uy * push * 2 * mb / total
          ax, ay = a.tx, a.ty
        end
      end
    end
    for i = 1, n do
      local c = children[i]
      c.tx = (c.tx or 0) + (ox[i] - (c.tx or 0)) * anchor
      c.ty = (c.ty or 0) + (oy[i] - (c.ty or 0)) * anchor
    end
  end
  -- One final (weak) pull back toward the anchors, instead of pulling on every
  -- iteration: a deep pile must be allowed to expand fully before it settles.
  local settle = opts.settle or 0.05
  for i = 1, n do
    local c = children[i]
    c.tx = (c.tx or 0) + (ox[i] - (c.tx or 0)) * settle
    c.ty = (c.ty or 0) + (oy[i] - (c.ty or 0)) * settle
  end
end

function HoloLayout.previewOffsets (spec, budget)
  budget = math.min(budget or 16, 32)
  local points = spec.points or {}
  local count = math.min(#points, budget)
  local out = {}
  if spec.layout == 'spatial' then
    local maxRadius = 1
    for i = 1, count do
      local point = points[i]
      local distance = math.sqrt((point.x or 0)^2 + (point.z or 0)^2)
      if distance > maxRadius then maxRadius = distance end
    end
    for i = 1, count do
      local point = points[i]
      out[i] = {
        id = point.id,
        dx = (point.x or 0) / maxRadius * 38,
        dy = (point.z or 0) / maxRadius * 38,
        dz = (point.y or 0) / maxRadius * 12,
      }
    end
  else
    local radius = spec.radius or 26
    for i = 1, count do
      local angle = -math.pi * 0.5 + math.pi * 2 * (i - 1) / count
      out[i] = {
        id = points[i] and points[i].id or tostring(i),
        dx = math.cos(angle) * radius,
        dy = math.sin(angle) * radius,
        dz = 0,
      }
    end
  end
  return out
end

return HoloLayout
