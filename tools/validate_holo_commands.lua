#!/usr/bin/env luajit
-- App-level Holo menu command routing and range contracts.

local src = debug.getinfo(1, 'S').source:match('^@(.+)$') or '.'
if src:sub(1, 1) ~= '/' then src = (io.popen('pwd'):read('*l') or '.') .. '/' .. src end
local root = src:gsub('/tools/validate_holo_commands%.lua$', '')
if root == src then root = '.' end
package.path = root .. '/script/?.lua;' .. package.path

local rangeReason = 'You are not within range to perform action.'
_G.Config = { game = { scanRange = 2000, miningRange = 250 } }
package.loaded['Game.Targeting'] = {
  IsTargetable = function (e) return e and e.body and not e.deleted end,
  SurfaceGap = function (e, ship) return e.gap end,
}
package.loaded['Game.Actions.TargetValidity'] = { Usable = function (e) return e and e.usable ~= false end }
package.loaded['Game.Actions.MoveTo'] = function (target, range)
  return { kind = 'MoveTo', target = target, range = range,
    getName = function () return 'MoveTo' end,
    onStop = function (self) self.stopped = true end }
end
package.loaded['Game.Actions.DockAt'] = function (target)
  return { kind = 'DockAt', target = target, getName = function () return 'DockAt' end,
    onStop = function (self) self.stopped = true end }
end
package.loaded['Game.Actions.TravelTo'] = function (target)
  return { kind = 'TravelTo', target = target, getName = function () return 'TravelTo' end,
    onStop = function (self) self.stopped = true end }
end
package.loaded['Game.Actions.Stop'] = function ()
  return { kind = 'Stop', getName = function () return 'Stop' end,
    onStop = function (self) self.stopped = true end }
end
package.loaded['Game.Actions.Scan'] = function (target) return { kind = 'Scan', target = target } end
package.loaded['Game.Actions.MineAt'] = function (target, range)
  return { kind = 'MineAt', target = target, range = range }
end

local failures, checks = 0, 0
local function check (name, ok, detail)
  checks = checks + 1
  if ok then print('ok   - ' .. name .. (detail and ('  -- ' .. tostring(detail)) or ''))
  else failures = failures + 1; print('FAIL - ' .. name .. (detail and ('  -- ' .. tostring(detail)) or '')) end
end
local function finish ()
  if failures == 0 then print(string.format('holo commands: %d checks passed', checks)); os.exit(0) end
  print(string.format('holo commands: %d/%d checks failed', failures, checks)); os.exit(1)
end

local loaded, Commands = pcall(require, 'Game.HoloCommands')
check('HoloCommands module loads', loaded, Commands)
if not loaded then finish() end

local pushed, targeted = {}, nil
local ship = {
  pushAction = function (self, action) pushed[#pushed + 1] = action end,
  setTarget = function (self, target) targeted = target end,
  getParent = function () return nil end,
  scanTarget = function (self, target) pushed[#pushed + 1] = { kind = 'ShipScan', target = target }; return true end,
  mineTarget = function (self, target) pushed[#pushed + 1] = { kind = 'ShipMine', target = target }; return true end,
}
local dockScreen = { opened = 0, refreshed = 0 }
function dockScreen:refresh () self.refreshed = self.refreshed + 1 end
function dockScreen:open () self.opened = self.opened + 1 end
local app = { player = { getControlling = function () return ship end }, dockScreen = dockScreen }
local commands = Commands.Create(app)
local asteroid = { body = {}, gap = 100, usable = true, isAsteroid = true,
  hasYield = function () return true end }
local node = { entity = asteroid }

local ok, why = commands:execute({ id = 'goto', range = 100 }, node)
check('Goto validates and pushes MoveTo without teleporting',
  ok and #pushed == 1 and pushed[1].kind == 'MoveTo' and pushed[1].range == 100
    and targeted == asteroid, tostring(why))
ok, why = commands:execute({ id = 'goto' }, { id = 'virtual' })
check('virtual nodes cannot receive physical Goto commands', ok == false)

local station = { body = {}, gap = 100, usable = true,
  hasDockable = function () return true end,
  hasMarket = function () return true end,
  getMarket = function () return { isOpen = function () return true end } end }
local stationNode = { entity = station }
pushed = {}
ok, why = commands:execute({ id = 'dock' }, stationNode)
check('in-range Dock pushes DockAt', ok and #pushed == 1 and pushed[1].kind == 'DockAt')
station.gap = 1000
pushed = {}
ok, why = commands:execute({ id = 'dock' }, stationNode)
check('out-of-range Dock is rejected before action creation',
  ok == false and why == rangeReason and #pushed == 0)
ok, why = commands:execute({ id = 'trade' }, stationNode)
check('out-of-range Trade uses the standard range message', ok == false and why == rangeReason)
station.gap = 100
ok, why = commands:execute({ id = 'trade' }, stationNode)
check('Trade requires docking even within service range',
  ok == false and why == 'Dock to trade.' and dockScreen.opened == 0)
ship.getParent = function () return station end
ok, why = commands:execute({ id = 'trade' }, stationNode)
check('docked Trade opens the existing market screen',
  ok and dockScreen.opened == 1 and dockScreen.refreshed == 1)

pushed = {}
asteroid.gap = 3000
ok, why = commands:execute({ id = 'scan' }, node)
check('Scan command enforces range before using ship logic',
  ok == false and why == rangeReason and #pushed == 0)
asteroid.gap = 100
ok, why = commands:execute({ id = 'scan' }, node)
check('in-range Scan uses the ship scan workflow',
  ok and #pushed == 1 and pushed[1].kind == 'ShipScan')
ok, why = commands:execute({ id = 'mine' }, node)
check('in-range Mine uses the ship mining workflow',
  ok and #pushed == 2 and pushed[2].kind == 'ShipMine')

local gate = { body = {}, gap = 0, usable = true, isWormhole = true }
pushed = {}
ok, why = commands:execute({ id = 'travel' }, { entity = gate })
check('wormhole travel uses TravelTo', ok and #pushed == 1 and pushed[1].kind == 'TravelTo')

local navController = { clears = 0 }
function navController:clear () self.clears = self.clears + 1 end
local navShip = { actions = {}, thrust = navController }
function navShip:getCurrentAction () return self.actions[#self.actions] end
function navShip:isIdle () return #self.actions == 0 end
function navShip:pushAction (action)
  self.actions[#self.actions + 1] = action
  if action.onStart then action:onStart(self) end
end
function navShip:popAction ()
  local action = table.remove(self.actions)
  if action and action.onStop then action:onStop(self) end
end
function navShip:removeAction (wanted)
  for i = #self.actions, 1, -1 do
    if self.actions[i] == wanted then
      local action = table.remove(self.actions, i)
      if action.onStop then action:onStop(self) end
      return true
    end
  end
  return false
end
function navShip:getThrustController () return self.thrust end
function navShip:getParent () return nil end
function navShip:setTarget () end
local navApp = { player = { getControlling = function () return navShip end } }
local navCommands = Commands.Create(navApp)
local think = { getName = function () return 'Think' end, onStop = function () end }
navShip:pushAction(think)
ok, why = navCommands:execute({ id = 'goto' }, { entity = { body = {}, usable = true } })
check('Goto does not stack over a non-navigation action', ok == false and why == 'Ship is busy.')
local oldMove = { getName = function () return 'MoveTo' end, onStop = function (self) self.stopped = true end }
navShip:pushAction(oldMove)
ok, why = navCommands:execute({ id = 'goto' }, { entity = { body = {}, usable = true } })
check('Goto replaces an existing navigation action instead of stacking',
  ok and oldMove.stopped and #navShip.actions == 2
    and navShip:getCurrentAction():getName() == 'MoveTo')
local navigation = navCommands:navigation()
check('navigation status exposes the active target',
  navigation and navigation.target and navigation.status == 'active')
ok, why = navCommands:cancelNavigation(false)
check('navigation cancellation removes only the nav action and clears thrust',
  ok and #navShip.actions == 1 and navShip.actions[1] == think
    and navController.clears == 1)
navShip:pushAction({ getName = function () return 'MoveTo' end, onStop = function () end })
ok, why = navCommands:cancelNavigation(true)
check('braked navigation cancellation leaves a Stop action above prior work',
  ok and #navShip.actions == 2 and navShip:getCurrentAction():getName() == 'Stop')

-- validate() is the one answer the Interaction View badges mirror and execute
-- repeats, so the two can never disagree.
ship.getParent = function () return nil end
station.gap = 100
local vok, vwhy = commands:validate({ id = 'dock' }, stationNode)
check('validate accepts an in-range dock', vok == true, vwhy)
station.gap = 1000
vok, vwhy = commands:validate({ id = 'dock' }, stationNode)
check('validate matches the execute range policy', vok == false and vwhy == rangeReason)
local beforePush = #pushed
local eok, ewhy = commands:execute({ id = 'dock' }, stationNode)
check('execute repeats the validation instead of trusting the badge',
  eok == false and ewhy == rangeReason and #pushed == beforePush)
station.gap = 100
vok, vwhy = commands:validate({ id = 'trade' }, stationNode)
check('validate mirrors the dock-required trade reason',
  vok == false and vwhy == 'Dock to trade.')
beforePush = #pushed
vok, vwhy = commands:validate({ id = 'scan' }, node)
check('validate never pushes actions', vok == true and #pushed == beforePush, vwhy)
vok, vwhy = commands:validate({ id = 'hail' }, stationNode)
check('an unavailable action carries the reason the UI shows',
  vok == false and vwhy == 'Communications are not available yet.')

local opened, openedTarget = 0, nil
app.openInteraction = function (_, target) opened, openedTarget = opened + 1, target end
local iok = commands:execute({ id = 'interact' }, stationNode)
check('interact opens the Interaction View for the target',
  iok and opened == 1 and openedTarget == station)

finish()
