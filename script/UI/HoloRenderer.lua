local DrawEx = require('UI.DrawEx')
local HoloLayout = require('UI.HoloLayout')

local Renderer = {}

local WidgetShader_Ring = 3
local WidgetShader_FieldPoint = 4
local BlendMode_Additive = 0

local CYAN = { r = 0.22, g = 0.68, b = 1.00, a = 0.95 }
local HUB = { r = 0.55, g = 0.85, b = 1.00, a = 1.00 }
local PARENT = { r = 0.35, g = 0.55, b = 0.80, a = 0.65 }
local CRIMSON = { r = 1.00, g = 0.18, b = 0.32, a = 1.00 }
local PREVIEW = { r = 0.30, g = 0.72, b = 1.00, a = 0.42 }
local EDGE = { r = 0.18, g = 0.52, b = 0.88, a = 0.62 }
local WARP = { r = 0.45, g = 0.80, b = 1.00, a = 0.62 }
local LANE = { r = 0.98, g = 0.76, b = 0.30, a = 0.72 }
local TRADE = { r = 0.35, g = 0.85, b = 0.62, a = 0.58 }
local FIELD = { r = 0.20, g = 0.55, b = 1.00, a = 0.28 }
local FIELD_CLUSTER = { r = 0.28, g = 0.68, b = 1.00, a = 0.45 }
local FIELD_OPACITY, FIELD_CLUSTER_OPACITY = 0.20, 0.45
local PLANET_CORE = { r = 0.70, g = 0.92, b = 1.00, a = 0.95 }
local PLANET_ORBIT = { r = 0.35, g = 0.60, b = 0.85, a = 0.35 }
local PLANET_MOON = { r = 0.75, g = 0.90, b = 1.00, a = 0.80 }
local ROUTE = { r = 0.35, g = 0.95, b = 0.55, a = 0.85 }
local GRID = { r = 0.12, g = 0.30, b = 0.55, a = 0.16 }
local STAR = { r = 0.55, g = 0.75, b = 1.00, a = 1.00 }
local TOOLTIP_BORDER = { r = 1.00, g = 0.25, b = 0.35, a = 0.85 }
local EDIT_BORDER = { r = 0.30, g = 0.75, b = 1.00, a = 0.95 }
local MAX_ACTIVE_BEAMS = 8

-- Label widths come from the real font when it is available (the renderer test
-- stubs Cache to shaders only), cached per text+size: the label box must hug
-- the words, or a left/right fallback reads as detached from its node.
local textWidths = {}
local textWidthCount = 0
local TEXT_WIDTH_CACHE_MAX = 512
local function measureText (text, size)
  local key = size .. '|' .. text
  local cached = textWidths[key]
  if cached then return cached end
  local w
  local font = Cache.Font and Cache.Font('Share', size)
  if font then
    local ok, bound = pcall(font.getSize, font, text)
    if ok and bound and bound.z then w = bound.z end
  end
  w = w or (#text * size * 0.55)
  -- Labels are dynamic (counts, ETA, names); an unbounded cache would grow
  -- for the whole session. Clearing wholesale is cheap and good enough.
  if textWidthCount >= TEXT_WIDTH_CACHE_MAX then
    textWidths, textWidthCount = {}, 0
  end
  textWidths[key] = w
  textWidthCount = textWidthCount + 1
  return w
end

local function fontSize (size, scale)
  return math.max(8, math.floor(size * (scale or 1) + 0.5))
end

local function ring (x, y, r, color, pad)
  if not x or not y or not r then return end
  pad = pad or 6
  local sx = math.max(2.0, r * 2 + pad * 2)
  local sy = sx
  local a = color.a * DrawEx.GetAlpha()
  Draw.WidgetRect(
    WidgetShader_Ring, BlendMode_Additive,
    x - sx * 0.5, y - sy * 0.5, sx, sy,
    color.r, color.g, color.b, a,
    r, sx, sy, 0,
    0, 0, 0, 0)
end

local function fieldDot (x, y, color)
  if not x or not y then return end
  local size = 4.5
  local a = color.a * DrawEx.GetAlpha()
  Draw.WidgetRect(WidgetShader_FieldPoint, BlendMode_Additive,
    x - size * 0.5, y - size * 0.5, size, size,
    color.r, color.g, color.b, a,
    0, 0, 0, 0, 0, 0, 0, 0)
end

-- A soft filled disc from the same batched point shader, at an arbitrary size.
local function softDot (x, y, size, color)
  if not x or not y then return end
  local a = color.a * DrawEx.GetAlpha()
  Draw.WidgetRect(WidgetShader_FieldPoint, BlendMode_Additive,
    x - size * 0.5, y - size * 0.5, size, size,
    color.r, color.g, color.b, a,
    0, 0, 0, 0, 0, 0, 0, 0)
end

-- Ships are free-roaming movers, not places: a diamond reads as an object in
-- transit against the round place rings.
local function diamond (x, y, r, color)
  if not x or not y then return end
  DrawEx.Line(x, y - r, x + r, y, color)
  DrawEx.Line(x + r, y, x, y + r, color)
  DrawEx.Line(x, y + r, x - r, y, color)
  DrawEx.Line(x - r, y, x, y - r, color)
end

local function clipSegment (ax, ay, bx, by, minX, minY, maxX, maxY)
  local dx, dy = bx - ax, by - ay
  local t0, t1 = 0.0, 1.0
  local function edge (p, q)
    if math.abs(p) < 1e-9 then return q >= 0 end
    local r = q / p
    if p < 0 then
      if r > t1 then return false end
      if r > t0 then t0 = r end
    else
      if r < t0 then return false end
      if r < t1 then t1 = r end
    end
    return true
  end
  if not edge(-dx, ax - minX) then return nil end
  if not edge( dx, maxX - ax) then return nil end
  if not edge(-dy, ay - minY) then return nil end
  if not edge( dy, maxY - ay) then return nil end
  return ax + dx * t0, ay + dy * t0, ax + dx * t1, ay + dy * t1
end

local function activeNode (shader, time, x, y, r, color, state, drillable)
  if not x or not y then return end
  if not shader then ring(x, y, r, state > 0.5 and CRIMSON or color); return end
  local pad = r * 2.4 + 12
  BlendMode.PushAdditive()
  shader:start()
    Shader.SetInt('mode', 0)
    Shader.SetFloat('time', time)
    Shader.SetFloat('state', state)
    Shader.SetFloat('drillable', drillable and 1 or 0)
    Shader.SetFloat('radius', r)
    Shader.SetFloat4('colPrimary', color.r, color.g, color.b,
      color.a * DrawEx.GetAlpha())
    Shader.SetFloat4('colAccent', CRIMSON.r, CRIMSON.g, CRIMSON.b, CRIMSON.a)
    Shader.SetFloat2('quadSize', pad * 2, pad * 2)
    Shader.SetFloat('thickness', math.max(1.3, r * 0.11))
    Draw.Rect(x - pad, y - pad, pad * 2, pad * 2)
  shader:stop()
  BlendMode.Pop()
end

local function activeBeam (shader, time, ax, ay, bx, by, color, state, thick)
  if not shader or not ax or not bx then return false end
  local pad = 18
  local x0, y0 = math.min(ax, bx) - pad, math.min(ay, by) - pad
  local w = math.max(1, math.max(ax, bx) + pad - x0)
  local h = math.max(1, math.max(ay, by) + pad - y0)
  BlendMode.PushAdditive()
  shader:start()
    Shader.SetInt('mode', 1)
    Shader.SetFloat('time', time)
    Shader.SetFloat('state', state)
    Shader.SetFloat4('colPrimary', color.r, color.g, color.b,
      color.a * DrawEx.GetAlpha())
    Shader.SetFloat4('colAccent', CRIMSON.r, CRIMSON.g, CRIMSON.b, CRIMSON.a)
    Shader.SetFloat2('quadSize', w, h)
    Shader.SetFloat2('segA', ax - x0, ay - y0)
    Shader.SetFloat2('segB', bx - x0, by - y0)
    Shader.SetFloat('thickness', thick or 1.4)
    Draw.Rect(x0, y0, w, h)
  shader:stop()
  BlendMode.Pop()
  return true
end

local function contextName (ctx, fallback)
  return ctx and (ctx.label or ctx.name) or fallback or 'Context'
end

local function visible (vis, vx, vy, vsx, vsy, margin)
  return vis and vis._sx and vis._sy
    and vis._sx >= vx - margin and vis._sx <= vx + vsx + margin
    and vis._sy >= vy - margin and vis._sy <= vy + vsy + margin
end

-- Labels are a scarce resource: at sector scale a dozen names overlap into an
-- unreadable smear. Metrics are computed first, then labels are placed in
-- priority order only where they do not collide.
local function labelMetrics (vis, hot, zoom, fontScale, showLabels, live)
  if not vis or not vis._sx or showLabels == false then return nil end
  local data = vis.data or {}
  local alpha = math.max(0, math.min(1, (zoom - 0.35) * 2.2))
  if hot then alpha = 1 end
  if alpha <= 0.05 then return nil end
  local text = tostring(data.getLabel and data:getLabel() or data.label or vis.id or 'Object')
  -- A live sector can contain many escorts and traders. At overview zoom their
  -- names turn the constellation into a label cloud; places, the player, and
  -- anything hot stay labeled, and NPC ship names return as the user zooms in.
  if live and (vis.isShip or data.cat == 'ship') and not hot and not vis.isPlayer
    and text ~= 'YOU' and zoom < 1.25 then return nil end
  if live and data.cat == 'sector' and not hot and not data.current and zoom < 1.25 then return nil end
  local r = vis._sr or 12
  local sub
  if data.sublabel or data.getValue then
    sub = tostring(data.getValue and data:getValue() or data.sublabel or '')
  elseif vis.moons and vis.moons > 0 then
    sub = vis.moons == 1 and '1 moon' or (vis.moons .. ' moons')
  end
  local w = math.max(30, measureText(text, fontSize(14, fontScale)) + 14)
  if sub then w = math.max(w, measureText(sub, fontSize(12, fontScale)) + 14) end
  return { vis = vis, hot = hot, alpha = alpha, text = text, sub = sub,
    isShip = vis.isShip or data.cat == 'ship',
    fontScale = fontScale, x = vis._sx - w * 0.5, y = vis._sy + r + 5,
    w = w, h = sub and 34 or 18 }
end

local function drawLabel (m)
  local cr, cg, cb = 0.85, 0.94, 1.0
  if m.hot then cr, cg, cb = 1.0, 0.55, 0.62 end
  DrawEx.TextAlpha('Share', m.text, fontSize(14, m.fontScale), m.x, m.y, m.w, 18,
    cr, cg, cb, m.alpha * 0.95, 0.5, 0)
  if m.sub then
    DrawEx.TextAlpha('Share', m.sub, fontSize(12, m.fontScale), m.x, m.y + 16, m.w, 16,
      0.55, 0.85, 1.0, m.alpha * 0.75, 0.5, 0)
  end
end

local function labelPriority (vis, hot)
  if hot then return 1000 end
  local data = vis.data or {}
  if vis.isPlayer then return 900 end
  if data.cat == 'sector' then return 800 + (data.current and 40 or 0) end
  if data.cat == 'station' or data.cat == 'jumpgate' or data.cat == 'gate' then return 700 end
  if data.major then return 600 end
  if data.cat == 'ship' then return 400 end
  return 300
end

function Renderer.Create (opts)
  opts = opts or {}
  return setmetatable({
    shader = Cache.Shader('ui', 'ui/holonode'),
    showGrid = opts.showGrid ~= false,
    showStars = opts.showStars ~= false,
    fontScale = opts.fontScale or 1,
    showLabels = opts.showLabels ~= false,
    showNodeRings = opts.showNodeRings ~= false,
    previewOrbitSpeed = opts.previewOrbitSpeed or (math.pi * 2 / 45),
  }, { __index = Renderer })
end

function Renderer:draw (graph, focus, active)
  local vx, vy, vsx, vsy = graph:getRectGlobal()
  local time = Engine.GetTime()
  local fontScale = self.fontScale or 1
  local accent = graph.accent or CYAN
  ClipRect.PushCombined(vx, vy, vsx, vsy)

  local bgAlpha = graph.backgroundAlpha or 1
  DrawEx.Panel(vx, vy, vsx, vsy,
    { r = 0.01, g = 0.02, b = 0.05, a = bgAlpha }, bgAlpha)

  if self.showStars then
    for i = 1, 72 do
      local a = i * 2.399963229728653
      local radius = 40 + (i * 97) % math.max(1, math.floor(math.min(vsx, vsy) * 0.48))
      local x = vx + vsx * 0.5 + math.cos(a) * radius
      local y = vy + vsy * 0.5 + math.sin(a) * radius * 0.72
      local alpha = 0.10 + (i % 5) * 0.025
      STAR.a = alpha
      ring(x, y, 0.7 + (i % 3) * 0.25, STAR, 2)
    end
  end

  if self.showGrid then
    -- The grid is a spatial reference, so its spacing comes from the
    -- constellation's own extent, not a fixed 160/320/480. A huge sector and
    -- a ship hull both get three readable rings.
    local extent = 0
    for i = 1, #graph.activeNodes do
      local n = graph.activeNodes[i]
      local d = math.sqrt((n.x or 0) ^ 2 + (n.y or 0) ^ 2)
      if d > extent then extent = d end
    end
    if graph.hubVis and graph.hubVis.x then
      extent = math.max(extent, math.sqrt(graph.hubVis.x ^ 2 + graph.hubVis.y ^ 2))
    end
    local gridBase = extent > 1 and extent / 2.4 or 160
    for _, gridRadius in ipairs({ gridBase, gridBase * 2, gridBase * 3 }) do
      local px, py
      for s = 0, 48 do
        local a = s / 48 * math.pi * 2
        local gx, gy = HoloLayout.project(graph.cam, math.cos(a) * gridRadius,
          math.sin(a) * gridRadius, 0, vx, vy, vsx, vsy)
        if gx and px then
          local cx1, cy1, cx2, cy2 = clipSegment(px, py, gx, gy,
            vx, vy, vx + vsx, vy + vsy)
          if cx1 then DrawEx.Line(cx1, cy1, cx2, cy2, GRID) end
        end
        px, py = gx, gy
      end
    end
  end

  if graph.route then
    DrawEx.Dash(graph.route.ax, graph.route.ay, graph.route.bx, graph.route.by,
      ROUTE, 2, 8, time * 0.5)
    if graph.route.eta then
      DrawEx.TextAlpha('Exo2Bold', string.format('ETA %.0f s', graph.route.eta), 12,
        (graph.route.ax + graph.route.bx) * 0.5 - 50,
        (graph.route.ay + graph.route.by) * 0.5 - 20, 100, 16,
        0.45, 0.95, 0.62, 0.95, 0.5, 0)
    end
  end

  if graph.fieldState then
    FIELD.a = FIELD_OPACITY * (graph.fieldState.pointAlpha or 1)
    FIELD_CLUSTER.a = FIELD_CLUSTER_OPACITY * (graph.fieldState.clusterAlpha or 1)
    local clusterLabels = 0
    for i = 1, #graph.fieldState.clusters do
      local cluster = graph.fieldState.clusters[i]
      if visible(cluster, vx, vy, vsx, vsy, 40) then
        ring(cluster._sx, cluster._sy, cluster._sr or 8, FIELD_CLUSTER, 3)
        if clusterLabels < 32 then
          local text = cluster.data and cluster.data.sublabel
            or string.format('%d objects', cluster.count or 0)
          DrawEx.TextAlpha('Share', text, fontSize(11, fontScale),
            cluster._sx - 70, cluster._sy + (cluster._sr or 8) + 4, 140, 14,
            0.48, 0.76, 0.96, FIELD_CLUSTER.a * 0.85, 0.5, 0)
          clusterLabels = clusterLabels + 1
        end
      end
    end
    for i = 1, #graph.fieldState.points do
      local point = graph.fieldState.points[i]
      if visible(point, vx, vy, vsx, vsy, 20) then
        local hot = graph.hoveredId == point.id or graph.selectedId == point.id
        local radius = math.max(0.8, (point._sr or 1.2) * 0.75)
        if hot then
          activeNode(self.shader, time, point._sx, point._sy, radius, CYAN, 1, false)
        else
          fieldDot(point._sx, point._sy, FIELD)
        end
      end
    end
  end

  local byId = {}
  for i = 1, #graph.activeNodes do byId[graph.activeNodes[i].id] = graph.activeNodes[i] end
  if graph.fieldState then
    for i = 1, #graph.fieldState.clusters do byId[graph.fieldState.clusters[i].id] = graph.fieldState.clusters[i] end
    for i = 1, #graph.fieldState.points do byId[graph.fieldState.points[i].id] = graph.fieldState.points[i] end
  end
  local hub = graph.hubVis
  if hub then byId.__hub = hub end
  local activeBeams = 0

  local function beam (ax, ay, bx, by, hot, kind, tint)
    if not ax or not bx then return end
    local cx1, cy1, cx2, cy2 = clipSegment(ax, ay, bx, by,
      vx, vy, vx + vsx, vy + vsy)
    if not cx1 then return end
    local color = EDGE
    if kind == 'warp' then color = WARP
    elseif kind == 'lane' then color = LANE
    elseif kind == 'trade' then color = TRADE end
    if tint then color = tint end
    if hot and activeBeams < MAX_ACTIVE_BEAMS
      and activeBeam(self.shader, time, cx1, cy1, cx2, cy2, color, 1, 2.0) then
      activeBeams = activeBeams + 1
      return
    end
    if kind == 'warp' or kind == 'lane' or kind == 'trade' then
      DrawEx.Dash(cx1, cy1, cx2, cy2, color, kind == 'lane' and 1 or 1.4,
        kind == 'lane' and 4 or 7, time * 0.5)
    else
      DrawEx.Line(cx1, cy1, cx2, cy2, color)
    end
  end

  if #graph.explicitEdges > 0 then
    for i = 1, #graph.explicitEdges do
      local edge = graph.explicitEdges[i]
      local aId, bId
      if edge.a then aId, bId = edge.a, edge.b
      else aId, bId = edge[1], edge[2] end
      local a, b = byId[aId], byId[bId]
      if a and b and visible(a, vx, vy, vsx, vsy, 80) and visible(b, vx, vy, vsx, vsy, 80) then
        local hot = graph.hoveredId == aId or graph.hoveredId == bId
          or graph.selectedId == aId or graph.selectedId == bId
        beam(a._sx, a._sy, b._sx, b._sy, hot, edge.kind, edge.color)
      end
    end
  elseif hub and hub._sx and graph.allowHubSpokes ~= false then
    for i = 1, #graph.activeNodes do
      local node = graph.activeNodes[i]
      if node.data.major ~= false and not node.isShip
        and visible(node, vx, vy, vsx, vsy, 80) then
        local hot = graph.hoveredId == node.id or graph.selectedId == node.id
        beam(hub._sx, hub._sy, node._sx, node._sy, hot)
      end
    end
  end

  if graph.parentVis and graph.parentVis._sx and hub and hub._sx then
    local hot = graph.hoveredId == '__parent'
    beam(graph.parentVis._sx, graph.parentVis._sy, hub._sx, hub._sy, hot)
  end

  -- Previews are batched rings, never per-point shader starts.
  for i = 1, #graph.activeNodes do
    local node = graph.activeNodes[i]
    if visible(node, vx, vy, vsx, vsy, 120) and node.previews then
      local orbitCos, orbitSin = 1, 0
      if node.previewSource and node.previewSource.orbit then
        local angle = time * (self.previewOrbitSpeed or (math.pi * 2 / 45))
        orbitCos, orbitSin = math.cos(angle), math.sin(angle)
      end
      for j = 1, #node.previews do
        local p = node.previews[j]
        -- Opt-in renderer-only orbit keeps preview IDs and drill origins stable.
        local dx = p.dx * orbitCos - p.dy * orbitSin
        local dy = p.dx * orbitSin + p.dy * orbitCos
        local sx, sy, scale = HoloLayout.project(graph.cam,
          node.x + dx, node.y + dy, node.z + p.dz, vx, vy, vsx, vsy)
        if sx then
          ring(sx, sy, math.max(1.8, 2.6 * scale), PREVIEW, 3)
        end
      end
    end
  end

  local ordered = {}
  for i = 1, #graph.activeNodes do ordered[#ordered + 1] = graph.activeNodes[i] end
  table.sort(ordered, function (a, b)
    -- Ships are the free layer: draw them after the connected places so a
    -- passing escort never hides a station's ring.
    if a.isShip ~= b.isShip then return not a.isShip end
    return (a._depth or 0) > (b._depth or 0)
  end)
  for i = 1, #ordered do
    local node = ordered[i]
    if visible(node, vx, vy, vsx, vsy, 120) then
      local hot = graph.hoveredId == node.id or graph.selectedId == node.id
      local color = node.color or node.data.color or CYAN
      if self.showNodeRings ~= false then
        if hot then
          activeNode(self.shader, time, node._sx, node._sy, node._sr, color, 1,
            node.data.children and #node.data.children > 0)
        elseif node.isShip then
          -- Free-roaming ship: diamond + core, no place ring. The player gets
          -- an extra halo so the gold marker reads at a glance.
          diamond(node._sx, node._sy, math.max(4, node._sr * 0.8), color)
          softDot(node._sx, node._sy, 4, color)
          if node.isPlayer then
            ring(node._sx, node._sy, node._sr * 1.25, color, 2)
          end
        elseif node.isPlanet then
          -- Planet: filled body, orbit ring, and one dot per moon.
          ring(node._sx, node._sy, node._sr, color)
          ring(node._sx, node._sy, node._sr * 1.7, PLANET_ORBIT, 2)
          softDot(node._sx, node._sy, math.max(5, node._sr * 0.9), PLANET_CORE)
          local moons = math.min(node.moons or 0, 6)
          for mi = 1, moons do
            local angle = mi * 2.399963229728653
            ring(node._sx + math.cos(angle) * node._sr * 1.7,
              node._sy + math.sin(angle) * node._sr * 0.95,
              math.max(1.6, node._sr * 0.12), PLANET_MOON, 2)
          end
        elseif node.shape == 'planet' then
          ring(node._sx, node._sy, node._sr, color)
          softDot(node._sx, node._sy, math.max(5, node._sr * 0.9), PLANET_CORE)
        elseif node.shape == 'diamond' then
          diamond(node._sx, node._sy, math.max(4, node._sr * 0.75), color)
          softDot(node._sx, node._sy, 4, color)
        elseif node.shape == 'dot' then
          ring(node._sx, node._sy, math.max(2, node._sr * 0.5), color, 2)
          softDot(node._sx, node._sy, math.max(3, node._sr * 0.5), color)
        else
          ring(node._sx, node._sy, node._sr, color)
          ring(node._sx, node._sy, math.max(1.5, node._sr * 0.28), HUB, 2)
        end
      end
    end
  end

  -- Off-screen majors: the classic map clamps them to the frame; in Holo they
  -- were simply culled. A chevron on the border keeps the constellation
  -- navigable when zoomed into one part of it.
  local offscreen = 0
  for i = 1, #graph.activeNodes do
    local node = graph.activeNodes[i]
    if offscreen < 20 and node._sx and node._sy
      and (node.data.major or node.isShip or node.isPlayer)
      and not visible(node, vx, vy, vsx, vsy, 0) then
      local cx, cy = vx + vsx * 0.5, vy + vsy * 0.5
      local dx, dy = node._sx - cx, node._sy - cy
      local d = math.sqrt(dx * dx + dy * dy)
      if d > 1e-6 then
        local ux, uy = dx / d, dy / d
        local margin = 28
        local hw = math.max(1, vsx * 0.5 - margin)
        local hh = math.max(1, vsy * 0.5 - margin)
        local t = math.min(hw / math.max(1e-6, math.abs(ux)),
          hh / math.max(1e-6, math.abs(uy)))
        local px, py = cx + ux * t, cy + uy * t
        local color = node.color or (node.data and node.data.color) or CYAN
        local size = 7
        local bx, by = px - ux * size, py - uy * size
        DrawEx.Line(bx - uy * size * 0.7, by + ux * size * 0.7, px, py, color)
        DrawEx.Line(bx + uy * size * 0.7, by - ux * size * 0.7, px, py, color)
        offscreen = offscreen + 1
      end
    end
  end

  if graph.parentVis and visible(graph.parentVis, vx, vy, vsx, vsy, 120) then
    local hot = graph.hoveredId == '__parent'
    if hot then activeNode(self.shader, time, graph.parentVis._sx, graph.parentVis._sy,
      graph.parentVis._sr, PARENT, 1, true)
    else ring(graph.parentVis._sx, graph.parentVis._sy, graph.parentVis._sr, PARENT) end
    DrawEx.TextAlpha('Share', '<< ' .. (graph.parentVis.label or contextName(graph.parentVis.data, 'Back')), fontSize(13, fontScale),
      graph.parentVis._sx - 90, graph.parentVis._sy + graph.parentVis._sr + 6,
      180, 18, 0.65, 0.82, 1.0, 0.8, 0.5, 0)
  end

  if hub and visible(hub, vx, vy, vsx, vsy, 120) then
    ring(hub._sx, hub._sy, hub._sr, HUB)
    ring(hub._sx, hub._sy, math.max(2, hub._sr * 0.32), accent, 3)
    DrawEx.TextAlpha('Exo2Bold', tostring(hub.label or contextName(graph.context, 'Context')), fontSize(15, fontScale),
      hub._sx - 120, hub._sy - hub._sr - 24, 240, 20,
      0.85, 0.95, 1.0, 0.95, 0.5, 0)
  end

  local placed = {}
  local function place (x, y, w, h)
    for i = 1, #placed do
      local p = placed[i]
      if x < p.x + p.w + 2 and x + w + 2 > p.x
        and y < p.y + p.h + 2 and y + h + 2 > p.y then return false end
    end
    placed[#placed + 1] = { x = x, y = y, w = w, h = h }
    return true
  end
  -- Reserve the hub/parent captions drawn above so a node label cannot print
  -- through them.
  if hub and hub._sx then place(hub._sx - 120, hub._sy - hub._sr - 24, 240, 20) end
  if graph.parentVis and graph.parentVis._sx then
    place(graph.parentVis._sx - 90, graph.parentVis._sy + graph.parentVis._sr + 6, 180, 18)
  end
  local candidates = {}
  for i = 1, #graph.activeNodes do
    local node = graph.activeNodes[i]
    if visible(node, vx, vy, vsx, vsy, 120) then
      local hot = graph.hoveredId == node.id or graph.selectedId == node.id
      local m = labelMetrics(node, hot, graph.cam.zoom, fontScale,
        self.showLabels, not graph.mock)
      if m then
        m.priority = labelPriority(node, hot)
        candidates[#candidates + 1] = m
      end
    end
  end
  table.sort(candidates, function (a, b)
    if a.priority ~= b.priority then return a.priority > b.priority end
    return tostring(a.vis.id) < tostring(b.vis.id)
  end)
  local maxLabels = graph.maxLabels or 48
  local drawn = 0
  local function placeLabel (m, force)
    local r = m.vis._sr or 12
    local tries = {
      { m.x, m.y },
      { m.x, m.y - m.h - 12 },
    }
    -- Ships stay attached under/above their diamond. If neither slot is free
    -- the (low-priority) name is dropped rather than flung to the side.
    if not m.isShip then
      tries[#tries + 1] = { m.vis._sx + r + 6, m.vis._sy - m.h * 0.5 }
      tries[#tries + 1] = { m.vis._sx - r - 6 - m.w, m.vis._sy - m.h * 0.5 }
    end
    for i = 1, #tries do
      local tx, ty = tries[i][1], tries[i][2]
      if force or place(tx, ty, m.w, m.h) then
        m.x, m.y = tx, ty
        if force then place(tx, ty, m.w, m.h) end
        return true
      end
    end
    return false
  end
  for i = 1, #candidates do
    local m = candidates[i]
    if drawn < maxLabels and placeLabel(m, m.hot) then
      drawLabel(m)
      drawn = drawn + 1
    end
  end
  if graph.fieldState then
    local function fieldLabel (vis)
      if not (graph.hoveredId == vis.id or graph.selectedId == vis.id) then return end
      if not visible(vis, vx, vy, vsx, vsy, 120) then return end
      local m = labelMetrics(vis, true, graph.cam.zoom, fontScale, self.showLabels)
      if m and place(m.x, m.y, m.w, m.h) then drawLabel(m) end
    end
    for i = 1, #graph.fieldState.clusters do fieldLabel(graph.fieldState.clusters[i]) end
    for i = 1, #graph.fieldState.points do fieldLabel(graph.fieldState.points[i]) end
  end

  local hovered = graph.hoveredId and byId[graph.hoveredId]
  if hovered and hovered.data.modifiers and hovered._sx then
    local mods = hovered.data.modifiers
    local w, h = 240, 34 + #mods * 18
    local x = math.min(vx + vsx - w - 16, hovered._sx + hovered._sr + 16)
    local y = math.max(vy + 16, math.min(vy + vsy - h - 16, hovered._sy - h * 0.5))
    DrawEx.Panel(x, y, w, h, { r = 0.02, g = 0.04, b = 0.08, a = 0.94 }, 0.94)
    DrawEx.Line(x, y, x + w, y, TOOLTIP_BORDER)
    DrawEx.Line(x + w, y, x + w, y + h, TOOLTIP_BORDER)
    DrawEx.Line(x + w, y + h, x, y + h, TOOLTIP_BORDER)
    DrawEx.Line(x, y + h, x, y, TOOLTIP_BORDER)
    DrawEx.TextAlpha('Exo2Bold', tostring(hovered.data.label or hovered.id), fontSize(14, fontScale), x + 10, y + 6, w - 20, 18,
      1, 1, 1, 0.95, 0, 0)
    for i = 1, #mods do
      local mod = mods[i]
      local cr, cg, cb = 0.35, 0.95, 0.55
      if not mod.good then cr, cg, cb = 1.0, 0.35, 0.38 end
      DrawEx.TextAlpha('Share', mod.text, fontSize(13, fontScale), x + 12, y + 28 + (i - 1) * 18,
        w - 24, 16, cr, cg, cb, 0.95, 0, 0)
    end
  end

  if graph.editNode then
    local w, h = 360, graph.editError and 98 or 78
    local x, y = vx + (vsx - w) * 0.5, vy + vsy - h - 70
    DrawEx.Panel(x, y, w, h, { r = 0.02, g = 0.04, b = 0.09, a = 0.96 }, 0.96)
    DrawEx.Line(x, y, x + w, y, EDIT_BORDER)
    DrawEx.Line(x + w, y, x + w, y + h, EDIT_BORDER)
    DrawEx.Line(x + w, y + h, x, y + h, EDIT_BORDER)
    DrawEx.Line(x, y + h, x, y, EDIT_BORDER)
    DrawEx.TextAlpha('Share', 'Edit Data (' .. (graph.editNode.label or 'Value')
      .. ')  [Enter] Apply  [Esc/B] Cancel', fontSize(13, fontScale),
      x + 12, y + 10, w - 24, 18,
      0.7, 0.9, 1.0, 0.9, 0, 0)
    DrawEx.TextAlpha('Exo2Bold', graph.editBuffer .. '_', fontSize(17, fontScale),
      x + 12, y + 38, w - 24, 22, 1.0, 0.4, 0.45, 1.0, 0, 0)
    if graph.editError then
      DrawEx.TextAlpha('Share', graph.editError, fontSize(13, fontScale),
        x + 12, y + 66, w - 24, 18,
        1.0, 0.45, 0.48, 1.0, 0, 0)
    end
  end

  if graph.hoveredEdge then
    local e = graph.hoveredEdge
    local a, b = byId[e.a], byId[e.b]
    if a and b and a._sx and b._sx then
      local labelA = tostring((a.data and (a.data.label or a.data.id)) or a.id)
      local labelB = tostring((b.data and (b.data.label or b.data.id)) or b.id)
      local text = tostring(e.kind or 'link') .. '  ' .. labelA .. ' -> ' .. labelB
      local w = math.min(vsx - 16, #text * 7 + 20)
      local mx, my = (a._sx + b._sx) * 0.5, (a._sy + b._sy) * 0.5
      local tx = math.max(vx + 8, math.min(mx - w * 0.5, vx + vsx - w - 8))
      local ty = math.max(vy + 8, math.min(my - 26, vy + vsy - 30))
      DrawEx.Panel(tx, ty, w, 22, { r = 0.02, g = 0.04, b = 0.08, a = 0.94 }, 0.94)
      DrawEx.Line(tx, ty, tx + w, ty, CYAN)
      DrawEx.Line(tx + w, ty, tx + w, ty + 22, CYAN)
      DrawEx.Line(tx + w, ty + 22, tx, ty + 22, CYAN)
      DrawEx.Line(tx, ty + 22, tx, ty, CYAN)
      DrawEx.TextAlpha('Share', text, 12, tx + 8, ty + 3, w - 16, 16,
        0.80, 0.95, 1.0, 0.95, 0, 0)
    end
  end

  local pathY = vy + 16
  if graph.showTitle and graph.title then
    DrawEx.TextAlpha('Exo2Bold', tostring(graph.title), fontSize(18, fontScale),
      vx + 20, vy + 12, vsx - 40, 24, accent.r, accent.g, accent.b, 1.0, 0, 0)
    pathY = vy + 40
  end
  local path = { graph.contextLabel or contextName(graph.context, 'Universe') }
  for i = #graph.stack, 1, -1 do
    local entry = graph.stack[i]
    table.insert(path, 1, entry.contextLabel or contextName(entry.context or entry.node, 'Context'))
  end
  DrawEx.TextAlpha('Share', table.concat(path, '  >  '), fontSize(14, fontScale),
    vx + 20, pathY, 700, 20, 0.75, 0.92, 1.0, 0.9, 0, 0)
  local rightInset = graph.infoPanelOpen and 340 or 0
  DrawEx.TextAlpha('Share', string.format('Layout: %s   Tilt: %.0f deg   Zoom: %.2f',
    string.upper(graph.layoutMode), math.deg(graph.cam.pitch), graph.cam.zoom),
    fontSize(14, fontScale), vx + vsx - 540 - rightInset, vy + 16, 520, 20,
    0.65, 0.85, 1.0, 0.85, 1, 0)
  if graph.mock then
    DrawEx.TextAlpha('Exo2Bold', 'MOCK DATA / VISUAL PROTOTYPE', fontSize(12, fontScale),
      vx + 20, vy + 44, 360, 18, 1.0, 0.65, 0.25, 0.85, 0, 0)
  end
  -- Category key: only the categories actually present in this level, so
  -- the legend explains the picture instead of listing the whole vocabulary.
  if graph.showLegend and graph.categories then
    local present = {}
    for i = 1, #graph.activeNodes do
      local data = graph.activeNodes[i].data
      if data and data.cat then present[data.cat] = true end
    end
    if graph.hubVis and graph.hubVis.data and graph.hubVis.data.cat then
      present[graph.hubVis.data.cat] = true
    end
    local entries = {}
    for i = 1, #graph.categories do
      local category = graph.categories[i]
      if present[category.id] then entries[#entries + 1] = category end
      if #entries >= 6 then break end
    end
    for i = 1, #entries do
      local category = entries[i]
      local color = (graph.palette and graph.palette[category.id])
        or category.color or accent
      local gx, gy = vx + 24, vy + vsy - 52 - (i - 1) * 16
      if category.shape == 'dot' then
        softDot(gx, gy, 5, color)
      elseif category.shape == 'diamond' then
        diamond(gx, gy, 4, color)
      elseif category.shape == 'planet' then
        ring(gx, gy, 4, color)
        softDot(gx, gy, 3, PLANET_CORE)
      else
        ring(gx, gy, 4, color)
      end
      DrawEx.TextAlpha('Share', tostring(category.label or category.id),
        fontSize(11, fontScale), gx + 10, gy - 7, 140, 14,
        0.65, 0.82, 0.95, 0.85, 0, 0)
    end
  end

  local hint
  if graph.mock then
    hint = '[Click/Enter/A] Drill   [RMB/Backspace/X1/B] Back   [MMB] Pan   [Wheel] Zoom   [Arrows/RMB] Tilt   [F1/F2/F3] 0/15/25 deg   [Tab] Layout'
  else
    hint = graph.hints
      or '[Click/Enter] Select/Drill   [RMB drag] Tilt   [RMB] Back   [MMB] Pan   [Wheel] Zoom   [Tab] Layout   [F1-F4] Filters'
  end
  DrawEx.TextAlpha('Share', hint,
    fontSize(13, fontScale), vx + 20, vy + vsy - 30, vsx - 40, 18,
    1, 1, 1, 0.6, 0.5, 0)

  Draw.Color(1, 1, 1, 1)
  ClipRect.Pop()
end

return Renderer
