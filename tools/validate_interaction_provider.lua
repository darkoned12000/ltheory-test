#!/usr/bin/env luajit
-- Interaction View provider contracts: capability groups, target switching,
-- action badges from the router, and the read-only guarantee.

local src = debug.getinfo(1, 'S').source:match('^@(.+)$') or '.'
if src:sub(1, 1) ~= '/' then src = (io.popen('pwd'):read('*l') or '.') .. '/' .. src end
local root = src:gsub('/tools/validate_interaction_provider%.lua$', '')
if root == src then root = '.' end
package.path = root .. '/script/?.lua;' .. package.path

-- The engine's global class/subclass helpers are not present in a bare
-- luajit run; the modules the provider pulls in (Item and friends) need them.
function class (ctor)
  local cls = {}; cls.__index = cls
  return setmetatable(cls, { __call = function (T, ...)
    local self = setmetatable({}, T); if ctor then ctor(self, ...) end; return self
  end })
end
function insert (t, value) t[#t + 1] = value end

local failures, checks = 0, 0
local function check (name, ok, detail)
  checks = checks + 1
  if ok then print('ok   - ' .. name .. (detail and ('  -- ' .. tostring(detail)) or ''))
  else failures = failures + 1; print('FAIL - ' .. name .. (detail and ('  -- ' .. tostring(detail)) or '')) end
end
local function finish ()
  if failures == 0 then print(string.format('interaction provider: %d checks passed', checks)); os.exit(0) end
  print(string.format('interaction provider: %d/%d checks failed', failures, checks)); os.exit(1)
end

local loaded, InteractionProvider = pcall(require, 'UI.InteractionProvider')
check('InteractionProvider module loads', loaded, InteractionProvider)
if not loaded then finish() end
local Item = require('Game.Item')
require('Game.Content')

local function byId (units)
  local out = {}
  for i = 1, #units do out[units[i].id] = units[i] end
  return out
end

-- The router is the authority for badges; this stub lets the test prove the
-- provider asks it rather than guessing.
local commands
commands = {
  asked = {},
  validate = function (_, action)
    commands.asked[action.id] = true
    if action.id:match('^buy:') or action.id:match('^sell:') then
      return false, 'Dock to trade.'
    end
    if action.id == 'hail' then return false, 'Communications are not available yet.' end
    return true
  end,
  navigation = function () return nil end,
  needsConfirm = function (_, action)
    return action.dangerous == true or (tonumber(action.cost) or 0) >= 100
  end,
}

local station = {
  id = 'station_1', typeName = 'Station',
  getRegistryName = function () return 'Test Station' end,
  getPos = function () return { x = 100, y = 0, z = 0 } end,
  getVelocity = function () return { x = 3, y = 4, z = 0 } end,
  hasHealth = function () return true end, healthMax = 1000,
  getHealth = function () return 800 end,
  hasShield = function () return true end,
  getShield = function () return 100 end, getShieldMax = function () return 200 end,
  hasCharge = function () return true end,
  getCharge = function () return 50 end, getChargeMax = function () return 100 end,
  hasMarket = function () return true end,
  getMarket = function ()
    return {
      isOpen = function () return true end,
      quotes = function ()
        return {
          { item = Item.Iron, bid = 5, ask = 7, bidCount = 10, askCount = 4 },
          { item = Item.Gold, bid = 38, ask = 42, bidCount = 2, askCount = 1 },
        }
      end,
    }
  end,
  hasFactory = function () return true end,
  getFactory = function () return { prods = {} } end,
  hasDockable = function () return true end,
  getDocked = function () return { { id = 'docked_1', typeName = 'Fighter' } } end,
  getChildren = function ()
    return { { id = 'mod_1', typeName = 'Turret' },
      { id = 'mod_2', typeName = 'Generator' } }
  end,
  getOwner = function () return { id = 'owner_1', name = 'Traders Guild' } end,
  getDisposition = function () return 0.8 end,
}
local ship = {
  id = 'ship_1',
  getPos = function () return { x = 0, y = 0, z = 0 } end,
  getForward = function () return { x = 1, y = 0, z = 0 } end,
  getParent = function () return nil end,
  shipKind = 'fighter',
  hasHealth = function () return true end, health = 500, healthMax = 1000,
  credits = 1000,
  hasCredits = function (self, n) return (self.credits or 0) >= (n or 0) end,
  getCredits = function (self) return self.credits or 0 end,
  hasInventory = function () return true end,
  getInventoryFree = function () return 100 end,
  getItemCount = function () return 20 end,
  sockets = {
    { type = 'Turret', typeIndex = 1, child = { equipmentId = 'turret-mk1' } },
    { type = 'Thruster', typeIndex = 1, child = nil },
  },
}
local player = { getControlling = function () return ship end }

local provider = InteractionProvider.Create(player, commands)
local rootCtx = provider.rootContext()

local empty = provider.children(rootCtx, true)
check('an empty interaction root explains what to do', #empty == 1
  and empty[1].id == 'interact:none' and not empty[1].drillable)

provider.setTarget(station)
check('the root is labeled by the target', provider.target() == station
  and rootCtx.label == 'Test Station')

local groups = provider.children(rootCtx, true)
local groupIds = {}
for i = 1, #groups do groupIds[groups[i].id] = groups[i] end
check('capability groups follow the target components',
  groupIds['group:identity'] and groupIds['group:status'] and groupIds['group:systems']
    and groupIds['group:trade'] and groupIds['group:services']
    and groupIds['group:social'] and groupIds['group:navigation'],
  tostring(#groups))
check('every group drills into its own context', (function ()
  for i = 1, #groups do
    if groups[i].drillable ~= true then return false end
    local ctx = provider.resolveContext(groups[i].contextId)
    if not ctx or provider.drillable(ctx) ~= true then return false end
  end
  return true
end)())

local identity = byId(provider.children(provider.resolveContext('interact:identity'), false))
check('identity reads the target name, class and owner',
  identity['identity:name'] and identity['identity:name'].info.stats[1].value == 'Test Station'
    and identity['identity:class'] and identity['identity:owner']
    and identity['identity:owner'].info.stats[1].value == 'Traders Guild')
check('identity shows the target disposition toward the player ship',
  identity['identity:disposition']
    and identity['identity:disposition'].info.stats[1].value:find('0.80') ~= nil)

local status = byId(provider.children(provider.resolveContext('interact:status'), false))
check('status reads live hull, shield, capacitor, gap and speed',
  status['status:health'] and status['status:shield'] and status['status:charge']
    and status['status:gap'] and status['status:speed'],
  tostring(#status))
local health = status['status:health'].info.stats[1]
check('status values are lazy getters, not frozen strings',
  type(health.getValue) == 'function' and health.getValue() == '800 / 1000')

local systems = byId(provider.children(provider.resolveContext('interact:systems'), false))
check('systems lists attached children when the target has no sockets',
  systems['child:mod_1'] and systems['child:mod_2']
    and systems['child:mod_1'].label == 'mod_1')

local tradeCtx = provider.resolveContext('interact:trade')
local trade = byId(provider.children(tradeCtx, false))
check('trade exposes the market action and per-commodity item nodes',
  trade['trade:open'] and trade['trade:item:Iron Ore'] and trade['trade:item:Gold'])
check('trade badges come from the router',
  trade['trade:item:Iron Ore'].actions[1].enabled == false
    and trade['trade:item:Iron Ore'].actions[1].reason == 'Dock to trade.'
    and commands.asked['buy:Iron Ore'] == true)
check('market quote depth is shown on the item node',
  trade['trade:item:Iron Ore'].info.stats[1].value == '5'
    and trade['trade:item:Iron Ore'].info.stats[2].value == '7')

local ironCtx = provider.tradeItemContext(Item.Iron)
local ironById = byId(provider.children(ironCtx, false))
check('a trade item offers quantities from live stock, credits and cargo',
  ironById['trade:buy:4'] ~= nil and ironById['trade:buy:2'] ~= nil
    and ironById['trade:sell:10'] ~= nil and ironById['trade:buy:10'] == nil,
  tostring(ironById['trade:buy:4'] ~= nil) .. ' / ' .. tostring(ironById['trade:sell:10'] ~= nil))
check('quantity actions price the whole lot',
  ironById['trade:buy:4'].actions[1].cost == 28
    and ironById['trade:buy:4'].label:find('28 cr', 1, true) ~= nil,
  ironById['trade:buy:4'].label)

local services = byId(provider.children(provider.resolveContext('interact:services'), false))
check('services offer real dock work and name the automatic ones',
  services['service:repair'] and services['service:refit:Turret']
    and services['service:market'])
check('a costly service waits for confirmation',
  services['service:repair'].actions[1].submenu ~= nil
    and services['service:repair'].actions[1].submenu.actions[1].confirmed == true
    and services['service:refit:Turret'].actions[1].submenu ~= nil,
  services['service:repair'] and services['service:repair'].actions[1].label)

local social = byId(provider.children(provider.resolveContext('interact:social'), false))
check('social lists hail (with the router reason) and docked vessels',
  social['social:hail'] and social['social:hail'].actions[1].enabled == false
    and social['social:hail'].actions[1].reason == 'Communications are not available yet.'
    and social['docked:docked_1'])

local nav = byId(provider.children(provider.resolveContext('interact:navigation'), false))
check('navigation offers course, target and dock but not gate travel',
  nav['nav:goto'] and nav['nav:target'] and nav['nav:dock'] and not nav['nav:travel'])

local wormhole = { id = 'gate_1', isWormhole = true,
  getPos = function () return { x = 0, y = 0, z = 0 } end }
provider.setTarget(wormhole)
local wheGroups = byId(provider.children(rootCtx, true))
check('switching target rebuilds the capability set', wheGroups['group:navigation'] ~= nil
  and wheGroups['group:trade'] == nil and wheGroups['group:services'] == nil)
check('a previous target context is discarded, not reused',
  provider.contexts['interact:trade'] == nil)
local wheNav = byId(provider.children(provider.resolveContext('interact:navigation'), false))
check('a wormhole offers gate travel', wheNav['nav:travel'] ~= nil)

local links = provider.links(rootCtx, groups)
check('the root hub links every capability group', #links == #groups
  and links[1].a == '__hub')

local categories, palette = provider.categories(), provider.palette()
check('provider declares its categories and colors',
  #categories >= 9 and palette.trade ~= nil and palette.nav ~= nil
    and palette.identity ~= nil)

provider.setTarget(nil)
local back = provider.children(rootCtx, true)
check('clearing the target returns to the explanatory placeholder',
  #back == 1 and back[1].id == 'interact:none')

finish()
