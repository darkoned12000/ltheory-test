#!/usr/bin/env luajit
-- NodeGraph -> Holo view-state adapter contracts.

local src = debug.getinfo(1, 'S').source:match('^@(.+)$') or '.'
if src:sub(1, 1) ~= '/' then src = (io.popen('pwd'):read('*l') or '.') .. '/' .. src end
local root = src:gsub('/tools/validate_holo_view%.lua$', '')
if root == src then root = '.' end
package.path = root .. '/script/?.lua;' .. package.path

local captured, capturedRendererOpts
package.loaded['UI.HoloRenderer'] = { Create = function (opts)
  capturedRendererOpts = opts
  return { draw = function (_, graph) captured = graph end }
end }
_G.List = function ()
  local list = {}
  function list:append (v) self[#self + 1] = v end
  return list
end

local failures, checks = 0, 0
local function check (name, ok, detail)
  checks = checks + 1
  if ok then print('ok   - ' .. name .. (detail and ('  -- ' .. tostring(detail)) or ''))
  else failures = failures + 1; print('FAIL - ' .. name .. (detail and ('  -- ' .. tostring(detail)) or '')) end
end
local function finish ()
  if failures == 0 then print(string.format('holo view: %d checks passed', checks)); os.exit(0) end
  print(string.format('holo view: %d/%d checks failed', failures, checks)); os.exit(1)
end
local function byId (nodes, id)
  for i = 1, #nodes do if nodes[i].id == id then return nodes[i] end end
end
local function near (a, b) return a and math.abs(a - b) < 1e-3 end

local loaded, HoloView = pcall(require, 'UI.HoloView')
check('HoloView module loads', loaded, HoloView)
if not loaded then finish() end
local Layout = require('UI.HoloLayout')
HoloView.Create({}, { showGrid = false, showStars = false })
check('live adapter forwards renderer options', capturedRendererOpts
  and capturedRendererOpts.showGrid == false and capturedRendererOpts.showStars == false)

local stationEntity = { id = 'station', getPos = function () return { x = 100, y = 0, z = 50 } end }
local shipEntity = { id = 'ship', getPos = function () return { x = 10, y = 0, z = 20 } end }
local station = { id = 'station', label = 'Rig', major = true, cat = 'station',
  x = 100, y = 50, r = 20, entity = stationEntity, drillable = true }
local relay = { id = 'relay', label = 'Relay', major = true, cat = 'station',
  x = -220, y = -140, r = 12, entity = { id = 'relay' } }
local ship = { id = 'ship', label = 'You', major = false, cat = 'ship',
  x = 10, y = 20, r = 10, entity = shipEntity }
local rock1 = { id = 'rock_1', label = 'Rock 1', major = false, cat = 'rock',
  x = 300, y = 100, r = 2, entity = { id = 'rock_1' } }
local rock2 = { id = 'rock_2', label = 'Rock 2', major = false, cat = 'rock',
  x = 320, y = 110, r = 2, entity = { id = 'rock_2' } }
local sectorContext = { label = 'Sector', name = 'Sector' }
local owner = {
  system = sectorContext, context = sectorContext, galaxyLevel = false,
  regionState = { hub = { x = 0, y = 0, z = 0 }, sectorIndex = 0, sectors = {},
    sectorName = 'Named Sector' },
  nodes = { station = station, relay = relay, ship = ship, rock_1 = rock1, rock_2 = rock2 },
  edges = { { a = 'station', b = 'ship', kind = 'solid' },
    { a = 'station', b = 'relay', kind = 'solid' },
    { a = 'station', b = 'rock_1', kind = 'mine' } },
  stack = {}, focus = 'rock_1', focusEntity = ship.entity,
  pos = { x = 0, y = 0 }, zoom = 1, _zFit = 1, holoPitch = 0,
  filter = { ships = true, rocks = true, places = true, routes = true },
  commands = { navigation = function () return { target = stationEntity, eta = 12 } end },
  getRectGlobal = function () return 0, 0, 1000, 800 end,
}
function owner:isHidden (n)
  if n.cat == 'ship' then return not self.filter.ships end
  if n.cat == 'rock' then return not self.filter.rocks end
  return not self.filter.places
end
local view = HoloView.Create(owner)
view:update(owner)
view:draw(owner)
check('live adapter promotes ships and places into the graph layer',
  #captured.activeNodes == 3)
check('live graph contains station, relay and player ship',
  byId(captured.activeNodes, 'station') and byId(captured.activeNodes, 'relay')
    and byId(captured.activeNodes, 'ship'))
check('live asteroids render as a plain dot field, never graph nodes',
  captured.field ~= nil and #captured.fieldState.points > 0
    and #captured.fieldState.clusters == 0
    and byId(captured.activeNodes, 'rock_1') == nil)
check('live sector uses seeded spatial geometry like the demo system view',
  captured.layoutMode == 'spatial', tostring(captured.layoutMode))
check('sector context has a real labelled hub', captured.hubVis
  and captured.hubVis.data == sectorContext and captured.hubVis.x == 0
  and captured.hubVis.y == 0)
check('live sector hub uses the seeded sector name',
  captured.hubVis.label == 'Named Sector' and captured.contextLabel == 'Named Sector')
local shipVis, stationVis = byId(captured.activeNodes, 'ship'), byId(captured.activeNodes, 'station')
check('player is the gold marker while places keep their own color',
  shipVis and shipVis.color and shipVis.color.r > shipVis.color.g
    and shipVis.color.g > shipVis.color.b and stationVis and stationVis.color == nil)
local function visRadius (vis) return math.sqrt(vis.layoutX ^ 2 + vis.layoutY ^ 2) end
local function visBearing (vis) return math.atan2(vis.layoutY, vis.layoutX) end
check('sector bodies preserve their seeded bearing around the hub',
  stationVis and shipVis
    and math.abs(visBearing(stationVis) - math.atan2(50, 100)) < 0.25
    and math.abs(visBearing(shipVis) - math.atan2(20, 10)) < 0.25,
  stationVis and string.format('%.3f,%.3f', stationVis.layoutX, stationVis.layoutY))
check('spatial scale compresses the far tail instead of crushing near bodies',
  stationVis and shipVis and visRadius(stationVis) > visRadius(shipVis) * 1.5
    and visRadius(stationVis) < visRadius(shipVis) * 5,
  stationVis and shipVis and string.format('r %.2f / %.2f',
    visRadius(stationVis), visRadius(shipVis)))
check('near bodies are separated rather than stacked on one point',
  stationVis and shipVis
    and math.sqrt((stationVis.layoutX - shipVis.layoutX) ^ 2
      + (stationVis.layoutY - shipVis.layoutY) ^ 2) > 40)
check('player remains a distinct child rather than replacing the sector hub',
  shipVis and not shipVis.isHub and visRadius(shipVis) > 0)
local stationLayout = view:getLayoutPosition('station')
check('authored layout coordinates are exposed to the camera controller',
  stationLayout and stationVis and near(stationLayout.x, stationVis.layoutX)
    and near(stationLayout.y, stationVis.layoutY))
local relayVis = view.visById['relay']
local hoverX = (stationVis._sx + relayVis._sx) * 0.5
local hoverY = (stationVis._sy + relayVis._sy) * 0.5
local hoveredEdge = view:edgeAt(owner, hoverX, hoverY, 4)
check('Holo edge hover hit-tests the projected topology',
  hoveredEdge ~= nil and hoveredEdge.a == 'station' and hoveredEdge.b == 'relay',
  hoveredEdge and (tostring(hoveredEdge.a) .. ' -> ' .. tostring(hoveredEdge.b)))
-- Ships are a free layer: their motion must glide and must never shove the
-- connected places around.
local beforeStation = view:getLayoutPosition('station')
local beforeShip = view:getLayoutPosition('ship')
owner.nodes.ship.x = owner.nodes.ship.x + 3000
owner.nodes.ship.y = owner.nodes.ship.y + 2000
view:update(owner, 0.016)
local afterStation = view:getLayoutPosition('station')
local afterShip = view:getLayoutPosition('ship')
check('moving ships never displace places',
  near(beforeStation.x, afterStation.x) and near(beforeStation.y, afterStation.y))
local glided = true
local lastShip = afterShip
for _ = 1, 5 do
  owner.nodes.ship.x = owner.nodes.ship.x + 100
  owner.nodes.ship.y = owner.nodes.ship.y + 60
  view:update(owner, 0.016)
  local now = view:getLayoutPosition('ship')
  local step = math.sqrt((now.x - lastShip.x) ^ 2 + (now.y - lastShip.y) ^ 2)
  if step < 1e-3 then glided = false end
  lastShip = now
end
check('ships keep gliding frame to frame instead of freezing between buckets', glided)
owner.nodes.ship.x = owner.nodes.ship.x - 3500
owner.nodes.ship.y = owner.nodes.ship.y - 2300
view:update(owner, 0.016)
view:draw(owner)
local sp, tp = view.layoutById['ship'], view.layoutById['station']
local sax, say = Layout.project(captured.cam, sp.x, sp.y, sp.z, 0, 0, 1000, 800)
local tbx, tby = Layout.project(captured.cam, tp.x, tp.y, tp.z, 0, 0, 1000, 800)
check('live navigation follows projected constellation endpoints and retains ETA',
  captured.route and captured.route.eta == 12
    and near(captured.route.ax, sax) and near(captured.route.ay, say)
    and near(captured.route.bx, tbx) and near(captured.route.by, tby),
  captured.route and string.format('%.1f,%.1f -> %.1f,%.1f',
    captured.route.ax, captured.route.ay, captured.route.bx, captured.route.by))
check('ship topology lines are excluded from Holo edges',
  #captured.explicitEdges == 1 and captured.explicitEdges[1].a == 'station'
    and captured.explicitEdges[1].b == 'relay',
  tostring(#captured.explicitEdges))
check('explicit topology suppresses invented fallback hub spokes',
  captured.allowHubSpokes == false)

view:draw(owner)
local stationHit = view:nodeAt(owner, stationVis._sx, stationVis._sy)
check('live graph nodes are hit-testable through the Holo adapter', stationHit == station)
local rockHit = view:nodeAt(owner, stationVis._sx + 1000, stationVis._sy)
check('omitted asteroids are not hit-testable', rockHit == nil)
check('omitted live asteroids cannot become the selected info subject',
  view:getSelectedNode(owner) == nil)

owner.stack = { { context = { label = 'Parent' } } }
view:update(owner)
view:draw(owner)
local parentHit = view:nodeAt(owner, captured.parentVis._sx, captured.parentVis._sy)
check('live parent breadcrumb is hit-testable', parentHit and parentHit.isParent == true)
owner.stack = {}

owner.pos.x, owner.pos.y, owner.zoom = 10, 20, 2
view:update(owner)
view:draw(owner)
stationVis = byId(captured.activeNodes, 'station')
local sLayout = view:getLayoutPosition('station')
local ex, ey = Layout.project(captured.cam, sLayout.x, sLayout.y, sLayout.z, 0, 0, 1000, 800)
check('real camera pan and zoom drive semantic zoom and projection',
  captured.cam.x == 10 and captured.cam.y == 20 and captured.cam.zoom == 2
    and near(stationVis._sx, ex) and near(stationVis._sy, ey),
  string.format('%.3f,%.3f', stationVis._sx, stationVis._sy))
owner.pos.x, owner.pos.y, owner.zoom = 0, 0, 1

-- Off-screen nodes draw as edge chevrons; they must be hit-testable there.
owner.pos.x = 100000
view:update(owner)
local farVis = view.visById['station']
if farVis and farVis._sx then
  local cx, cy = 500, 400
  local dx, dy = farVis._sx - cx, farVis._sy - cy
  local d = math.sqrt(dx * dx + dy * dy)
  if d > 1e-6 then
    local ux, uy = dx / d, dy / d
    local t = math.min(472 / math.max(1e-6, math.abs(ux)),
      372 / math.max(1e-6, math.abs(uy)))
    check('off-screen nodes are hit-testable at their edge chevron',
      view:nodeAt(owner, cx + ux * t, cy + uy * t) ~= nil)
  end
end
owner.pos.x = 0
view:update(owner)

owner.filter.rocks = false
view:update(owner)
view:draw(owner)
check('live filters keep the minor field absent', #captured.fieldState.points == 0
  and #captured.fieldState.clusters == 0)

local denseContext = { label = 'Dense' }
local denseOwner = {
  system = denseContext, context = denseContext, galaxyLevel = false,
  regionState = { hub = { x = 0, y = 0, z = 0 }, sectorIndex = 0, sectors = {} },
  nodes = {}, edges = {}, stack = {}, focus = nil,
  pos = { x = 0, y = 0 }, zoom = 1, _zFit = 1,
  filter = { ships = true, rocks = true, places = true, routes = true },
  getRectGlobal = function () return 0, 0, 1000, 800 end,
  isHidden = function (n) return n.cat == 'rock' and not self.filter.rocks end,
}
for i = 1, 5000 do
  local a = i * 2.399963229728653
  local r = 100 + (i * 73) % 4000
  denseOwner.nodes['dense_' .. i] = { id = 'dense_' .. i, major = false, cat = 'rock',
    x = math.cos(a) * r, y = math.sin(a) * r, r = 2 }
end
local denseView = HoloView.Create(denseOwner)
denseView:update(denseOwner)
check('sector overview renders the dense field as capped plain dots',
  #denseView.state.activeNodes == 0 and #denseView.state.fieldState.points > 0
    and #denseView.state.fieldState.points <= 4096
    and #denseView.state.fieldState.clusters == 0,
  tostring(#denseView.state.fieldState.points) .. ' dots')
denseOwner.zoom = 4
denseView:update(denseOwner)
check('close zoom keeps all 5,000 partial live asteroids in the plain dot field',
  #denseView.state.activeNodes == 0 and #denseView.state.fieldState.points > 0
    and #denseView.state.fieldState.points <= 4096
    and #denseView.state.fieldState.clusters == 0,
  tostring(#denseView.state.fieldState.points) .. ' dots')

local blue = { r = 0.55, g = 0.75, b = 1.0, a = 0.9 }
local gold = { r = 1.0, g = 0.72, b = 0.25, a = 1.0 }
local galaxyOwner = {
  nodes = {
    ['sector:3'] = { id = 'sector:3', label = 'Third', major = true, cat = 'sector', drillable = true,
      x = 0, y = 100, layoutX = 0, layoutY = 100, r = 60000, color = blue, current = false,
      preview = { layout = 'spatial', points = { { id = 'sector:3:region:1', x = 10, y = 0, z = 0 } } } },
    ['sector:2'] = { id = 'sector:2', label = 'Home (you are here)', major = true, cat = 'sector',
      x = 0, y = 0, layoutX = 0, layoutY = 0, r = 60000, color = gold, current = true },
    ['sector:1'] = { id = 'sector:1', label = 'First', major = true, cat = 'sector',
      x = 100, y = 0, layoutX = 100, layoutY = 0, r = 60000, color = blue, current = false },
  },
  edges = { { a = 'sector:1', b = 'sector:2', kind = 'warp' },
    { a = 'sector:2', b = 'sector:3', kind = 'warp' } },
  context = { label = 'Universe' }, stack = {}, focus = nil, focusEntity = nil,
  galaxyLevel = true, regionState = { sectorIndex = 2, sectors = {} },
  pos = { x = 0, y = 0 }, zoom = 1, _zFit = 1, holoPitch = 0,
  filter = { ships = true, rocks = true, places = true, routes = true },
  getRectGlobal = function () return 0, 0, 1000, 800 end,
  isHidden = function () return false end,
}
local galaxyView = HoloView.Create(galaxyOwner)
galaxyView:update(galaxyOwner)
galaxyView:draw(galaxyOwner)
local currentVis = byId(captured.activeNodes, 'sector:2')
local firstVis = byId(captured.activeNodes, 'sector:1')
local thirdVis = byId(captured.activeNodes, 'sector:3')
check('galaxy uses seeded spatial geometry and explicit warp topology',
  captured.layoutMode == 'spatial' and #captured.activeNodes == 3
    and #captured.explicitEdges == 2 and captured.hubVis == nil)
check('current sector remains the gold spatial origin',
  currentVis and currentVis.x == 0 and currentVis.y == 0 and currentVis.data.color == gold)
check('connected sectors preserve real relative bearings instead of radial slots',
  firstVis and near(firstVis.layoutX, 320) and near(firstVis.layoutY, 0)
    and thirdVis and near(thirdVis.layoutX, 0) and near(thirdVis.layoutY, 320),
  firstVis and thirdVis and string.format('%.0f,%.0f / %.0f,%.0f',
    firstVis.layoutX, firstVis.layoutY, thirdVis.layoutX, thirdVis.layoutY))
check('sector previews retain real region identities and spatial shape',
  thirdVis and thirdVis.previewSource and thirdVis.previewSource.layout == 'spatial'
    and thirdVis.previewSource.points[1].id == 'sector:3:region:1')

local cardinalContext = { label = 'Categories', layout = 'cardinal' }
local cardinalOwner = {
  system = cardinalContext, context = cardinalContext, galaxyLevel = false,
  nodes = {
    a = { id = 'a', label = 'A', major = true, cat = 'station', x = 0, y = 0 },
    b = { id = 'b', label = 'B', major = true, cat = 'station', x = 0, y = 0 },
  },
  edges = {}, stack = {}, focus = nil, focusEntity = nil,
  pos = { x = 0, y = 0 }, zoom = 1, _zFit = 1, holoPitch = 0,
  filter = { ships = true, rocks = true, places = true, routes = true },
  getRectGlobal = function () return 0, 0, 1000, 800 end,
  isHidden = function () return false end,
}
local cardinalView = HoloView.Create(cardinalOwner)
cardinalView:update(cardinalOwner)
cardinalView:draw(cardinalOwner)
local aVis, bVis = byId(captured.activeNodes, 'a'), byId(captured.activeNodes, 'b')
check('provider context layout is honored instead of a global radial pattern',
  captured.layoutMode == 'cardinal' and aVis and near(aVis.layoutX, -190)
    and near(aVis.layoutY, 0) and bVis and near(bVis.layoutX, 190) and near(bVis.layoutY, 0))
check('contexts without explicit topology retain demo-style containment spokes',
  captured.hubVis ~= nil and captured.allowHubSpokes == true)

-- The Ship View is one hull schematic: the hull is a PLACE at the centre,
-- not a free-flying ship marker, so its module edges must survive the
-- ship-topology exclusion that (correctly) applies to the sector map.
local ViewProfile = require('UI.ViewProfile')
local shipProfile = ViewProfile.Ship()
local hullEntity = { id = 'hull', hasSockets = function () return true end,
  getPos = function () return { x = 0, y = 0, z = 0 } end }
local systemsContext = { id = 'ship:systems', label = 'Ship Systems',
  isShipViewContext = true, hasChildren = function () return true end }
local shipOwner
shipOwner = {
  system = systemsContext, context = systemsContext, galaxyLevel = false,
  nodes = {
    ['ship:hull'] = { id = 'ship:hull', label = 'Hull', major = true, cat = 'hull',
      x = 0, y = 0, layoutX = 0, layoutY = 0, layoutZ = 0, r = 20, entity = hullEntity },
    ['module:a'] = { id = 'module:a', label = 'Turret', major = true, cat = 'module',
      x = 10, y = -4, layoutX = 10, layoutY = -4, layoutZ = 2, r = 14 },
  },
  edges = { { a = 'ship:hull', b = 'module:a', kind = 'solid' } },
  edgesVisible = function () return true end,
  stack = {}, focus = 'ship:hull', focusEntity = hullEntity,
  pos = { x = 0, y = 0 }, zoom = 1, _zFit = 1, holoPitch = 0,
  filter = { systems = true, status = true, inventory = true },
  categories = { { id = 'hull', label = 'Hull', shape = 'ring' } },
  palette = { hull = { r = 1, g = 0.8, b = 0.25, a = 1 } },
  getRectGlobal = function () return 0, 0, 1000, 800 end,
  isHidden = function (_, n)
    return ViewProfile.hiddenFor(shipProfile, shipOwner.filter, n.cat, n)
  end,
}
local shipView = HoloView.Create(shipOwner, { profile = shipProfile })
shipView:update(shipOwner)
shipView:draw(shipOwner)
check('ship view keeps the hull in the place layer and draws its module edges',
  #captured.explicitEdges == 1 and captured.explicitEdges[1].a == 'ship:hull'
    and captured.explicitEdges[1].b == 'module:a'
    and byId(captured.activeNodes, 'ship:hull').isShip == false,
  tostring(#captured.explicitEdges) .. ' edges')
check('ship view presents its own title and legend',
  captured.title == 'Ship Informational View' and captured.showTitle == true
    and captured.hints and captured.hints:find('F1-F3', 1, true) ~= nil,
  tostring(captured.title))
check('ship view passes its accent, legend policy and categories to the renderer',
  captured.accent ~= nil and captured.showLegend == true
    and captured.categories and #captured.categories == 1)
shipOwner.filter.systems = false
shipView:update(shipOwner)
shipView:draw(shipOwner)
check('ship filters hide a whole layer, its nodes and its edges',
  byId(captured.activeNodes, 'ship:hull') == nil and #captured.explicitEdges == 0)
shipOwner.filter.systems = true
shipView:update(shipOwner)

local cameraOwner = {
  system = cardinalContext, context = cardinalContext, galaxyLevel = false,
  nodes = {}, edges = {}, stack = {}, focus = nil, focusEntity = nil,
  pos = { x = 0, y = 0 }, zoom = 1, _zFit = 1, holoPitch = 0,
  filter = { ships = true, rocks = true, places = true, routes = true },
  getRectGlobal = function () return 0, 0, 1000, 800 end,
  isHidden = function () return false end,
}
local cameraView = HoloView.Create(cameraOwner)
local Layout = require('UI.HoloLayout')
local beforeCam = cameraView:camera(cameraOwner)
local anchorX, anchorY = Layout.unproject(beforeCam, 600, 400, 0, 0, 1000, 800)
local zoomOk = cameraView.zoomAt and cameraView:zoomAt(cameraOwner, 600, 400, 2)
check('cursor-anchored Holo zoom uses exact tilted camera inversion',
  zoomOk and cameraOwner.zoom == 2)
local afterCam = cameraView:camera(cameraOwner)
local afterX, afterY = Layout.unproject(afterCam, 600, 400, 0, 0, 1000, 800)
check('Holo zoom keeps the grabbed world point under the cursor',
  zoomOk and near(anchorX, afterX) and near(anchorY, afterY))
cameraOwner.pos.x, cameraOwner.pos.y, cameraOwner.zoom = 0, 0, 1
local panOk = cameraView.pan and cameraView:pan(cameraOwner, 500, 400, 560, 430)
check('Holo pan uses the demo camera transform',
  panOk and near(cameraOwner.pos.x, -60) and near(cameraOwner.pos.y, -30),
  string.format('%.3f,%.3f', cameraOwner.pos.x, cameraOwner.pos.y))

finish()
