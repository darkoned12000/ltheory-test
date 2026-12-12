#!/usr/bin/env luajit
--[[----------------------------------------------------------------------------
  Offline NodeGraph validator (node-ui).

  Exercises the pure logic in script/UI/NodeGraph.lua with NO GL/Engine
  context. The widget's UI/entity dependencies are stubbed via package.loaded,
  so this runs under the vendored luajit in `configure.py test`.

  What it covers (regression surface behind the map's behavior):
    - isGraphWorthy classification (station/ship/rock, deleted entities)
    - zoom clamping (applyScroll bounds, NaN guard) — the runaway that hit
      zoom 3e5 before clampZoom existed
    - drill stack: drillInto pushes {context, camera}, drillOut restores the
      EXACT context + camera it came from (the per-level back contract)
    - childless targets refuse to drill (the asteroid crash regression)
  Exit code non-zero on any failure. Wired into `configure.py test`.
----------------------------------------------------------------------------]]--

local src = debug.getinfo(1, 'S').source:match('^@(.+)$') or '.'
if src:sub(1,1) ~= '/' then src = (io.popen('pwd'):read('*l') or '.')..'/'..src end
local root = src:gsub('/tools/validate_nodegraph%.lua$', '')
if root == src then root = '.' end
package.path = root..'/script/?.lua;'..root..'/script/?/init.lua;'..package.path

-- Stubs: the widget only needs these to LOAD; behavior under test is pure.
local function stub (name, tbl) package.loaded[name] = tbl end

local Window = setmetatable({}, { __call = function () return {} end })
stub('UI.Window', Window)
-- Container is the class metatable for NodeGraph (setmetatable(NodeGraph,
-- Container)), so it needs a self-referential __index for method lookup.
local ContainerStub = {
  setStretch = function () end,
  setPadUniform = function () end,
  add = function (self, child)
    self.children = self.children or {}
    self.children[#self.children + 1] = child
    child.parent = self
  end,
}
ContainerStub.__index = ContainerStub
stub('UI.Container', ContainerStub)
stub('UI.DrawEx', {
  Rect = function () end, RectOutline = function () end, Line = function () end,
  Ring = function () end, Point = function () end, Dash = function () end,
  TextAlpha = function () end,
})
stub('UI.NodeGraphInspector', {
  Create = function ()
    return { show = function () end, hide = function () end, draw = function () end }
  end,
})
stub('UI.HoloView', {
  Create = function (owner)
    return { update = function () end, draw = function () end,
      nodeAt = function () end,
      edgeAt = function () return nil end,
      getSelectedNode = function () return owner.nodes[owner.focus] end }
  end,
})
stub('UI.HoloInfoPanel', {
  Create = function (opts)
    local panel = { player = opts and opts.player }
    function panel:setSubject (node) self.subject = node end
    function panel:setStatus (text) self.status = text end
    function panel:hide () self.subject = nil end
    function panel:containsPoint () return false end
    return panel
  end,
})

_G.Vec2f = function (x, y) return { x = x or 0, y = y or 0 } end
_G.Engine = { GetTime = function () return 0 end }
_G.Settings = { get = function () return nil end }
-- Controllable input so onInput() paths can be driven from a test.
_G.Button = {
  Keyboard = { Right = 1, Left = 2, Up = 3, Down = 4, F5 = 5, F6 = 6, F7 = 7,
               F8 = 8, Return = 9, Backtick = 10 },
  Mouse = { Left = 20, Right = 21 },
}
_G.__input = { down = false, mouse = { x = 0, y = 0 }, pressed = {} }
_G.Input = {
  GetMousePosition = function () return _G.__input.mouse end,
  GetDown = function (b) return _G.__input.down and b == _G.Button.Mouse.Left end,
  GetValue = function () return 0 end,
  GetPressed = function (b) return _G.__input.pressed[b] == true end,
  GetMouseScroll = function () return { x = 0, y = 0 } end,
}
_G.Draw = setmetatable({}, { __index = function () return function () end end })
_G.Math = setmetatable({}, { __index = function () return function () end end })

local NodeGraph = require('UI.NodeGraph')

local failures, checks = 0, 0
local function ok (cond, msg)
  checks = checks + 1
  if not cond then
    failures = failures + 1
    print('FAIL - ' .. msg)
  else
    print('ok   - ' .. msg)
  end
end

-- Minimal entity mocks (capability predicates are plain functions). ---------
local function entity (opts)
  local e = opts or {}
  e.deleted = e.deleted or false
  if e.scale then e.getScale = function () return e.scale end end
  return e
end

-- 1. isGraphWorthy classification -------------------------------------------
local w, m, c
w, m, c = NodeGraph.isGraphWorthy(entity{ hasFactory = function () return true end })
ok(w == true and m == true and c == 'station', 'factory classified station/major')

w, m, c = NodeGraph.isGraphWorthy(entity{ hasTrader = function () return true end })
ok(w == true and m == true and c == 'station', 'trader classified station/major')

w, m, c = NodeGraph.isGraphWorthy(entity{ hasMarket = function () return true end })
ok(w == true and m == true and c == 'station', 'market classified station/major')

-- A body is a PLACE because of what it CAN DO, not because of how big it
-- is. The old rule was "scale >= 50 means a place", written when a rock was
-- 2..5 units across; the streamed asteroid field now makes rocks 40..540,
-- so that rule promoted EVERY ROCK to a place and the map became hundreds
-- of labelled rings instead of the dots a rock is.
w, m, c = NodeGraph.isGraphWorthy(entity{ scale = 100 })
ok(w == true and m == false and c == 'rock',
  'a large bare body is still a rock -- size does not make a place')

w, m, c = NodeGraph.isGraphWorthy(entity{ scale = 100, typeName = 'terrestrial' })
ok(w == true and m == true and c == 'station', 'a planet classified station/major')

w, m, c = NodeGraph.isGraphWorthy(entity{ scale = 100, hasChildren = function () return true end })
ok(w == true and m == true and c == 'station', 'a body with children of its own is a place')

-- A station and a ship BOTH have actions and BOTH have children, so the
-- socket is what separates them. Get this wrong and every station in the
-- galaxy becomes an anonymous dot.
w, m, c = NodeGraph.isGraphWorthy(entity{
  scale = 100,
  hasActions = function () return true end,
  hasChildren = function () return true end })
ok(w == true and m == true and c == 'station',
  'a station (actions + children, no sockets) is a place')

w, m, c = NodeGraph.isGraphWorthy(entity{
  scale = 10,
  hasActions = function () return true end,
  hasChildren = function () return true end,
  hasSockets = function () return true end })
ok(w == true and m == false and c == 'ship',
  'a ship (sockets) is a ship even with actions and children')

w, m, c = NodeGraph.isGraphWorthy(entity{ name = 'X Field', children = { 1, 2, 3, 4, 5 },
  getChildren = function (s) return s.children end })
ok(w == true and m == true and c == 'station', 'named 5+ member region classified major')

w, m, c = NodeGraph.isGraphWorthy(entity{ hasActions = function () return true end })
ok(w == true and m == false and c == 'ship', 'actions entity classified ship/minor')

w, m, c = NodeGraph.isGraphWorthy(entity{ hasSockets = function () return true end })
ok(w == true and m == false and c == 'ship', 'sockets entity classified ship/minor')

w, m, c = NodeGraph.isGraphWorthy(entity{})
ok(w == true and m == false and c == 'rock', 'plain entity classified rock/minor')

w, m, c = NodeGraph.isGraphWorthy(entity{ deleted = true })
ok(w == false, 'deleted entity is not graph-worthy')

-- 2. zoom clamping (the runaway guard) --------------------------------------
-- Provider stub matching the drill contract used by fakeGraph-based tests.
local testProvider = {
  children = function () return {} end,
  links = function () return {} end,
  drillable = function (e)   -- dot-called: provider.drillable(entity)
    return (e and e.hasChildren and e:hasChildren()) and true or false
  end,
}

local function fakeGraph ()
  local g = setmetatable({
    zoom = 1, pos = Vec2f(0, 0), nodes = {}, follow = nil,
    x = 0, y = 0, provider = testProvider,
  }, { __index = NodeGraph })
  g.getRectGlobal = function () return 0, 0, 1000, 1000 end
  g.nodeXY = function (_, n) return n.x, n.y end
  return g
end

local g = fakeGraph()
for _ = 1, 60 do g:applyScroll(1, 500, 500) end
ok(g.zoom <= 5e5 + 1e-6, 'zoom clamps at the ceiling (accumulated scroll)')
local hi = g.zoom
for _ = 1, 200 do g:applyScroll(-1, 500, 500) end
ok(g.zoom >= 1e-4 - 1e-12, 'zoom clamps at the floor (accumulated scroll)')
ok(g.zoom < hi, 'zoom decreases when scrolling out')

-- 3. drill stack contract ---------------------------------------------------
local childWithPos = { getPos = function () return { x = 1, y = 2, z = 3 } end }
local function drillable ()
  return entity{
    name = 'Region',
    children = { childWithPos },
    getChildren = function (s) return s.children end,
    hasChildren = function (s) return true end,
  }
end

local g2 = fakeGraph()
local root = { name = 'Root', hasChildren = function () return true end }
g2.context = root
g2.stack = {}
g2.edges = {}
-- root re-seeds one node (id 99) so the deferred camera/focus restore can be
-- observed on the next fit.
g2.provider = {
  children = function ()
    return { { entity = { id = 99 }, major = true, cat = 'station', x = 0, y = 0, r = 10 } }
  end,
  links = function () return {} end,
  drillable = function () return true end,
}
g2.zoom, g2.pos = 12.5, Vec2f(7, -3)
g2.focus = 99
local target = drillable()
local pushed = g2:drillInto(target, false)
ok(pushed ~= nil and g2.context == target, 'drillInto switches the seeding context')
ok(g2.stack[#g2.stack].context == root, 'drillInto pushed the previous context')
ok(g2.stack[#g2.stack].camera.zoom == 12.5, 'drillInto saved the prior zoom')
ok(g2.stack[#g2.stack].focusId == 99, 'drillInto saved the inspected node (for re-select)')

-- mutate the new level, then back out; the camera+focus restore is DEFERRED
-- until the level re-seeds (the fit would otherwise recentre on the player)
g2.zoom, g2.pos = 999, Vec2f(50, 60)
ok(g2:drillOut() == true, 'drillOut returns true with a level on the stack')
ok(g2.context == root, 'drillOut restores the previous context')
ok(g2._restore ~= nil and g2._restore.zoom == 12.5, 'drillOut defers the prior camera')
ok(g2._restoreFocus == 99, 'drillOut defers the prior focus id')
ok(g2.context.hasChildren() == true, 'root is drillable again after pop')

-- applying on the next seed: camera restored AND the node re-selected
g2:seedFromSystem()
ok(g2.zoom == 12.5 and g2.pos.x == 7 and g2.pos.y == -3,
   're-seed applies the restored camera (not a player recentre)')
ok(g2.focus == 99, 're-seed re-selects the node we drilled from')
ok(g2._restore == nil and g2._restoreFocus == nil, 'deferred restore is consumed once')

-- childless targets must NOT drill (the asteroid crash regression)
local g3 = fakeGraph()
g3.context = root
g3.stack = {}
local childless = entity{ hasChildren = function () return false end }
local r = g3:drillInto(childless, false)
ok(r == false and g3.context == root, 'childless target refuses to drill (no crash)')

-- 4. Provider seam: a custom provider drives seeding ----------------------
local GraphProvider = require('UI.GraphProvider')

do
  -- grid layout is deterministic and spaced
  local nodes = { [10] = { id = 10 }, [20] = { id = 20 }, [30] = { id = 30 } }
  GraphProvider.grid(2, 100)(nodes)
  ok(nodes[10].x == -50 and nodes[10].y == 0 and nodes[20].x == 50 and nodes[20].y == 0,
     'grid layout: first row spaced by pad, centred')
  ok(nodes[30].x == -50 and nodes[30].y == 100, 'grid layout: wraps to the next row')
  local again = { [10] = { id = 10 }, [20] = { id = 20 }, [30] = { id = 30 } }
  GraphProvider.grid(2, 100)(again)
  ok(again[10].x == nodes[10].x and again[30].y == nodes[30].y, 'grid layout is deterministic')
end

do
  -- system provider classify matches the module-level LOD contract
  local P = GraphProvider.system()
  local e = { hasMarket = function () return true end }
  local w, m, c = P.classify(e)
  ok(w == true and m == true and c == 'station', 'provider classify: market -> station/major')
  local w2, m2, c2 = NodeGraph.isGraphWorthy(e)
  ok(w2 == w and m2 == m and c2 == c, 'provider classify matches NodeGraph.isGraphWorthy')
end

do
  -- swapping the provider reseeds the graph from the provider's units
  local ctx = { hasChildren = function () return true end }
  local fake = {}
  function fake.children (c)
    return {
      { entity = { id = 1 }, major = true,  cat = 'station', x = 5, y = 6, r = 10,
        contextId = 'station:1', layoutX = 11, layoutY = 12, layoutZ = 13,
        preview = { layout = 'radial', points = { { id = 'child' } } },
        info = { title = 'Station' }, actions = { { id = 'drill', label = 'Open' } } },
      { entity = { id = 2 }, major = false, cat = 'ship',    x = 7, y = 8, r = 1 },
    }
  end
  function fake.links () return {} end
  function fake.drillable () return false end

  local g = NodeGraph.Create(ctx, { provider = fake })
  g.x, g.y = 0, 0   -- the real Widget initialises these in layout
  g.getRectGlobal = function () return 0, 0, 1000, 1000 end
  g:seedFromSystem()
  ok(g.nodes[1] and g.nodes[1].major == true, 'custom provider: major unit seeded')
  ok(g.nodes[2] and g.nodes[2].minor == nil and g.nodes[2].major == false,
     'custom provider: minor unit seeded')
  ok(g.nodes[1].x == 5 and g.nodes[1].y == 6, 'custom provider: world coords taken from unit')
  ok(g.nodes[1].drillable == false and g.nodes[2].drillable == false,
     'custom provider: drillable stamped from the provider (UI tell input)')
  ok(g.nodes[1].contextId == 'station:1' and g.nodes[1].layoutX == 11
    and g.nodes[1].layoutY == 12 and g.nodes[1].layoutZ == 13
    and g.nodes[1].preview.points[1].id == 'child'
    and g.nodes[1].info.title == 'Station' and g.nodes[1].actions[1].id == 'drill',
    'custom provider: virtual context/layout/preview/info/action metadata survives first seed')

  -- and its drill policy is respected
  local okDrill = g:drillInto({ id = 3 }, false)
  ok(okDrill == false, 'custom provider: non-drillable target refused')
end

-- 4b. Galaxy current-sector identity ------------------------------------------
do
  local P = GraphProvider.system()
  local sectors = {
    { index = 1, name = 'Other', center = { x = 0, z = 0 } },
    { index = 2, name = 'Home', center = { x = 100, z = 0 } },
  }
  local units = P.galaxyChildren(sectors, 2)
  ok(units[1].current == false and units[2].current == true,
    'galaxy provider marks exactly the player current sector')

  local root = { hasChildren = function () return true end }
  local other = { id = 'sector:1', major = true, cat = 'sector',
    x = 0, y = 0, r = 60000, label = 'Other', current = false }
  local home = { id = 'sector:2', major = true, cat = 'sector',
    x = 100, y = 0, r = 60000, label = 'Home', current = true }
  local fake = {
    galaxyChildren = function () return { other, home } end,
    galaxyLinks = function () return {} end,
    drillable = function () return false end,
  }
  local g = NodeGraph.Create(root, { provider = fake, visualMode = 'holo' })
  g.galaxyLevel, g._fitted = true, true
  g:seedFromSystem()
  local regularColor = g.nodes['sector:1'].color
  ok(g.nodes['sector:2'].color ~= regularColor,
    'current sector receives a distinct galaxy node color')

  home.current, other.current = false, true
  g:seedFromSystem()
  ok(g.nodes['sector:1'].color ~= regularColor
    and g.nodes['sector:2'].color == regularColor,
    'current-sector color follows the live sector index on reseed')
end

-- 4c. Provider-owned seeded sector previews ----------------------------------
do
  local previousSector = _G.Sector
  _G.Sector = { Region = { place = function (seed, origin, radius)
    if seed == 11 then
      return { { index = 1, seed = seed, name = 'Only Belt', kind = 'belt',
        center = { x = origin.x + radius * 0.5, y = origin.y, z = origin.z },
        reach = radius * 0.25, archetype = 'asteroid' } }, 'Single Sector'
    end
    local regions = {}
    for i = 1, 6 do
      local a = i * math.pi / 3
      regions[i] = { index = i, seed = seed, name = 'Region ' .. i,
        kind = i % 2 == 0 and 'yard' or 'veil',
        center = { x = origin.x + math.cos(a) * radius * 0.6,
          y = origin.y + (i % 2) * radius * 0.05,
          z = origin.z + math.sin(a) * radius * 0.6 },
        reach = radius * 0.2, archetype = 'mixed' }
    end
    return regions, 'Six Sector'
  end } }
  local sectors = {
    { index = 0, seed = 11, name = 'Single', center = { x = 0, y = 0, z = 0 },
      radius = 100, neighbours = { 1 }, gateSlot = { [1] = 0 } },
    { index = 1, seed = 22, name = 'Sixfold', center = { x = 200, y = 0, z = 0 },
      radius = 100, neighbours = { 0 }, gateSlot = { [0] = 0 } },
  }
  local P = GraphProvider.system({ getSectors = function () return sectors end })
  P:setSectorIndex(0)
  local units = P.galaxyChildren(sectors, 0)
  ok(units[1].contextId == 'sector:0' and units[1].drillable == true
    and units[1].actions and units[1].actions[1].id == 'drill',
    'galaxy sector records expose virtual drill context and Open Sector action')
  ok(units[1].layoutX == 0 and units[1].layoutY == 0
    and units[2].layoutX == 200 and units[2].layoutY == 0,
    'galaxy layout coordinates preserve seeded positions relative to current sector')
  ok(units[1].preview and units[1].preview.layout == 'spatial'
    and #units[1].preview.points == 1 and #units[2].preview.points == 6,
    'sector previews retain their real one-region and six-region patterns')
  local links = P.galaxyLinks(sectors)
  ok(#links == 1 and links[1].kind == 'warp',
    'galaxy links contain each real jumpgate pair once')

  local live = { live = true }
  local resolveOk, current, remote = pcall(function ()
    return P.resolveContext('sector:0', sectors, live, 0),
      P.resolveContext('sector:1', sectors, live, 0)
  end)
  ok(resolveOk and current == live and remote and remote.isSectorContext
    and remote.sector == sectors[2] and remote.label == 'Sixfold',
    'context resolution uses the live system here and a read-only seeded record elsewhere')
  local remoteOk, remoteChildren = pcall(function () return P.children(remote, false) end)
  local remoteRegions = 0
  if remoteOk then
    for _, u in ipairs(remoteChildren) do
      if u.id:find(':region:', 1, true) then remoteRegions = remoteRegions + 1 end
    end
  end
  ok(remoteOk and remoteRegions == 6,
    'remote sector drill yields six seeded region nodes without loading a world',
    remoteOk and (#remoteChildren .. ' children, ' .. remoteRegions .. ' regions') or tostring(remoteChildren))
  local singleOkResolve, single = pcall(function () return P.resolveContext('sector:0', sectors, nil, nil) end)
  local singleOk, singleChildren = false, nil
  if singleOkResolve then singleOk, singleChildren = pcall(function () return P.children(single, false) end) end
  local singleRegions = 0
  if singleOk then
    for _, u in ipairs(singleChildren) do
      if u.id:find(':region:', 1, true) then singleRegions = singleRegions + 1 end
    end
  end
  ok(singleOk and singleRegions == 1,
    'another seeded sector retains its distinct single-region pattern',
    singleOk and (#singleChildren .. ' children, ' .. singleRegions .. ' regions') or tostring(singleChildren))
  _G.Sector = previousSector
end

-- 5. Regression: declutter runs on EVERY level, not just the first ---------
do
  local function unit (id)
    return { entity = { id = id, deleted = false }, major = true, cat = 'station',
             x = 0, y = 0, r = 10 }
  end
  local root = { hasChildren = function () return true end }
  local child = { hasChildren = function () return true end }

  local fake = {}
  function fake.children (ctx)
    if ctx == child then return { unit(101), unit(102) } end
    return { unit(1), unit(2) }
  end
  function fake.links () return {} end
  function fake.drillable (e) return e == child end

  local g = NodeGraph.Create(root, { provider = fake })
  g.x, g.y = 0, 0
  g.getRectGlobal = function () return 0, 0, 1000, 1000 end
  g:seedFromSystem()
  ok(g.nodes[1] and g.nodes[1].jx ~= nil, 'level 1: declutter ran (majors have offsets)')

  -- drill and refit: before the fix, _ringDone stayed true so declutter was
  -- skipped here and the new nodes had jx == nil (stacked on top of each other)
  g:drillInto(child, false)
  g:seedFromSystem()
  ok(g.nodes[101] and g.nodes[101].jx ~= nil,
     'level 2 (post-drill): declutter runs again (offsets present)')
  ok(g.nodes[101].jx ~= g.nodes[102].jx,
     'level 2: two co-located majors get DIFFERENT offsets (no stacking)')
end

-- 6. Regression: named ROOT must not be mistaken for a zone ----------------
do
  local P = GraphProvider.system()
  local function member (id)
    return { id = id, deleted = false,
             getPos = function () return { x = id, y = 0, z = 0 } end,
             getScale = function () return 2 end }
  end
  local members = { member(11), member(12), member(13), member(14), member(15) }
  local zone = {
    id = 50, name = 'X Field', deleted = false, pos = { x = 0, y = 0, z = 0 },
    getPos = function (self) return self.pos end,
    getChildren = function () return members end,
    hasChildren = function () return true end,
  }
  -- The root also CONTAINS the members as loose children (Zone:add does not
  -- reparent, System:addChild does), which is exactly the leak case.
  local rootChildren = { zone, members[1], members[2], members[3], members[4], members[5] }
  local root = {
    id = 1, name = 'Sector Nine', deleted = false,
    hasChildren = function () return true end,
    iterChildren = function () return ipairs(rootChildren) end,
    getPos = function () return { x = 0, y = 0, z = 0 } end,
  }

  local function hasMember (units)
    for _, u in ipairs(units) do
      if u.entity and u.entity.id >= 11 and u.entity.id <= 15 then return true end
    end
    return false
  end

  ok(not hasMember(P.children(root, true)),
     'named ROOT (isRoot=true): zone members suppressed (no hairball)')
  ok(hasMember(P.children(root, false)),
     'named ZONE (isRoot=false): members revealed (Parnell region step)')

  ok(P.drillable(zone) == true,
     'provider.drillable: zone with positioned members is drillable')
  ok(P.drillable({ hasChildren = function () return false end }) == false,
     'provider.drillable: childless entity is not drillable')
end

-- 7. Regions (zones) are seeded as drillable major nodes -------------------
do
  local P = GraphProvider.system()
  local members = {}
  for i = 1, 6 do
    members[i] = { id = 200 + i, deleted = false,
      getPos = function () return { x = i * 50, y = 0, z = 0 } end,
      getScale = function () return 3 end }
  end
  local zone = {
    id = 200, name = 'Rine Field', deleted = false, pos = { x = 500, y = 0, z = 500 },
    getPos = function (self) return self.pos end,
    getChildren = function () return members end,
    hasChildren = function () return true end,
    iterChildren = function () return ipairs(members) end,  -- Entity provides this
  }
  local root = {
    id = 1, name = 'Sector', deleted = false,
    hasChildren = function () return true end,
    iterChildren = function () return ipairs({}) end,
    getZones = function () return { zone } end,
  }

  local units = P.children(root, true)
  local found = nil
  for _, u in ipairs(units) do if u.entity == zone then found = u end end
  ok(found ~= nil and found.major == true,
     'region: zone from getZones() seeded as a major at the root')
  ok(found and found.r and found.r >= 600 and found.r <= 4000,
     'region: unit carries a bounded radius (fit-safe)')
  ok(P.drillable(zone) == true, 'region: zone is drillable (reveals its members)')

  -- zone context: members are parented to the SYSTEM, yet must seed
  local zunits = P.children(zone, false)
  ok(#zunits == 7, 'region: drilling the zone reveals its members + the zone (context)')
  local ctxUnit = nil
  for _, u in ipairs(zunits) do if u.entity == zone then ctxUnit = u end end
  ok(ctxUnit ~= nil and ctxUnit.context == true,
     'region: the drilled zone is kept as the context node (visible at the centre)')
end

-- 8. Ships are not map drill targets (that is the ship-systems view) ---------
do
  local P = GraphProvider.system()
  local child = { getPos = function () return { x = 0, y = 0, z = 0 } end }
  local ship = { hasActions = function () return true end,
                 hasChildren = function () return true end,
                 getChildren = function () return { child } end }
  ok(P.drillable(ship) == false, 'provider.drillable: ships are not map drill targets')
  ok(P.noDrillReason(ship) == nil, 'provider.noDrillReason: ships do not flash')
  local emptyStation = { hasChildren = function () return true end,
                         getChildren = function () return {} end }
  ok(P.noDrillReason(emptyStation) == 'empty',
     'provider.noDrillReason: empty child set -> flash "nothing to explore"')
end

-- 9. Regression: a far outlier must not collapse the level fit --------------
-- A chained-clump ore rock can sit ~1M out while its field spans ~5k. Before
-- the robust trim the fit included it, so the field rendered as a ~3px pile
-- (the zone drill "didn't display properly").
do
  local root = { hasChildren = function () return true end }
  local fake = {}
  function fake.children ()
    local out = {}
    for i = 1, 40 do
      out[i] = { entity = { id = i, deleted = false }, major = false, cat = 'rock',
                 x = (i % 8) * 400, y = math.floor(i / 8) * 400, r = 3 }
    end
    out[41] = { entity = { id = 999, deleted = false }, major = false, cat = 'rock',
                x = 1000000, y = 0, r = 3 }
    return out
  end
  function fake.links () return {} end
  function fake.drillable () return false end

  local g = NodeGraph.Create(root, { provider = fake })
  g.x, g.y = 0, 0
  g.getRectGlobal = function () return 0, 0, 1000, 1000 end
  g:seedFromSystem()
  ok(g.nodes[999] ~= nil, 'robust fit: the far outlier is still seeded (draws as an indicator)')
  ok(g.zoom > 0.1,
     'robust fit: far outlier does not collapse the level zoom (cluster stays readable)')
  ok(math.abs(g.pos.x) < 5000,
     'robust fit: level centre sits on the cluster, not the outlier')
  local ox, oy = g:toScreenNode(g.nodes[999])
  ok(ox < 0 or oy < 0 or ox > 1000 or oy > 1000,
     'robust fit: the far outlier projects off-screen (edge-indicator territory)')
end

-- 10. Regression: clicking a node centres it and must not drag it -----------
-- The press-edge centres the camera on the node; a same-frame drag used to
-- relocate the node instead (the "centre stopped working" regression).
do
  local root = { hasChildren = function () return true end }
  local fake = {}
  function fake.children ()
    local out = {}
    for i = 1, 20 do
      out[i] = { entity = { id = i, deleted = false }, major = false, cat = 'rock',
                 x = i * 300, y = 0, r = 4 }
    end
    out[21] = { entity = { id = 500, deleted = false }, major = false, cat = 'rock',
                x = 200000, y = 0, r = 4 }
    return out
  end
  function fake.links () return {} end
  function fake.drillable () return false end

  local g = NodeGraph.Create(root, { provider = fake })
  g.x, g.y = 0, 0
  g.getRectGlobal = function () return 0, 0, 1000, 1000 end
  g:seedFromSystem()
  ok(math.abs(select(1, g:toScreenNode(g.nodes[20])) - 500) > 20,
     'click-centre: the node starts well off-centre (so the test is meaningful)')

  -- Drive the real press-edge path with the cursor exactly on the node.
  local far = g.nodes[20]
  local nx, ny = g:toScreenNode(far)
  _G.__input.mouse = { x = nx, y = ny }
  _G.__input.down = true
  g:onInput({ dt = 0.016 })
  _G.__input.down = false
  ok(g.focus == far.id, 'click-centre: the press-edge selected the node under the cursor')
  ok(far.x == 6000 and far.y == 0,
     'click-centre: a plain click does NOT move the node (drag needs cursor motion)')
  local sx, sy = g:toScreenNode(far)
  ok(math.abs(sx - 500) < 1 and math.abs(sy - 500) < 1,
     'click-centre: the clicked node lands at the viewport centre')

  -- The real failure: the click sets a zoom target, and EASING the zoom must
  -- not slide the node out of frame (the camera is world-space, not stored in
  -- the zoom-dependent compressed frame).
  local zsave, tsave = g.zoom, g.targetZoom
  g.zoom = g.targetZoom or g.zoom
  local ezx, ezy = g:toScreenNode(g.nodes[20])
  ok(math.abs(ezx - 500) < 1 and math.abs(ezy - 500) < 1,
     'click-centre: the node stays centred as the click-zoom eases')
  g.zoom, g.targetZoom = zsave, tsave

  -- ...but a genuine drag (press + cursor motion) still relocates the node.
  _G.__input.down = false
  g:onInput({ dt = 0.016 })          -- release frame clears the press state
  g._lastClick = nil                 -- avoid the stub clock's double-click
  local cx2, cy2 = g:toScreenNode(far)
  _G.__input.mouse = { x = cx2, y = cy2 }
  _G.__input.down = true
  g:onInput({ dt = 0.016 })
  _G.__input.mouse = { x = cx2 + 60, y = cy2 }
  g:onInput({ dt = 0.016 })          -- move past the threshold -> drag
  _G.__input.down = false
  g:onInput({ dt = 0.016 })
  ok(far.x ~= 6000, 'drag still works: cursor motion relocates the node')
  ok(g.follow == nil and g.targetZoom == nil,
     'drag: cursor motion pins the view (follow cleared)')
end

-- 11. Representation glyphs: an asteroid field gets a rock cluster, not a box.
do
  local U = require('UI.NodeGraphUtil')
  local function member (i, ship)
    return { id = i, deleted = false,
             getPos = function () return { x = i, y = 0, z = 0 } end,
             hasActions = function () return ship or false end }
  end
  local function zone (n, ship)
    local ch = {}
    for i = 1, n do ch[i] = member(i, ship) end
    return { id = 900, name = 'Rine Field', deleted = false,
             getPos = function () return { x = 0, y = 0, z = 0 } end,
             getChildren = function () return ch end }
  end

  local kind, cnt = U.repKind(zone(6, false))
  ok(kind == 'field' and cnt == 6,
     'repKind: an asteroid field is a field representation (member count)')
  ok(U.repKind(zone(4, false)) == nil, 'repKind: <5 members is not a representation')
  ok(U.repKind(zone(6, true)) == nil, 'repKind: a group of ships is not a field')

  local lines = U.fieldSchematic(7, 6)
  ok(type(lines) == 'table' and #lines > 0 and #lines % 4 == 0,
     'fieldSchematic: returns a flat segment list')
  local again = U.fieldSchematic(7, 6)
  ok(#again == #lines and again[1] == lines[1] and again[#again] == lines[#lines],
     'fieldSchematic: deterministic for a given seed')
  ok(U.fieldSchematic(8, 6)[1] ~= lines[1],
     'fieldSchematic: different seeds give different fields')
  local minx, maxx = 1e9, -1e9
  for i = 1, #lines, 2 do
    if lines[i] < minx then minx = lines[i] end
    if lines[i] > maxx then maxx = lines[i] end
  end
  ok(maxx - minx > 0.5, 'fieldSchematic: rocks scatter across the view (not one blob)')
end

-- 12. Range readings relative to the player -------------------------------
do
  local U = require('UI.NodeGraphUtil')
  local function body (x, y, z)
    return { getPos = function () return { x = x, y = y, z = z } end }
  end
  local d3, plane, dy = U.rangeBetween(body(3, 4, 0), body(0, 0, 0))
  ok(math.abs(plane - 3) < 1e-9 and math.abs(d3 - 5) < 1e-9 and math.abs(dy - 4) < 1e-9,
     'rangeBetween: plane (map), 3D range and vertical components')
  local d0 = U.rangeBetween(body(1, 1, 1), body(1, 1, 1))
  ok(d0 == 0, 'rangeBetween: zero for coincident bodies (the player itself)')
  ok(U.rangeBetween({}, body(0, 0, 0)) == nil, 'rangeBetween: nil when a body has no pos')
end

-- 13. Bearing + combined nav reading (relative to the player's heading) -----
do
  local U = require('UI.NodeGraphUtil')
  -- Facing +X (map east). Target straight ahead -> 0; to +Z -> 90; -Z -> 270.
  ok(math.abs(U.relativeBearing(1, 0, 5, 0) - 0) < 1e-6, 'bearing: dead ahead = 0')
  ok(math.abs(U.relativeBearing(1, 0, 0, 5) - 90) < 1e-6, 'bearing: +Z = starboard 90')
  ok(math.abs(U.relativeBearing(1, 0, 0, -5) - 270) < 1e-6, 'bearing: -Z = port 270')
  ok(math.abs(U.relativeBearing(1, 0, -5, 0) - 180) < 1e-6, 'bearing: astern = 180')
  ok(U.relativeBearing(0, 0, 1, 1) == nil, 'bearing: nil for a degenerate heading')
  ok(U.relativeBearing(1, 0, 0, 0) == nil, 'bearing: nil for a zero offset')
  ok(U.bearingLabel(0) == 'FWD' and U.bearingLabel(90) == 'STBD' and
     U.bearingLabel(180) == 'AFT' and U.bearingLabel(270) == 'PORT' and
     U.bearingLabel(350) == 'FWD', 'bearingLabel: 8-way words (350 wraps to FWD)')

  -- navTo: heading-relative reading between two bodies, nil for self
  local player = { getPos = function () return { x = 0, y = 0, z = 0 } end,
                   getForward = function () return { x = 1, y = 0, z = 0 } end }
  local target = { getPos = function () return { x = 3, y = 4, z = 0 } end }
  local nav = U.navTo(target, player)
  ok(nav and math.abs(nav.plane - 3) < 1e-9 and math.abs(nav.d3 - 5) < 1e-9
     and math.abs(nav.bearing) < 1e-6, 'navTo: plane/3D/bearing to a target')
  ok(U.navTo(player, player) == nil, 'navTo: nil for the player itself')
  ok(U.navTo({}, player) == nil, 'navTo: nil when the target has no position')
end


-- DIAG (temporary)
do
  local root = { hasChildren = function () return true end }
  local fake = {}
  function fake.children ()
    local out = {}
    for i = 1, 8 do
      out[i] = { entity = { id = i, deleted = false }, major = (i <= 3), cat = 'rock',
                 x = (i - 4) * 20000, y = (i % 3) * 8000, r = (i <= 3) and 200 or 5 }
    end
    return out
  end
  function fake.links () return {} end
  function fake.drillable () return false end
  local g = NodeGraph.Create(root, { provider = fake })
  g.x, g.y = 0, 0
  g.getRectGlobal = function () return 0, 0, 1000, 1000 end
  g:seedFromSystem()
  local function log (tag)
    local xs = {}
    for id, n in pairs(g.nodes) do
      local sx, sy = g:toScreenNode(n)
      xs[#xs + 1] = string.format('%d:(%.0f,%.0f)', id, sx, sy)
    end
    table.sort(xs)
    print(string.format('[DIAG] %-22s zoom=%.6f pos=(%.0f,%.0f)', tag, g.zoom, g.pos.x, g.pos.y))
    print('[DIAG]   ' .. table.concat(xs, ' '))
  end
  log('fit')
  for _ = 1, 100 do g:applyScroll(-1, 600, 500) end
  log('out x100')
  for _ = 1, 100 do g:applyScroll(1, 600, 500) end
  log('in x100 (same cursor)')
  for _ = 1, 100 do g:applyScroll(-1, 600, 500) end
  log('out x100 again')
  for _ = 1, 100 do g:applyScroll(1, 950, 120) end
  log('in x100 (edge cursor)')
end

-- 14. Regression: zoom-out then zoom-in must stay bounded -------------------
-- The old screen-space warp inverted to enormous world coordinates at deep
-- zoom-out, flinging the camera to ~1e8 and every node off-screen forever.
do
  local root = { hasChildren = function () return true end }
  local fake = {}
  function fake.children ()
    local out = {}
    for i = 1, 8 do
      out[i] = { entity = { id = i, deleted = false }, major = (i <= 3), cat = 'rock',
                 x = (i - 4) * 20000, y = (i % 3) * 8000, r = (i <= 3) and 200 or 5 }
    end
    return out
  end
  function fake.links () return {} end
  function fake.drillable () return false end
  local g = NodeGraph.Create(root, { provider = fake })
  g.x, g.y = 0, 0
  g.getRectGlobal = function () return 0, 0, 1000, 1000 end
  g:seedFromSystem()
  local fitZoom = g.zoom
  for _ = 1, 200 do g:applyScroll(-1, 600, 500) end
  ok(g.zoom >= fitZoom * 0.3, 'zoom: zoom-out is bounded (cannot collapse past the fit)')
  for _ = 1, 60 do g:applyScroll(1, 600, 500) end
  ok(math.abs(g.pos.x) < 1e6 and math.abs(g.pos.y) < 1e6,
     'zoom: in/out cycle keeps the camera bounded (no warp-inverse blowup)')
  local finite = true
  for _, n in pairs(g.nodes) do
    local sx, sy = g:toScreenNode(n)
    if sx ~= sx or sy ~= sy or math.abs(sx) > 1e9 or math.abs(sy) > 1e9 then finite = false end
  end
  ok(finite, 'zoom: node projections stay finite through a zoom cycle')
end

-- 15. Optional live Holo visual mode -----------------------------------------
do
  local root = { hasChildren = function () return true end }
  local fake = { children = function () return {} end, links = function () return {} end,
    drillable = function () return false end }
  local classic = NodeGraph.Create(root, { provider = fake })
  ok(classic.visualMode == 'classic' and classic.holoView == nil,
    'Holo mode: classic remains the default with no Holo child state')

  local player = { name = 'Player' }
  local commands = { execute = function () return true end }
  local holo = NodeGraph.Create(root, { provider = fake, visualMode = 'holo',
    player = player, commands = commands })
  ok(holo.visualMode == 'holo' and holo.holoView ~= nil and holo.holoInfoPanel ~= nil,
    'Holo mode: live graph constructs the view adapter and info panel')
  ok(holo.holoInfoPanel.player == player and holo.commands == commands,
    'Holo mode: real player and command service are passed through')

  local selected = { id = 7, label = 'Rig', entity = { id = 7 } }
  holo.nodes = { [7] = selected }
  holo.focus = 7
  holo:refreshHoloInfo()
  ok(holo.holoInfoPanel.subject == selected,
    'Holo mode: live selection opens the shared info panel')

  local classicDraws, holoDraws = 0, 0
  holo.drawClassic = function () classicDraws = classicDraws + 1 end
  holo.holoView.draw = function () holoDraws = holoDraws + 1 end
  holo:onDraw(nil, nil)
  ok(holoDraws == 1 and classicDraws == 0,
    'Holo mode: onDraw routes exclusively through the Holo view')

  local holoHit = { id = 'holo-hit' }
  holo.holoView.nodeAt = function () return holoHit end
  holo.nodes = { [1] = { id = 1, major = true, cat = 'station', x = 0, y = 0, r = 10 } }
  holo.x, holo.y = 0, 0
  holo.getRectGlobal = function () return 0, 0, 1000, 1000 end
  _G.__input.mouse = { x = 500, y = 500 }
  ok(holo:nodeAt(500, 500) == holoHit,
    'Holo mode: node hit-testing delegates to the visual layout adapter')
  holo:onInput({ dt = 0.016 })
  ok(holo.holoHoveredId == 'holo-hit',
    'Holo input tracks the hovered node (hot beams, labels, tooltips)')
  holo.holoView.nodeAt = function () return nil end
  holo:onInput({ dt = 0.016 })
  ok(holo.holoHoveredId == nil, 'Holo hover clears when the cursor leaves a node')
  local pops = 0
  local realDrillOut = holo.drillOut
  holo.drillOut = function () pops = pops + 1; return true end
  _G.__input.pressed[Button.Keyboard.Backtick] = true
  holo:onInput({ dt = 0.016 })
  _G.__input.pressed[Button.Keyboard.Backtick] = nil
  holo.drillOut = realDrillOut
  ok(pops == 1, 'one Backtick press pops exactly one level')

  holo.galaxyLevel, holo.stack = false, {}
  holo:onEnable()
  ok(holo.galaxyLevel == false,
    'Holo mode: opening the map stays in the current sector')
  holo.galaxyLevel, holo._fitted = true, true
  holo._restore = { zoom = 9, pos = { x = 12, y = 34 } }
  holo._restoreFocus = 7
  holo:onEnable()
  ok(holo.galaxyLevel == false and holo._fitted == false,
    'Holo mode: reopening F10 leaves the galaxy and refits the current sector')
  ok(holo._restore == nil and holo._restoreFocus == nil and holo.targetZoom == nil,
    'Holo mode: reopening clears stale drill camera and selection restore')
  ok(holo:drillOut() == true and holo.galaxyLevel == true,
    'Holo mode: backing out of the sector enters the galaxy')
  classic.galaxyLevel, classic.stack = false, {}
  ok(classic:drillOut() == false and classic.galaxyLevel == false,
    'classic mode: empty-sector back behavior is unchanged')
  classic.provider.resolveContext = function () return { isSectorContext = true } end
  classic.provider.drillable = function () return true end
  ok(classic:tryDrill({ id = 'sector:1', cat = 'sector', contextId = 'sector:1',
    drillable = true }) == false,
    'classic mode: entity-less sector drill behavior remains unchanged')
end

-- 16. Holo constellation camera and selection -------------------------------
do
  local shipEntity = { id = 1001 }
  local stationEntity = { id = 1002 }
  local root = { hasChildren = function () return true end }
  local fake = {
    children = function ()
      return {
        { entity = shipEntity, major = false, cat = 'ship', x = 0, y = 0, r = 10 },
        { entity = stationEntity, major = true, cat = 'station', x = 1000000, y = -1000000, r = 20 },
      }
    end,
    links = function () return {} end,
    drillable = function () return false end,
  }
  local g = NodeGraph.Create(root, { provider = fake, visualMode = 'holo',
    focusEntity = shipEntity })
  g.x, g.y = 0, 0
  g.getRectGlobal = function () return 0, 0, 1000, 800 end
  g:seedFromSystem()
  ok(g.pos.x == 0 and g.pos.y == 0 and g.zoom == 1 and g._zFit == 1,
    'Holo seed uses constellation camera units instead of world-space fit',
    string.format('%.3f,%.3f zoom %.6f', g.pos.x, g.pos.y, g.zoom))
  ok(g.nodes[stationEntity.id].x == 1000000
    and g.nodes[stationEntity.id].y == -1000000,
    'Holo layout leaves live world coordinates untouched')

  local zoomCalls, zoomFactor = 0, nil
  g.holoView.zoomAt = function (_, graph, mx, my, factor)
    zoomCalls, zoomFactor = zoomCalls + 1, factor
    graph.zoom = 2
    return true
  end
  g:applyScroll(2, 500, 400)
  ok(zoomCalls == 1 and math.abs(zoomFactor - math.exp(0.2)) < 1e-9,
    'Holo wheel input delegates to exact cursor-anchored camera zoom')

  local station = g.nodes[stationEntity.id]
  g.holoView.nodeAt = function () return station end
  g.holoView.getLayoutPosition = function () return { x = 0, y = -170, z = 0 } end
  g.pos.x, g.pos.y, g.zoom = 0, 0, 1
  _G.__input.mouse = { x = 500, y = 500 }
  _G.__input.down = true
  g:onInput({ dt = 0.016 })
  ok(g.focus == station.id and g.pos.x == 0 and g.pos.y == 0
    and g.follow == nil and g.targetZoom == nil,
    'Holo click selects without re-centring the camera')

  _G.__input.mouse = { x = 560, y = 500 }
  g:onInput({ dt = 0.016 })
  _G.__input.down = false
  g:onInput({ dt = 0.016 })
  ok(station.x == 1000000 and station.y == -1000000 and not station.manual,
    'Holo selection drag does not relocate live world entities')

  local panGraph = NodeGraph.Create(root, { provider = fake, visualMode = 'holo' })
  panGraph.x, panGraph.y = 0, 0
  panGraph.getRectGlobal = function () return 0, 0, 1000, 800 end
  local panCalls = 0
  panGraph.holoView.pan = function () panCalls = panCalls + 1; return true end
  _G.__input.mouse = { x = 500, y = 400 }
  _G.__input.down = true
  panGraph:onInput({ dt = 0.016 })
  _G.__input.mouse = { x = 560, y = 430 }
  panGraph:onInput({ dt = 0.016 })
  _G.__input.down = false
  panGraph:onInput({ dt = 0.016 })
  ok(panCalls == 1, 'Holo empty-space drag delegates to the demo tilt-aware camera pan')

  local parentGraph = NodeGraph.Create(root, { provider = fake, visualMode = 'holo' })
  parentGraph.x, parentGraph.y = 0, 0
  parentGraph.getRectGlobal = function () return 0, 0, 1000, 800 end
  parentGraph.context = stationEntity
  parentGraph.stack = { { context = root, camera = { zoom = 1, pos = { x = 0, y = 0 } } } }
  parentGraph.holoView.nodeAt = function () return { id = '__parent', isParent = true } end
  _G.__input.mouse = { x = 500, y = 500 }
  _G.__input.down = true
  local parentOk = pcall(function () parentGraph:onInput({ dt = 0.016 }) end)
  _G.__input.down = false
  ok(parentOk and #parentGraph.stack == 0 and parentGraph.context == root,
    'Holo parent breadcrumb click drills back safely')

  local playerGraph = NodeGraph.Create(root, { provider = fake, visualMode = 'holo',
    focusEntity = shipEntity })
  playerGraph.nodes = { [shipEntity.id] = { id = shipEntity.id, entity = shipEntity,
    major = false, cat = 'ship', x = 999, y = 888, r = 10 } }
  playerGraph.pos = Vec2f(999, 888)
  playerGraph:centerOnPlayer()
  ok(playerGraph.focus == shipEntity.id and playerGraph.pos.x == 0
    and playerGraph.pos.y == 0 and playerGraph.follow == nil,
    'Holo Home centres on the constellation player anchor')
end

-- 17. Provider-owned virtual sector contexts ---------------------------------
do
  local universe = { label = 'Universe', hasChildren = function () return true end }
  local sector = { id = 'sector:5', label = 'Seeded Sector', layout = 'cardinal',
    isSectorContext = true, hasChildren = function () return true end }
  local fake = {
    children = function () return {} end,
    links = function () return {} end,
    drillable = function (ctx) return ctx == sector end,
    resolveContext = function (id) return id == 'sector:5' and sector or nil end,
  }
  local g = NodeGraph.Create(universe, { provider = fake, visualMode = 'holo' })
  g.galaxyLevel, g._fitted = true, true
  local node = { id = 'sector:5', cat = 'sector', contextId = 'sector:5', drillable = true }
  local pushed = g:tryDrill(node)
  ok(pushed ~= nil and g.context == sector and g.galaxyLevel == false
    and #g.stack == 1 and g.stack[1].context == universe,
    'sector node drills into its provider-owned virtual context')
  ok(g.stack[1].contextLabel == 'Universe',
    'sector drill stack retains a display label for the galaxy breadcrumb')
  ok(g:drillOut() == true and g.context == universe and g.galaxyLevel == true,
    'Back restores the galaxy level and universe context')

  local clickGraph = NodeGraph.Create(universe, { provider = fake, visualMode = 'holo' })
  clickGraph.galaxyLevel = true
  clickGraph.nodes = { ['sector:5'] = node }
  clickGraph.x, clickGraph.y = 0, 0
  clickGraph.getRectGlobal = function () return 0, 0, 1000, 800 end
  clickGraph.holoView.nodeAt = function () return node end
  clickGraph.holoView.getLayoutPosition = function () return { x = 0, y = 0, z = 0 } end
  _G.__input.mouse = { x = 500, y = 400 }
  _G.__input.down = true
  clickGraph:onInput({ dt = 0.016 })
  _G.__input.down = false
  clickGraph:onInput({ dt = 0.016 })
  _G.__input.down = true
  clickGraph:onInput({ dt = 0.016 })
  _G.__input.down = false
  ok(clickGraph.context == sector and clickGraph.galaxyLevel == false and #clickGraph.stack == 1,
    'real Holo double-click input drills into a galaxy sector')

  local live = { live = true }
  local currentGraph = NodeGraph.Create(live, { provider = {
    children = function () return {} end, links = function () return {} end,
    drillable = function () return true end,
    resolveContext = function () return live end,
  }, visualMode = 'holo' })
  currentGraph.galaxyLevel = true
  local currentPushed = currentGraph:tryDrill({ id = 'sector:0', cat = 'sector',
    contextId = 'sector:0', drillable = true })
  ok(currentPushed and currentGraph.context == live and currentGraph.galaxyLevel == false,
    'current sector can be opened from the galaxy even though its live context is already loaded')

  currentGraph.stack = { { context = live, camera = { zoom = 1, pos = { x = 0, y = 0 } },
    galaxyLevel = true } }
  local levelOk = pcall(function () currentGraph:setGalaxyLevel(true) end)
  ok(levelOk and currentGraph.galaxyLevel == true and #currentGraph.stack == 0
    and currentGraph.context == live and currentGraph._fitted == false,
    'V level changes clear stale remote-sector context and drill state')
end

-- 17. A drill that seeds only its own context backs out instead of blank -----
do
  local root = { hasChildren = function () return true end }
  local empty = { id = 'empty', name = 'Empty', isContext = true,
    getName = function () return 'Empty' end,
    hasChildren = function () return true end }
  local gone = { id = 'gone', isContext = true,
    hasChildren = function () return true end }
  local fake = {
    children = function (ctx)
      if ctx == gone then return {} end
      local e = ctx == root and root or empty
      return { { entity = e, major = true, cat = 'station',
        x = 0, y = 0, r = 10, context = true } }
    end,
    links = function () return {} end,
    drillable = function (e) return e == empty or e == gone end,
  }
  local g = NodeGraph.Create(root, { provider = fake, visualMode = 'holo' })
  g.x, g.y = 0, 0
  g.getRectGlobal = function () return 0, 0, 1000, 800 end
  g:seedFromSystem()
  ok(g:drillInto(empty) ~= false, 'blank-level: a drillable context opens')
  g:seedFromSystem()
  ok(#g.stack == 0 and g.context == root,
    'blank-level: a level with nothing but its context steps back out')
  ok(g:drillInto(gone) ~= false, 'blank-level: an empty context still opens')
  g:seedFromSystem()
  ok(#g.stack == 0 and g.context == root,
    'blank-level: a context that seeds nothing steps back out')
end

-- 18. Holo fit eases in and yields to user input ------------------------------
do
  local root = { hasChildren = function () return true end }
  local fake = {
    children = function () return {
      { id = 'root:1', entity = root, major = true, cat = 'station', x = 100, y = 0, r = 10 } }
    end,
    links = function () return {} end,
    drillable = function () return false end,
  }
  local g = NodeGraph.Create(root, { provider = fake, visualMode = 'holo' })
  g.x, g.y = 0, 0
  g.getRectGlobal = function () return 0, 0, 1000, 800 end
  g.pos.x, g.pos.y, g.zoom = 400, 200, 2
  g._fitted = false
  g:seedFromSystem()
  ok(g._fitEase ~= nil and g.pos.x == 400,
    'fit easing: a new level starts from the previous camera (ease='
      .. tostring(g._fitEase ~= nil) .. ' pos=' .. tostring(g.pos.x) .. ')')
  for _ = 1, 24 do g:onUpdate({ dt = 0.016 }) end
  ok(g._fitEase == nil and math.abs(g.pos.x) < 1e-6 and math.abs(g.zoom - 1) < 1e-6,
    'fit easing: the camera settles on the fit')
  g.pos.x, g.pos.y, g.zoom = 400, 200, 2
  g._fitted = false
  g:seedFromSystem()
  _G.__input.down = true
  g:onInput({ dt = 0.016 })
  _G.__input.down = false
  ok(g._fitEase == nil, 'fit easing: camera input takes over immediately')
end

print(string.format('\n[NodeGraph] %d checks, %d failure(s)', checks, failures))
os.exit(failures == 0 and 0 or 1)
