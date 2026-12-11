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
local Cargo = require('Game.Cargo')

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
check('ship root exposes systems, status, inventory, character, relations and assets', #top == 6
  and top[1].id == 'ship:systems' and top[2].id == 'ship:status'
  and top[3].id == 'ship:inventory' and top[4].id == 'ship:character'
  and top[5].id == 'ship:relations' and top[6].id == 'ship:assets'
  and top[1].drillable == true)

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

-- Phase 2: item detail, character, relations and assets ----------------------
local ironStack
for i = 1, #rawItems do
  if rawItems[i].item == Item.Iron then ironStack = rawItems[i] end
end
check('a cargo stack drills into an item detail context',
  ironStack and ironStack.drillable == true and ironStack.contextId ~= nil
    and provider.resolveContext(ironStack.contextId) ~= nil,
  ironStack and ironStack.contextId)
local itemCtx = provider.resolveContext(ironStack.contextId)
local itemUnits = provider.children(itemCtx, false)
local itemById = {}
for i = 1, #itemUnits do itemById[itemUnits[i].id] = itemUnits[i] end
check('item detail shows count, mass, energy and anchor value',
  itemById['item:count'] and itemById['item:count'].info.stats[1].value == '10'
    and itemById['item:mass'] and itemById['item:energy']
    and itemById['item:price']
    and itemById['item:price'].info.stats[1].value == '6 cr',
  itemById['item:count'] and itemById['item:count'].info.stats[1].value)
ship.inventory[Item.Iron] = 4
local afterUnits = provider.children(itemCtx, false)
local afterCount
for i = 1, #afterUnits do
  if afterUnits[i].id == 'item:count' then afterCount = afterUnits[i].info.stats[1].value end
end
check('item detail follows live cargo changes', afterCount == '4', afterCount)
ship.inventory[Item.Iron] = 10
local used, capacity, free = Cargo.Summary(ship)
local invUnits2 = provider.children(provider.contexts['ship:inventory'], false)
local capUnit = invUnits2[#invUnits2]
check('cargo summary matches Cargo.Summary',
  capUnit.info.stats[1].value == string.format('%.0f', used)
    and capUnit.info.stats[2].value == string.format('%.0f', capacity)
    and capUnit.info.stats[3].value == string.format('%.0f', free),
  capUnit.info.stats[1].value .. '/' .. capUnit.info.stats[2].value)

ship.credits = 12400
ship.hasCredits = function (self, n) return (self.credits or 0) >= (n or 0) end
ship.getCredits = function (self) return self.credits or 0 end
local characterUnits = provider.children(provider.contexts['ship:character'], false)
local credits = characterUnits[1]
check('credits read the unified wallet balance',
  credits.id == 'credit:balance'
    and credits.info.stats[1].value == '12,400 cr'
    and credits.info.stats[2].value == 'Credits component', credits.info.stats[1].value)

player.organization = 'Traders Guild'
player.organizationStanding = { ['Traders Guild'] = 12, ['Pirates'] = -30 }
player.getOrganization = function (self) return self.organization end
player.getOrganizationStanding = function (self, id)
  return self.organizationStanding[id] or 0
end
local relationsUnits = provider.children(provider.contexts['ship:relations'], false)
local orgById = {}
for i = 1, #relationsUnits do orgById[relationsUnits[i].id] = relationsUnits[i] end
check('organisation standing reads the real Player fields',
  orgById['org:Traders Guild'] and orgById['org:Traders Guild'].info.stats[1].value == '+12'
    and orgById['org:Pirates'] and orgById['org:Pirates'].info.stats[1].value == '-30'
    and orgById['org:Traders Guild'].color.g > orgById['org:Traders Guild'].color.r,
  orgById['org:Traders Guild'] and orgById['org:Traders Guild'].label)

local contactA = { id = 'npc:a' }
local contactB = { id = 'npc:b' }
player.dispositions = { [contactA] = 0.8, [contactB] = -0.7 }
relationsUnits = provider.children(provider.contexts['ship:relations'], false)
local summary
for i = 1, #relationsUnits do
  if relationsUnits[i].id == 'disposition:summary' then summary = relationsUnits[i] end
end
check('dispositions summary counts real Player dispositions',
  summary and summary.label == 'Dispositions (2)' and summary.drillable == true
    and summary.info.stats[3].value == '1 / 1',
  summary and summary.info.stats[2].value)
local dispCtx = provider.resolveContext(summary.contextId)
local dispUnits = provider.children(dispCtx, false)
check('dispositions drill into the contact list with attitudes',
  #dispUnits == 2 and dispUnits[1].info.subtitle ~= dispUnits[2].info.subtitle
    and dispUnits[1].info.stats[2].value ~= 'Neutral',
  tostring(#dispUnits))

local assetShip = { id = 'asset_1', typeName = 'Fighter',
  getRegistryName = function () return 'Fleet One' end,
  getPos = function () return { x = 100, y = 0, z = 0 } end,
  isAlive = function () return true end }
ship.getPos = function () return { x = 0, y = 0, z = 0 } end
ship.getForward = function () return { x = 1, y = 0, z = 0 } end
player.iterAssets = function ()
  local done = false
  return function ()
    if done then return nil end
    done = true
    return assetShip
  end
end
local assetUnits = provider.children(provider.contexts['ship:assets'], false)
check('assets list mirrors Player:iterAssets with type, status and bearing',
  #assetUnits == 1 and assetUnits[1].id == 'asset:asset_1'
    and assetUnits[1].label == 'Fleet One'
    and assetUnits[1].info.stats[1].value == 'Fighter'
    and assetUnits[1].info.stats[2].value == 'Operational'
    and assetUnits[1].info.stats[4].value == 'FWD',
  assetUnits[1] and assetUnits[1].info.stats[4] and assetUnits[1].info.stats[4].value)
player.iterAssets = function () return function () return nil end end
assetUnits = provider.children(provider.contexts['ship:assets'], false)
check('an empty asset list still reads as a context',
  #assetUnits == 1 and assetUnits[1].id == 'asset:none')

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
  ['ship:status'] = top[2], ['ship:inventory'] = top[3],
  ['ship:character'] = top[4], ['ship:relations'] = top[5], ['ship:assets'] = top[6] })
check('root links the hub to every context', #rootLinks == 6
  and rootLinks[1].a == '__hub' and rootLinks[6].b == 'ship:systems', tostring(#rootLinks))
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
  #categories == 9 and palette.module ~= nil and palette.hull ~= nil
    and palette.stat ~= nil and palette.item ~= nil and palette.credit ~= nil
    and palette.org ~= nil and palette.asset ~= nil)

player.getControlling = function () return nil end
player.getPrimaryShip = function () return nil end
local empty = provider.children(systems, false)
check('a missing controlling ship seeds no stale nodes', #empty == 0)

finish()
