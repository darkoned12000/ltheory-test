#!/usr/bin/env luajit
-- Ship View provider contracts: systems, modules, status, drill contexts,
-- and the read-only guarantee.

local src = debug.getinfo(1, 'S').source:match('^@(.+)$') or '.'
if src:sub(1, 1) ~= '/' then src = (io.popen('pwd'):read('*l') or '.') .. '/' .. src end
local root = src:gsub('/tools/validate_ship_provider%.lua$', '')
if root == src then root = '.' end
package.path = root .. '/script/?.lua;' .. package.path

local failures, checks = 0, 0
local function check (name, ok, detail)
  checks = checks + 1
  if ok then print('ok   - ' .. name .. (detail and ('  -- ' .. tostring(detail)) or ''))
  else failures = failures + 1; print('FAIL - ' .. name .. (detail and ('  -- ' .. tostring(detail)) or '')) end
end
local function finish ()
  if failures == 0 then print(string.format('ship provider: %d checks passed', checks)); os.exit(0) end
  print(string.format('ship provider: %d/%d checks failed', failures, checks)); os.exit(1)
end

function class (ctor)
  local cls = {}; cls.__index = cls
  return setmetatable(cls, { __call = function (T, ...)
    local self = setmetatable({}, T); if ctor then ctor(self, ...) end; return self
  end })
end
function insert (t, value) t[#t + 1] = value end

local loaded, ShipProvider = pcall(require, 'UI.ShipProvider')
check('ShipProvider module loads', loaded, ShipProvider)
if not loaded then finish() end
local ShipEquipment = require('Game.ShipEquipment')

local turret = { id = 'turret_1', equipmentId = 'turret-mk2',
  hasHealth = function () return true end,
  healthMax = 100, getHealth = function () return 50 end }
ShipEquipment.Apply(turret, 'turret-mk2')
local thruster = { id = 'thruster_1', equipmentId = 'thruster-mk1' }
require('Game.Content')
local Item = require('Game.Item')
local ship = {
  id = 'ship_1',
  sockets = {
    { type = 'Turret', pos = { x = 10, y = 2, z = -4 }, child = turret },
    { type = 'Thruster', pos = { x = -8, y = 0, z = 3 }, child = thruster },
    { type = 'Turret', pos = { x = 0, y = 1, z = 8 }, child = nil },
  },
  inventory = { [Item.Iron] = 10, [Item.Gold] = 2, [Item.MachineParts] = 1 },
  inventoryCapacity = 100,
  inventoryFree = 52,
  hasInventory = function () return true end,
  getInventory = function (self) return self.inventory end,
  getInventoryCapacity = function (self) return self.inventoryCapacity end,
  getInventoryFree = function (self) return self.inventoryFree end,
  hasHealth = function () return true end,
  health = 900, healthMax = 1000, getHealth = function (self) return self.health end,
  hasShield = function () return true end,
  shield = 400, getShield = function (self) return self.shield end, getShieldMax = function () return 500 end,
  hasCharge = function () return true end,
  getCharge = function () return 60 end, getChargeMax = function () return 100 end,
  getRadius = function () return 80 end,
  getTopSpeed = function () return 321 end,
  getRegistryName = function () return 'Test Hull' end,
  getSockets = function (self) return self.sockets end,
}
local player = {
  getControlling = function () return ship end,
  getPrimaryShip = function () return ship end,
}
local provider = ShipProvider.Create(player)
local rootCtx = provider.rootContext()
check('root context is a virtual drillable context',
  rootCtx and rootCtx.hasChildren() == true and rootCtx.label == 'Ship')

local top = provider.children(rootCtx, true)
check('ship root exposes systems, status and inventory', #top == 3
  and top[1].id == 'ship:systems' and top[2].id == 'ship:status'
  and top[3].id == 'ship:inventory' and top[1].drillable == true)

local systems = provider.contexts['ship:systems']
local units = provider.children(systems, false)
check('systems context seeds hull, modules and empty hardpoints', #units == 4)
-- children() returns the provider's scratch table: snapshot what we need
-- before another context call reuses it.
local systemsById = {}
for i = 1, #units do systemsById[units[i].id] = units[i] end
local hull = units[1]
check('hull node carries the ship entity and an authoritative info card',
  hull.id == 'ship:hull' and hull.entity == ship
    and hull.info.authoritative == true
    and hull.info.preview.kind == 'mesh' and hull.info.preview.entity == ship)
local module = units[2]
check('module nodes use socket positions as their hull schematic',
  module.id == 'module:turret_1' and module.layoutX == 10
    and module.layoutY == -4 and module.layoutZ == 2,
  string.format('%s at %.1f,%.1f,%.1f', module.id, module.layoutX, module.layoutY, module.layoutZ))
check('module nodes show the canonical equipment name and tier',
  module.label == 'Pulse Turret Mk II'
    and module.info.stats[1].label == 'Tier' and module.info.stats[1].value == '2')
check('empty sockets are minor, labeled hardpoints',
  units[4].cat == 'socket' and units[4].major == false
    and units[4].label:find('Empty', 1, true) ~= nil)

local socketsBefore, childBefore = #ship.sockets, ship.sockets[1].child
provider.children(systems, false)
check('provider is read-only: it never mutates the ship',
  #ship.sockets == socketsBefore and ship.sockets[1].child == childBefore)

local status = provider.contexts['ship:status']
local stats = provider.children(status, false)
local byId = {}
for i = 1, #stats do byId[stats[i].id] = stats[i] end
check('status exposes hull, shield, capacitor, DPS, thrust and speed',
  byId['stat:hull'] and byId['stat:shield'] and byId['stat:charge']
    and byId['stat:dps'] and byId['stat:thrust'] and byId['stat:speed'])
check('top speed reads the real ship getter', byId['stat:speed'].info.stats[1].value == '321')
check('weapon DPS is summed from the installed turrets',
  byId['stat:dps'].info.stats[1].value == '600.0',
  byId['stat:dps'].info.stats[1].value)

local inventory = provider.contexts['ship:inventory']
local invUnits = provider.children(inventory, false)
local groups, capacity = {}, nil
for i = 1, #invUnits do
  local u = invUnits[i]
  if u.cat == 'cargoGroup' then groups[u.contextId] = u
  elseif u.id == 'cargo:capacity' then capacity = u end
end
check('inventory groups cargo by commodity type and shows the hold',
  groups['ship:inventory:Raw'] ~= nil and groups['ship:inventory:Refined'] ~= nil
    and groups['ship:inventory:Gas'] == nil and capacity ~= nil)
check('cargo capacity reads the real inventory mass',
  capacity.info.stats[1].value == '48' and capacity.info.stats[2].value == '100'
    and capacity.info.stats[3].value == '52')
local rawCtx = provider.contexts['ship:inventory:Raw']
local rawItems = provider.children(rawCtx, false)
check('a cargo group lists only its own stacks', #rawItems == 2
  and rawItems[1].cat == 'cargo' and rawItems[1].count > 0)
check('cargo stacks show count, mass and energy',
  rawItems[1].info.stats[1].label == 'Count'
    and rawItems[1].info.stats[3].label == 'Total mass')

local function isColor (c, r, g, b)
  return c ~= nil and math.abs(c.r - r) < 1e-6 and math.abs(c.g - g) < 1e-6
    and math.abs(c.b - b) < 1e-6
end
local function severity (hull, shield, module)
  ship.health, ship.shield, turret.health = hull, shield, module
  return provider.overall(ship), provider.severityColor(ship)
end
local _, c = severity(900, 500, 100)
check('overall damage is green above 75%', isColor(c, 0.35, 0.95, 0.55))
local _, c2 = severity(700, 500, 100)
check('overall damage is yellow from 50-75%', isColor(c2, 1.00, 0.85, 0.30))
local _, c3 = severity(400, 500, 100)
check('overall damage is orange from 25-50%', isColor(c3, 1.00, 0.55, 0.20))
local _, c4 = severity(200, 500, 100)
check('overall damage is red below 25%', isColor(c4, 1.00, 0.25, 0.30))
local value, cm = severity(900, 500, 50)
check('damaged modules roll into the overall indicator',
  math.abs(value - 0.5) < 1e-6 and isColor(cm, 1.00, 0.85, 0.30))
local statusTop = provider.children(rootCtx, true)
check('the Status node carries the overall damage color',
  isColor(statusTop[2].color, 1.00, 0.85, 0.30))
ship.health, ship.shield, turret.health = 900, 400, 50
local moduleNode = systemsById['module:turret_1']
local thrusterNode = systemsById['module:thruster_1']
check('modules carry their socket-type color',
  moduleNode.color and moduleNode.color.r > moduleNode.color.g
    and thrusterNode.color and thrusterNode.color.g > thrusterNode.color.r)

local rootLinks = provider.links(rootCtx, { ['ship:systems'] = top[1],
  ['ship:status'] = top[2], ['ship:inventory'] = top[3] })
check('root links the hub to every context', #rootLinks == 3
  and rootLinks[1].a == '__hub' and rootLinks[3].b == 'ship:inventory', tostring(#rootLinks))
local moduleLinks = provider.links(systems, systemsById)
local linked = {}
for i = 1, #moduleLinks do linked[moduleLinks[i].b] = moduleLinks[i].a end
check('module links attach to the hull, never to empty sockets', #moduleLinks == 2
  and linked['module:turret_1'] == 'ship:hull'
  and linked['module:thruster_1'] == 'ship:hull',
  tostring(#moduleLinks) .. ' links')

check('virtual contexts are drillable and resolvable',
  provider.drillable(systems) == true
    and provider.resolveContext('ship:systems') == systems)
check('a physical module is not a drill context', provider.drillable(turret) == false)

local categories, palette = provider.categories(), provider.palette()
check('provider declares its categories and colors',
  #categories == 5 and palette.module ~= nil and palette.hull ~= nil
    and palette.stat ~= nil)

player.getControlling = function () return nil end
player.getPrimaryShip = function () return nil end
local empty = provider.children(systems, false)
check('a missing controlling ship seeds no stale nodes', #empty == 0)

finish()
