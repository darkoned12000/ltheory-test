#!/usr/bin/env luajit
-- Transaction contracts for the node command router: confirmations, receipts,
-- wallet/inventory invariants, rollback on failure, and dock services.

local src = debug.getinfo(1, 'S').source:match('^@(.+)$') or '.'
if src:sub(1, 1) ~= '/' then src = (io.popen('pwd'):read('*l') or '.') .. '/' .. src end
local root = src:gsub('/tools/validate_transactions%.lua$', '')
if root == src then root = '.' end
package.path = root .. '/script/?.lua;' .. package.path

function class (ctor)
  local cls = {}; cls.__index = cls
  return setmetatable(cls, { __call = function (T, ...)
    local self = setmetatable({}, T); if ctor then ctor(self, ...) end; return self
  end })
end
function insert (t, value) t[#t + 1] = value end

_G.Config = { game = { scanRange = 2000, miningRange = 250, confirmCost = 1000 } }
package.loaded['Game.Targeting'] = {
  IsTargetable = function (e) return e and e.body and not e.deleted end,
  SurfaceGap = function (e) return e.gap or 0 end,
}
package.loaded['Game.Actions.TargetValidity'] = {
  Usable = function (e) return e and e.usable ~= false end,
}
package.loaded['Game.Actions.Repair'] = function (target)
  return { kind = 'Repair', target = target }
end
package.loaded['Game.Actions.Refit'] = function (target, moduleType, opts)
  return { kind = 'Refit', target = target, moduleType = moduleType, opts = opts }
end

local failures, checks = 0, 0
local function check (name, ok, detail)
  checks = checks + 1
  if ok then print('ok   - ' .. name .. (detail and ('  -- ' .. tostring(detail)) or ''))
  else failures = failures + 1; print('FAIL - ' .. name .. (detail and ('  -- ' .. tostring(detail)) or '')) end
end
local function finish ()
  if failures == 0 then print(string.format('transactions: %d checks passed', checks)); os.exit(0) end
  print(string.format('transactions: %d/%d checks failed', failures, checks)); os.exit(1)
end

local Item = require('Game.Item')
require('Game.Content')
local Commands = require('Game.InteractionCommands')

-- A tiny inventory/credits entity. Same method names the real components use,
-- so the router cannot tell the difference.
local function addInventory (e)
  e.inventory = {}
  e.inventoryFree = 100
  e.hasInventory = function () return true end
  e.getItemCount = function (self, item) return self.inventory[item] or 0 end
  e.hasItem = function (self, item, count) return self:getItemCount(item) >= count end
  e.getInventoryFree = function (self) return self.inventoryFree end
  e.addItem = function (self, item, count)
    local mass = count * item:getMass()
    if mass > self.inventoryFree then return false end
    self.inventoryFree = self.inventoryFree - mass
    self.inventory[item] = self:getItemCount(item) + count
    return true
  end
  e.removeItem = function (self, item, count)
    if self:getItemCount(item) < count then return false end
    self.inventoryFree = self.inventoryFree + count * item:getMass()
    self.inventory[item] = self:getItemCount(item) - count
    if self.inventory[item] == 0 then self.inventory[item] = nil end
    return true
  end
end

local function addCredits (e, amount)
  e.credits = amount
  e.hasCredits = function (self, n) return (self.credits or 0) >= (n or 0) end
  e.getCredits = function (self) return self.credits or 0 end
  e.addCredits = function (self, n) self.credits = (self.credits or 0) + n end
  e.removeCredits = function (self, n)
    if (self.credits or 0) < n then return false end
    self.credits = self.credits - n
    return true
  end
end

local market = {
  open = true,
  isOpen = function (self) return self.open end,
  buy = function (_, actor, item, count)
    local unit = 10
    local n = math.min(count, 5, math.floor(actor:getCredits() / unit))
    if n <= 0 then return 0, 0 end
    if not actor:addItem(item, n) then return 0, 0 end
    actor:removeCredits(n * unit)
    return n, n * unit
  end,
  sell = function (_, actor, item, count)
    local unit = 8
    local n = math.min(count, actor:getItemCount(item), 3)
    if n <= 0 then return 0, 0 end
    actor:removeItem(item, n)
    actor:addCredits(n * unit)
    return n, n * unit
  end,
}

local station = {
  body = {}, gap = 0, usable = true, shipyard = true,
  hasDockable = function () return true end,
  hasMarket = function () return true end,
  getMarket = function () return market end,
  addItem = nil,
}
addInventory(station)
addCredits(station, 100000)

local pushed = {}
local ship = {
  id = 'ship_1', body = {}, gap = 0, usable = true, shipKind = 'fighter',
  health = 500, healthMax = 1000, hasHealth = function () return true end,
  sockets = { { type = 'Turret', typeIndex = 1, child = { equipmentId = 'turret-mk1' } } },
  getParent = function () return station end,
  pushAction = function (_, action) pushed[#pushed + 1] = action end,
  getCurrentAction = function () return pushed[#pushed] end,
}
addInventory(ship)
addCredits(ship, 100)

local app = { player = { getControlling = function () return ship end } }
local commands = Commands.Create(app)
local iron = Item.Iron
local node = { interactionTarget = station }
local function count (e, item) return e:getItemCount(item) end

-- Buy ------------------------------------------------------------------------
local ok, why = commands:execute(
  { id = 'buy:' .. iron:getName(), item = iron, count = 3 }, node)
check('a buy moves stock into the hold and credits out of the wallet',
  ok and count(ship, iron) == 3 and ship.credits == 70, why)
check('a successful transaction leaves a receipt',
  commands.receipt and commands.receipt.ok == true
    and commands.receipt.message:find('Bought 3', 1, true) ~= nil,
  commands.receipt and commands.receipt.message)

ship.credits = 0
local held, stationCredits = count(ship, iron), station.credits
ok, why = commands:execute({ id = 'buy:' .. iron:getName(), item = iron, count = 3 }, node)
check('a failed buy changes nothing and says why',
  ok == false and count(ship, iron) == held and ship.credits == 0
    and why:find('Buy failed', 1, true) ~= nil, why)

-- Sell -----------------------------------------------------------------------
ship.credits = 0
ok, why = commands:execute({ id = 'sell:' .. iron:getName(), item = iron, count = 2 }, node)
check('a sell moves cargo out and credits in',
  ok and count(ship, iron) == 1 and ship.credits == 16, why)
ok, why = commands:execute({ id = 'sell:' .. Item.Gold:getName(), item = Item.Gold, count = 5 }, node)
check('a sell with no cargo changes nothing',
  ok == false and count(ship, iron) == 1 and ship.credits == 16, why)

-- Transfer -------------------------------------------------------------------
ok, why = commands:execute({ id = 'transfer', item = iron, count = 1 }, node)
check('a docked transfer moves cargo to the station',
  ok and count(ship, iron) == 0 and count(station, iron) == 1, why)

ship:addItem(iron, 2)
station.inventoryFree = 0
local beforeShip, beforeStation = count(ship, iron), count(station, iron)
ok, why = commands:execute({ id = 'transfer', item = iron, count = 1 }, node)
check('a failed transfer rolls the cargo back (nothing changes)',
  ok == false and count(ship, iron) == beforeShip
    and count(station, iron) == beforeStation, why)

-- Jettison (destructive: confirmed twice) ------------------------------------
local jettison = { id = 'jettison', item = iron, count = 1, dangerous = true }
check('destructive actions require confirmation', commands:needsConfirm(jettison) == true)
local heldBefore = count(ship, iron)
ok, why = commands:execute(jettison, node)
check('an unconfirmed jettison is refused and changes nothing',
  ok == false and count(ship, iron) == heldBefore
    and why:find('Confirm', 1, true) ~= nil, why)
jettison.confirmed = true
ok, why = commands:execute(jettison, node)
check('a confirmed jettison removes exactly the asked units',
  ok and count(ship, iron) == heldBefore - 1, why)

-- Dock services --------------------------------------------------------------
ship.credits = 100000
pushed = {}
local repair = { id = 'repair', label = 'Repair Hull', cost = 5000 }
ok, why = commands:execute(repair, node)
check('a costly repair is refused until confirmed', ok == false and #pushed == 0, why)
repair.confirmed = true
ok, why = commands:execute(repair, node)
check('a confirmed repair pushes the real dock action',
  ok and #pushed == 1 and pushed[1].kind == 'Repair', why)

pushed = {}
local refit = { id = 'refit', label = 'Upgrade Turret', cost = 5400,
  moduleType = 'Turret', equipment = 'turret-mk2' }
ok, why = commands:execute(refit, node)
check('a costly refit is refused until confirmed', ok == false and #pushed == 0, why)
refit.confirmed = true
ok, why = commands:execute(refit, node)
check('a confirmed refit pushes the real dock action',
  ok and #pushed == 1 and pushed[1].kind == 'Refit'
    and pushed[1].opts.equipment == 'turret-mk2', why)

-- A refused action never moves the wallet.
ship.credits = 10
pushed = {}
local expensive = { id = 'repair', label = 'Repair Hull', cost = 5000, confirmed = true }
ok, why = commands:execute(expensive, node)
check('an unaffordable service changes neither wallet nor action stack',
  ok == false and ship.credits == 10 and #pushed == 0, why)

finish()
