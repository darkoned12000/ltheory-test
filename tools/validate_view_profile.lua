#!/usr/bin/env luajit
-- View-profile contracts: filter schema, category mapping, Holo adapter hooks.
-- Pure Lua, no engine stubs: a profile is data plus functions.

local src = debug.getinfo(1, 'S').source:match('^@(.+)$') or '.'
if src:sub(1, 1) ~= '/' then src = (io.popen('pwd'):read('*l') or '.') .. '/' .. src end
local root = src:gsub('/tools/validate_view_profile%.lua$', '')
if root == src then root = '.' end
package.path = root .. '/script/?.lua;' .. package.path

local failures, checks = 0, 0
local function check (name, ok, detail)
  checks = checks + 1
  if ok then print('ok   - ' .. name .. (detail and ('  -- ' .. tostring(detail)) or ''))
  else failures = failures + 1; print('FAIL - ' .. name .. (detail and ('  -- ' .. tostring(detail)) or '')) end
end
local function finish ()
  if failures == 0 then print(string.format('view profile: %d checks passed', checks)); os.exit(0) end
  print(string.format('view profile: %d/%d checks failed', failures, checks)); os.exit(1)
end

local loaded, ViewProfile = pcall(require, 'UI.ViewProfile')
check('ViewProfile module loads', loaded, ViewProfile)
if not loaded then finish() end

local map = ViewProfile.Map()
check('map profile keeps the four legacy filters on F1-F4',
  #map.filters == 4 and map.filters[1].id == 'ships' and map.filters[2].id == 'rocks'
    and map.filters[3].id == 'places' and map.filters[4].id == 'routes'
    and map.filters[1].key == 'F1' and map.filters[4].key == 'F4')
check('map profile keeps routes as the edge filter', map.edgeFilter == 'routes')

local filters = ViewProfile.defaultFilter(map)
check('every map filter defaults on',
  filters.ships and filters.rocks and filters.places and filters.routes)
filters.rocks = false
check('rock category follows the rocks filter',
  ViewProfile.hiddenFor(map, filters, 'rock') == true)
check('place category follows the places filter',
  ViewProfile.hiddenFor(map, filters, 'station') == false)
local plain = ViewProfile.Logical()
check('a profile with no category mapping never hides a node',
  ViewProfile.hiddenFor(plain, {}, 'anything') == false)
check('filter tables are per-instance, not shared',
  ViewProfile.defaultFilter(map).ships == true)

local owner = { isHidden = function (_, n) return n.hidden == true end, focusEntity = nil }
check('map include sends rocks to the field',
  map:include(owner, { id = 1, cat = 'rock' }) == 'field')
check('map include promotes major places',
  map:include(owner, { id = 2, cat = 'station', major = true }) == 'graph')
check('map include promotes ships',
  map:include(owner, { id = 3, cat = 'ship' }) == 'graph')
check('map include drops minor non-ships',
  map:include(owner, { id = 4, cat = 'station' }) == nil)
check('map include drops hidden nodes',
  map:include({ isHidden = function () return true end }, { id = 5, cat = 'ship' }) == nil)

local ctx = { label = 'Sector', name = 'Sector' }
local state = { context = ctx, system = ctx, galaxyLevel = false,
  regionState = { hub = { x = 1, y = 2, z = 3 }, radius = 60000,
    sectorName = 'Named Sector', sectors = { [1] = { center = { x = 10, y = 20, z = 30 } } },
    sectorIndex = 0 } }
check('map hub label uses the seeded sector name', map:contextLabel(state) == 'Named Sector')
check('map extent uses the sector radius', map:extent(state) == 60000)
local origin = map:origin(state)
check('map origin is the region hub', origin.x == 1 and origin.y == 2 and origin.z == 3)
state.galaxyLevel = true
check('galaxy origin is the current sector centre', map:origin(state).x == 10)
check('galaxy has no hub node', map:makesHub(state) == false)
state.galaxyLevel = false
check('sector has a hub node', map:makesHub(state) == true)
check('map draws a minor field', map:allowsField(state) == true)

local logical = ViewProfile.Logical({ layout = 'cardinal' })
check('logical profile has no sector filters', #logical.filters == 0)
check('logical profile honours the context layout',
  logical:contextLayout({ context = { layout = 'cardinal' } }) == 'cardinal')
check('logical profile has no field by default', logical:allowsField({}) == false)
check('logical profile still provides a hub', logical:makesHub({}) == true)

local custom = ViewProfile.Create({ id = 'custom',
  contextKey = function () return 'custom-key' end })
check('profile hooks override defaults', custom:contextKey({}) == 'custom-key')
check('missing hooks fall back to generic adapter behavior',
  custom:makesHub({}) == true and type(custom.include) == 'function')

local painted = ViewProfile.Create({
  categories = { { id = 'cargo', label = 'Cargo', shape = 'dot' } },
  palette = { cargo = { r = 1, g = 0.5, b = 0.25 } },
})
check('palette and shape resolve by category',
  ViewProfile.color(painted, 'cargo').r == 1
    and ViewProfile.shape(painted, 'cargo') == 'dot')

local shipProfile = ViewProfile.Ship()
local hullVis = { isShip = true }
shipProfile.decorate({}, hullVis, { cat = 'hull' })
check('ship profile decorates the hull as a planet body',
  hullVis.isShip == false and hullVis.shape == 'planet')
check('ship profile is compact and translucent',
  shipProfile.viewScale ~= nil and shipProfile.backgroundAlpha ~= nil
    and shipProfile.viewScale < 1 and shipProfile.backgroundAlpha < 1)
check('ship profile presents a titled instrument',
  shipProfile.title == 'Ship Informational View' and shipProfile.showTitle == true)
check('each view has its own accent and legend policy',
  shipProfile.accent ~= nil and shipProfile.showLegend == true
    and ViewProfile.Interaction().accent.r > shipProfile.accent.r
    and ViewProfile.Map().showLegend == false)
check('a node can name its own filter',
  ViewProfile.hiddenFor(shipProfile, { inventory = false }, 'system',
    { filter = 'inventory' }) == true
  and ViewProfile.hiddenFor(shipProfile, { inventory = false }, 'system',
    { filter = 'systems' }) == false)
check('the Tab layout overrides the context layout',
  shipProfile:contextLayout({ holoLayout = 'spiral', context = { layout = 'spatial' } })
    == 'spiral'
  and shipProfile:contextLayout({ context = { layout = 'spatial' } }) == 'spatial')

finish()
