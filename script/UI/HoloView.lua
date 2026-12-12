-- Adapter from the live NodeGraph controller/state to the standalone Holo
-- renderer. NodeGraph remains the owner of camera, filters, selection, edges,
-- and drill stack; this module reproduces HoloGraph's context model:
-- context hub + childLayout + real previews + explicit topology.
--
-- Live entities keep their true world coordinates in NodeGraph. Provider
-- layout coordinates are separate; seeded sector/region geometry is normalized
-- for display without regenerating a world or implying a complete rock field.

local HoloLayout = require('UI.HoloLayout')
local HoloField = require('UI.HoloField')
local HoloRenderer = require('UI.HoloRenderer')
local ViewProfile = require('UI.ViewProfile')

local View = {}
View.__index = View

-- Dots are a picture, not a selectable layer. The cap is the renderer's
-- batched budget (HoloField is validated at 10k; 4k keeps the per-frame
-- projection cost flat while chunks stream).
local FIELD_MAX_POINTS = 4096

-- A ship is not a place: different shape, different hue, no topology line.
-- The player is the one gold marker on the map.
local PLAYER_COLOR = { r = 1.00, g = 0.80, b = 0.25, a = 1.00 }
local SHIP_COLOR = { r = 0.55, g = 0.95, b = 0.78, a = 0.95 }

local function clamp (v, lo, hi) return math.max(lo, math.min(hi, v)) end

-- Body children of a planet are its moons (Planet.lua). Cached: the count is
-- stable and getChildren is a pcall across the engine boundary.
local function childBodyCount (entity)
  if not entity or not entity.typeName or not entity.getChildren then return 0 end
  local ok, children = pcall(entity.getChildren, entity)
  if not ok or not children then return 0 end
  local count = 0
  for i = 1, #children do
    if children[i] and children[i].typeName then count = count + 1 end
  end
  return count
end

local function idHash (id)
  if type(id) == 'number' then return math.floor(math.abs(id)) % 2147483647 end
  local s = tostring(id)
  local h = 0
  for i = 1, #s do h = (h * 31 + s:byte(i)) % 2147483647 end
  return h
end


local function semanticRadius (profile, node, owner)
  if node.cat == 'sector' then return node.current and 24 or 18 end
  if owner.focusEntity ~= nil and node.entity == owner.focusEntity then return 16 end
  if profile:isShipNode(owner, node) then return 12 end
  if node.cat == 'station' then return node.isContext and 20 or 16 end
  if node.cat == 'jumpgate' then return 16 end
  if node.cat == 'gatefar' then return 10 end
  return 12
end

local function previewBudget (zoom)
  if zoom < 0.5 then return 8 end
  if zoom < 1.25 then return 20 end
  return 32
end

local function previewSource (node)
  local spec = type(node.preview) == 'table' and node.preview or nil
  local input = spec and spec.points or node.children or {}
  local points = {}
  for i = 1, math.min(#input, 32) do
    local p = input[i]
    points[i] = { id = p.id, x = p.x or p.wx or 0,
      y = p.y or p.wy or 0, z = p.z or p.wz or 0 }
  end
  if #points == 0 then
    for i = 1, math.min(8, node.previewCount or 5) do
      points[i] = { id = node.id .. ':preview:' .. i }
    end
  end
  return { layout = spec and spec.layout or node.childLayout or 'radial',
    radius = spec and spec.radius or nil, orbit = spec and spec.orbit or false,
    points = points }
end

function View.Create (owner, opts)
  opts = opts or {}
  local profile = opts.profile or ViewProfile.Map()
  return setmetatable({
    owner = owner,
    profile = profile,
    renderer = HoloRenderer.Create(opts.renderer or opts),
    state = nil,
    layoutById = {},
    layout = {},
    eased = {},
    fieldPoints = {},
    moonCache = {},
  }, View)
end

function View:camera (owner)
  return { x = owner.pos.x, y = owner.pos.y,
    zoom = clamp(owner.zoom, 0.25, 4.5),
    pitch = clamp(owner.holoPitch or 0.26, -1.15, 1.15),
    yaw = owner.holoYaw or 0, fovDist = 900 }
end

function View:zoomAt (owner, mx, my, factor)
  local cam = self:camera(owner)
  local vx, vy, vsx, vsy = owner:getRectGlobal()
  if not HoloLayout.zoomAt(cam, mx, my, factor, vx, vy, vsx, vsy) then return false end
  owner.pos.x, owner.pos.y, owner.zoom = cam.x, cam.y, cam.zoom
  return true
end

function View:pan (owner, fromX, fromY, toX, toY)
  local cam = self:camera(owner)
  local vx, vy, vsx, vsy = owner:getRectGlobal()
  if not HoloLayout.pan(cam, fromX, fromY, toX, toY, vx, vy, vsx, vsy) then return false end
  owner.pos.x, owner.pos.y = cam.x, cam.y
  return true
end

function View:_project (vis, cam, vx, vy, vsx, vsy)
  local sx, sy, scale, depth = HoloLayout.project(cam, vis.x, vis.y, vis.z, vx, vy, vsx, vsy)
  vis._sx, vis._sy = sx, sy
  vis._scale, vis._depth = scale, depth
  vis._sr = sx and HoloLayout.projectRadius(cam, (vis.radius or 12) * (vis.scale or 1), scale) or nil
end

function View:getLayoutPosition (id)
  local p = self.layoutById[id]
  if not p then return nil end
  return { x = p.x, y = p.y, z = p.z }
end

local function segDist (px, py, ax, ay, bx, by)
  local dx, dy = bx - ax, by - ay
  local len2 = dx * dx + dy * dy
  local t = 0
  if len2 > 1e-6 then
    t = ((px - ax) * dx + (py - ay) * dy) / len2
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
  end
  local qx, qy = ax + dx * t, ay + dy * t
  return math.sqrt((px - qx) ^ 2 + (py - qy) ^ 2)
end

-- Nearest projected edge to the cursor, for the Holo hover readout. The
-- classic map has had this for a while; the Holo views had no edge hover.
function View:edgeAt (owner, mx, my, maxDist)
  local best, bestD = nil, maxDist or 9
  local edges = owner and owner.edges or {}
  local vis = self.visById or {}
  for i = 1, #edges do
    local e = edges[i]
    local a, b = vis[e.a], vis[e.b]
    if a and b and a._sx and b._sx and e.kind ~= 'mine' then
      local na = owner.nodes and owner.nodes[e.a]
      local nb = owner.nodes and owner.nodes[e.b]
      local hidden = owner.isHidden
        and ((na and owner:isHidden(na)) or (nb and owner:isHidden(nb)))
      if not hidden then
        local d = segDist(mx, my, a._sx, a._sy, b._sx, b._sy)
        if d < bestD then best, bestD = e, d end
      end
    end
  end
  return best
end

function View:update (owner, dt)
  local vx, vy, vsx, vsy = owner:getRectGlobal()
  local cam = self:camera(owner)
  local layoutMode = self.profile:contextLayout(owner)
  local origin = self.profile:origin(owner)
  local major, majorIds, shipIds = {}, {}, {}
  local majorHash, placeCount, rockCount, rockHash = 5381, 0, 0, 5381
  for id, n in pairs(owner.nodes or {}) do
    local layer = self.profile:include(owner, n)
    if layer == 'field' then
      -- Rocks are a picture in the field layer, never graph nodes. They
      -- keep their real places so a belt reads as a belt: no edges, no
      -- labels, no hit target.
      rockCount = rockCount + 1
      rockHash = (rockHash * 33 + idHash(id)) % 2147483647
    elseif layer == 'graph' then
      major[#major + 1] = n
      majorIds[id] = true
      if self.profile:isShipNode(owner, n) then
        -- Ships are a separate, free-roaming layer: their live positions
        -- never take part in the place layout (that is what used to shove
        -- stations around as escorts flew by).
        shipIds[id] = true
      else
        placeCount = placeCount + 1
        -- Coarse positions: the layout only changes when a place moved a
        -- real distance, not on every floating-point wobble.
        majorHash = (majorHash * 33 + idHash(id)) % 2147483647
        majorHash = (majorHash * 33 + math.floor((n.x or 0) / 256)) % 2147483647
        majorHash = (majorHash * 33 + math.floor((n.y or 0) / 256)) % 2147483647
      end
    end
  end
  table.sort(major, function (a, b) return tostring(a.id) < tostring(b.id) end)

  local function visual (node)
    local wx, wy, wz
    if node.layoutX ~= nil then
      wx, wz, wy = node.layoutX, node.layoutY or 0, node.layoutZ or 0
    else
      wx, wy, wz = node.x - origin.x, (node.wy or 0) - origin.y, node.y - origin.z
    end
    local vis = { id = node.id, data = node, wx = wx, wy = wy, wz = wz,
      x = 0, y = 0, z = 0, tx = 0, ty = 0, tz = 0,
      layoutX = 0, layoutY = 0, layoutZ = 0,
      shape = ViewProfile.shape(self.profile, node.cat),
      scale = 1, targetScale = 1,
      isPlayer = owner.focusEntity ~= nil and node.entity == owner.focusEntity,
      isShip = shipIds[node.id] == true, radius = semanticRadius(self.profile, node, owner) }
    if vis.isPlayer then vis.color = PLAYER_COLOR
    elseif vis.isShip then vis.color = SHIP_COLOR end
    local entity = node.entity
    if entity and entity.typeName then
      vis.isPlanet = true
      local moons = self.moonCache[node.id]
      if moons == nil then
        moons = childBodyCount(entity)
        self.moonCache[node.id] = moons
      end
      vis.moons = moons
    end
    self.profile.decorate(self, vis, node, owner)
    if node.drillable then
      vis.previewSource = previewSource(node)
      vis.previews = HoloLayout.previewOffsets(vis.previewSource, previewBudget(cam.zoom))
    end
    return vis
  end

  -- The constellation is a PICTURE of a place. Its layout is cached by
  -- context + place set + coarse positions + viewport, so panning, tilting
  -- and hovering never reshuffle it. Ships are not in it at all: they are
  -- placed from their live world positions every frame (see below).
  local ckey = self.profile:contextKey(owner)
  local layoutKey = ckey .. '|' .. layoutMode .. '|' .. placeCount .. '|' .. majorHash
    .. '|' .. vsx .. 'x' .. vsy
  local snap = self.layoutContext ~= ckey
  if snap then self.moonCache = {}; self.shipCfg = nil end
  local layoutScale = self.layoutScale or clamp(math.min(vsx, vsy) / 800, 0.65, 1.15)
  if self.layoutKey ~= layoutKey then
    local placeNodes = {}
    for i = 1, #major do
      if not shipIds[major[i].id] then placeNodes[#placeNodes + 1] = visual(major[i]) end
    end
    local cfg = HoloLayout.apply(layoutMode, placeNodes, {
      robust = layoutMode == 'spatial',
      extent = self.profile:extent(owner),
    })
    layoutScale = clamp(math.min(vsx, vsy) / 800, 0.65, 1.15)
    for i = 1, #placeNodes do
      local vis = placeNodes[i]
      vis.tx, vis.ty, vis.tz = vis.tx * layoutScale, vis.ty * layoutScale, vis.tz * layoutScale
      vis.sepRadius = (vis.radius or 12) * layoutScale
      vis.sepMobility = vis.data and vis.data.major and 0.55 or 1
    end
    -- Minimum separation for the PLACES only: rings and labels must not
    -- stack, and the hub is an obstacle so nothing swallows the centre.
    local hubRadius = self.profile:makesHub(owner)
      and self.profile:hubRadius(owner) * layoutScale or 0
    HoloLayout.separate(placeNodes, {
      gap = 70,
      hubRadius = hubRadius,
    })
    self.layout = {}
    for i = 1, #placeNodes do
      local vis = placeNodes[i]
      self.layout[vis.id] = { x = vis.tx, y = vis.ty, z = vis.tz }
    end
    self.layoutCfg = cfg
    self.layoutScale = layoutScale
    self.layoutKey = layoutKey
  end
  self.layoutContext = ckey

  -- The ship frame. Reuses the place scale in spatial mode; otherwise derives
  -- its own once per context so moving ships cannot rescale each other.
  local shipCfg = self.layoutCfg
  if not shipCfg and next(shipIds) then
    if not self.shipCfg then
      local probe = {}
      for i = 1, #major do
        local n = major[i]
        if shipIds[n.id] then
          local wx, wz
          if n.layoutX ~= nil then wx, wz = n.layoutX, n.layoutY or 0
          else wx, wz = (n.x or 0) - origin.x, (n.y or 0) - origin.z end
          probe[#probe + 1] = { wx = wx, wz = wz }
        end
      end
      self.shipCfg = HoloLayout.spatialConfig(probe, { extent = self.profile:extent(owner) })
    end
    shipCfg = self.shipCfg
  end

  -- Ease toward the targets. Places ease after a cached relayout; ships are
  -- retargeted from their continuous world position EVERY frame, so they
  -- glide with the ships instead of hopping between layout buckets.
  local activeNodes = {}
  for i = 1, #major do activeNodes[i] = visual(major[i]) end
  local easeK = 1 - math.exp(-14 * (dt or 0.016))
  local hubClear = self.profile:makesHub(owner)
    and self.profile:hubRadius(owner) * layoutScale or 0
  local targets, shipLayer = {}, {}
  for i = 1, #activeNodes do
    local vis = activeNodes[i]
    if vis.isShip then
      local dx, dz, dy
      if vis.data.layoutX ~= nil then
        dx, dz, dy = vis.data.layoutX, vis.data.layoutY or 0, vis.data.layoutZ or 0
      else
        dx, dz, dy = (vis.data.x or 0) - origin.x, (vis.data.y or 0) - origin.z,
          (vis.data.wy or 0) - origin.y
      end
      local tx, ty, tz
      if shipCfg then
        local lx, ly, lz = HoloLayout.spatialPoint(shipCfg, dx, dz, dy)
        tx, ty, tz = lx * layoutScale, ly * layoutScale, lz * layoutScale
      else
        local d = math.sqrt(dx * dx + dz * dz)
        local s = d > 1e-6 and 200 / d or 0
        tx, ty, tz = dx * s, dz * s, 0
      end
      local d = math.sqrt(tx * tx + ty * ty)
      local minD = hubClear + (vis.radius or 12) * layoutScale
      if d < minD then
        if d < 1e-3 then tx, ty, d = minD, 0, minD end
        tx, ty = tx / d * minD, ty / d * minD
      end
      local rec = { id = vis.id, tx = tx, ty = ty, tz = tz,
        sepRadius = (vis.radius or 12) * layoutScale, sepMobility = 1 }
      shipLayer[#shipLayer + 1] = rec
      targets[i] = rec
    else
      targets[i] = self.layout[vis.id] or { x = 0, y = 0, z = 0 }
    end
  end
  -- Ship-only packing: free icons may not print on top of each other, but
  -- they never push a place -- the place layout above is already final.
  if #shipLayer > 1 and #shipLayer <= 256 then
    HoloLayout.separate(shipLayer, { gap = 6, iterations = 4, anchor = 0.3, settle = 0.3 })
  end
  local seen = {}
  self.layoutById = {}
  for i = 1, #activeNodes do
    local vis = activeNodes[i]
    local t = targets[i]
    local target = vis.isShip and { x = t.tx, y = t.ty, z = t.tz } or t
    local e = self.eased[vis.id]
    if snap or not e then
      e = { x = target.x, y = target.y, z = target.z }
      self.eased[vis.id] = e
    end
    e.x = e.x + (target.x - e.x) * easeK
    e.y = e.y + (target.y - e.y) * easeK
    e.z = e.z + (target.z - e.z) * easeK
    seen[vis.id] = true
    vis.layoutX, vis.layoutY, vis.layoutZ = e.x, e.y, e.z
    vis.x, vis.y, vis.z = vis.layoutX, vis.layoutY, vis.layoutZ
    vis.tx, vis.ty, vis.tz = vis.x, vis.y, vis.z
    self.layoutById[vis.id] = { x = vis.layoutX, y = vis.layoutY, z = vis.layoutZ }
    self:_project(vis, cam, vx, vy, vsx, vsy)
  end
  for id in pairs(self.eased) do if not seen[id] then self.eased[id] = nil end end

  -- The demo's context hub is real containment, not a synthetic ROOT entity.
  -- Galaxy already uses the current sector as its spatial origin, so it has no
  -- duplicate hub; sector/region/ship contexts do.
  local hub
  if self.profile:makesHub(owner) then
    hub = { id = '__hub', data = owner.context, isHub = true,
      label = self.profile:contextLabel(owner),
      x = 0, y = 0, z = 0, tx = 0, ty = 0, tz = 0,
      scale = 1, targetScale = 1, radius = self.profile:hubRadius(owner) }
    self:_project(hub, cam, vx, vy, vsx, vsy)
    self.layoutById.__hub = { x = 0, y = 0, z = 0 }
  end

  local parent
  if #owner.stack > 0 then
    local previous = owner.stack[#owner.stack]
    parent = { id = '__parent', data = previous.context, isParent = true,
      label = previous.contextLabel or (previous.context and (previous.context.label or previous.context.name)) or 'Back',
      x = -360, y = -110, z = 30, tx = -360, ty = -110, tz = 30,
      scale = 1, targetScale = 1, radius = 18 }
    self:_project(parent, cam, vx, vy, vsx, vsy)
    self.layoutById.__parent = { x = -360, y = -110, z = 30 }
  end

  local edges = {}
  local showRoutes = (owner.edgesVisible and owner:edgesVisible())
    or (owner.filter and owner.filter.routes)
  if showRoutes then
    for i = 1, #owner.edges do
      local e = owner.edges[i]
      local aOk = e.a == '__hub' or majorIds[e.a]
      local bOk = e.b == '__hub' or majorIds[e.b]
      if e.kind ~= 'mine' and aOk and bOk
        and not shipIds[e.a] and not shipIds[e.b] then
        edges[#edges + 1] = e
      end
    end
  end

  local route
  if owner.commands and owner.commands.navigation then
    local nav = owner.commands:navigation()
    local target = nav and nav.target
    local targetNode, startNode
    for _, n in pairs(owner.nodes or {}) do
      if target and n.entity == target and n.cat ~= 'rock' then targetNode = n end
      if owner.focusEntity ~= nil and n.entity == owner.focusEntity then startNode = n end
    end
    local tp = targetNode and self.layoutById[targetNode.id]
    local sp = startNode and self.layoutById[startNode.id]
    if tp and sp then
      local ax, ay = HoloLayout.project(cam, sp.x, sp.y, sp.z, vx, vy, vsx, vsy)
      local bx, by = HoloLayout.project(cam, tp.x, tp.y, tp.z, vx, vy, vsx, vsy)
      if ax and bx then
        route = { ax = ax, ay = ay, bx = bx, by = by, eta = nav.eta,
          label = nav.status or 'active' }
      end
    end
  end

  -- Asteroid dots: the field layer, never the graph. The live rocks are a
  -- streamed subset, so the dots show exactly where the loaded field is --
  -- they do not claim to be the whole sector. No clusters, no labels.
  if rockCount > 0 and self.profile:allowsField(owner) then
    local fieldKey = rockCount .. ':' .. rockHash .. ':' .. layoutKey
      .. ':' .. string.format('%.2f', self.layoutScale or 1)
    if fieldKey ~= self.fieldKey then
      local layoutScale = self.layoutScale or 1
      local cfg = self.layoutCfg
      local ids, dxs, dzs, dys = {}, {}, {}, {}
      for _, n in pairs(owner.nodes or {}) do
        if n.cat == 'rock' and not owner:isHidden(n) then
          local i = #ids + 1
          ids[i] = n.id
          dxs[i] = (n.x or 0) - origin.x
          dzs[i] = (n.y or 0) - origin.z
          dys[i] = (n.wy or 0) - origin.y
        end
      end
      if not cfg and #ids > 0 then
        -- A field-only context still needs a scale: derive it from the dots.
        local probe = {}
        for i = 1, #ids do probe[i] = { wx = dxs[i], wz = dzs[i] } end
        cfg = HoloLayout.spatialConfig(probe, { extent = self.profile:extent(owner) })
      end
      if cfg then
        local fieldNodes = {}
        for i = 1, #ids do
          local lx, ly, lz = HoloLayout.spatialPoint(cfg, dxs[i], dzs[i], dys[i])
          fieldNodes[i] = { id = ids[i],
            x = lx * layoutScale, y = ly * layoutScale, z = lz * layoutScale }
        end
        self.field = HoloField.Build(fieldNodes, { contextId = ckey, clusters = false })
      else
        self.field = nil
      end
      self.fieldKey = fieldKey
      self.fieldLODKey = nil
    end
  else
    self.field, self.fieldKey, self.fieldLODKey, self.fieldLOD = nil, nil, nil, nil
  end
  if not self.field then self.fieldLOD = nil end
  local lodKey = self.fieldKey and (self.fieldKey .. '@' .. math.floor(cam.zoom * 50 + 0.5))
  if lodKey ~= self.fieldLODKey then
    local budget = cam.zoom < 0.6 and 1024 or (cam.zoom < 1.5 and 2048 or FIELD_MAX_POINTS)
    self.fieldLOD = self.field and HoloField.LOD(self.field, cam.zoom, nil,
      { maxPoints = budget, plain = true }) or nil
    self.fieldLODKey = lodKey
  end
  local fieldPoints = self.fieldPoints
  for i = #fieldPoints, 1, -1 do fieldPoints[i] = nil end
  if self.fieldLOD then
    for i = 1, #self.fieldLOD.points do
      local p = self.fieldLOD.points[i]
      local sx, sy, scale, depth = HoloLayout.project(cam, p.x, p.y, p.z, vx, vy, vsx, vsy)
      p._sx, p._sy, p._scale, p._depth = sx, sy, scale, depth
      if sx then fieldPoints[#fieldPoints + 1] = p end
    end
  end

  local visById = {}
  for i = 1, #activeNodes do visById[activeNodes[i].id] = activeNodes[i] end
  if hub then visById.__hub = hub end
  if parent then visById.__parent = parent end
  self.visById = visById

  self.state = {
    getRectGlobal = function () return owner:getRectGlobal() end,
    cam = cam, context = owner.context, contextLabel = self.profile:contextLabel(owner), stack = owner.stack,
    title = self.profile.title, showTitle = self.profile.showTitle == true,
    hints = self.profile.hints,
    accent = self.profile.accent,
    showLegend = self.profile.showLegend == true,
    categories = owner.categories or self.profile.categories,
    palette = owner.palette or self.profile.palette,
    backgroundAlpha = self.profile.backgroundAlpha or 1,
    layoutMode = layoutMode, hubVis = hub, parentVis = parent,
    activeNodes = activeNodes, explicitEdges = edges, field = self.field, route = route,
    allowHubSpokes = not owner.galaxyLevel and #edges == 0,
    fieldState = { points = fieldPoints, clusters = {},
      pointAlpha = self.field and 1 or 0, clusterAlpha = 0 },
    hoveredId = owner.holoHoveredId, hoveredEdge = owner.holoHoveredEdge,
    selectedId = owner.focus,
    infoPanelOpen = owner.infoPanelOpen, mock = false,
  }
  return self.state
end

function View:draw (owner, focus, active)
  if not self.state then self:update(owner) end
  self.renderer:draw(self.state, focus, active)
end

function View:getSelectedNode (owner)
  local n = owner.nodes and owner.nodes[owner.focus]
  if n and n.cat ~= 'rock' then return n end
  return nil
end

function View:nodeAt (owner, mx, my)
  if not self.state then return nil end
  local vx, vy, vsx, vsy = owner:getRectGlobal()
  local best, bestDist = nil, math.huge
  local function consider (vis, minRadius)
    if not vis or not vis._sx then return end
    local sx, sy = vis._sx, vis._sy
    -- Off-screen nodes draw as chevrons on the frame edge; hit-test the
    -- chevron, not the invisible real position, so the indicator is usable.
    if sx < vx or sx > vx + vsx or sy < vy or sy > vy + vsy then
      local cx, cy = vx + vsx * 0.5, vy + vsy * 0.5
      local dx, dy = sx - cx, sy - cy
      local d = math.sqrt(dx * dx + dy * dy)
      if d < 1e-6 then return end
      local ux, uy = dx / d, dy / d
      local margin = 28
      local hw = math.max(1, vsx * 0.5 - margin)
      local hh = math.max(1, vsy * 0.5 - margin)
      local t = math.min(hw / math.max(1e-6, math.abs(ux)),
        hh / math.max(1e-6, math.abs(uy)))
      sx, sy = cx + ux * t, cy + uy * t
    end
    local radius = math.max(minRadius, (vis._sr or 1) + 5)
    local dx, dy = mx - sx, my - sy
    local d2 = dx * dx + dy * dy
    if d2 <= radius * radius and d2 < bestDist then best, bestDist = vis, d2 end
  end
  consider(self.state.parentVis, 12)
  for i = 1, #self.state.activeNodes do consider(self.state.activeNodes[i], 12) end
  if not best then return nil end
  if best.isParent then
    return { id = '__parent', isParent = true, label = best.label or 'Back' }
  end
  return best.data
end

return View
