-- App-level command router for node actions (map, Ship View, Interaction).
--
-- UI code emits intent only; target validation, range policy and action-stack
-- changes live here. `validate` is the single answer to "can this action run
-- right now?" -- the Interaction provider mirrors it as advisory badges on its
-- nodes, and execute calls it again before touching the game, so a badge and
-- the actual result cannot disagree.
--
-- IDs are the historical Holo set (goto/target/scan/mine/dock/travel/trade/
-- buy:*/sell:*/view_inputs/view_outputs/hail) plus `interact`, which opens the
-- Interaction View for a target. Game.HoloCommands is kept as an alias.

local Targeting = require('Game.Targeting')
local TargetValidity = require('Game.Actions.TargetValidity')

local Commands = {}
Commands.__index = Commands
local RANGE_REASON = 'You are not within range to perform action.'
local DOCK_RANGE = 500

local function navigationAction (action)
  if not action or not action.getName then return false end
  local name = action:getName()
  return name:sub(1, 6) == 'MoveTo' or name:sub(1, 6) == 'DockAt'
    or name:sub(1, 8) == 'TravelTo'
end

-- Would running this action commit something the player should see twice?
-- Destructive actions always ask; spending above the configured threshold
-- asks too. The provider uses this to attach a confirm submenu, and execute
-- checks it again (the submenu's confirm entry carries confirmed = true).
function Commands:needsConfirm (action)
  if not action or action.confirmed then return false end
  if action.dangerous then return true end
  local cost = action.cost
  if type(cost) == 'function' then
    local ok, value = pcall(cost)
    cost = ok and value or 0
  end
  cost = tonumber(cost) or 0
  local threshold = (Config and Config.game and tonumber(Config.game.confirmCost)) or 1000
  return cost >= threshold
end

function Commands.Create (app)
  return setmetatable({ app = app }, Commands)
end

function Commands:ship ()
  local player = self.app and self.app.player
  if not player then return nil end
  return player.getControlling and player:getControlling() or player
end

function Commands:target (node)
  if type(node) ~= 'table' then return nil end
  return node.interactionTarget or node.entity or (node.body and node) or nil
end

function Commands:range (target, range)
  local ship = self:ship()
  local gap = Targeting.SurfaceGap(target, ship)
  if gap == nil then return false, 'Target has no physical body.' end
  if gap > range then return false, RANGE_REASON end
  return true
end

function Commands:prepareNavigation ()
  local ship = self:ship()
  local current = ship.getCurrentAction and ship:getCurrentAction()
  if current and not navigationAction(current) then return false, 'Ship is busy.' end
  if current and ship.removeAction then ship:removeAction(current) end
  return true
end

function Commands:cancelNavigation (brake)
  local ship = self:ship()
  local actions = ship.actions or {}
  local target
  for i = #actions, 1, -1 do
    if navigationAction(actions[i]) then target = actions[i]; break end
  end
  if not target then return false, 'No navigation action.' end
  if ship.removeAction then ship:removeAction(target)
  elseif ship.getCurrentAction and ship:getCurrentAction() == target then ship:popAction() end
  local controller = ship.getThrustController and ship:getThrustController()
  if controller then controller:clear() end
  if brake then ship:pushAction(require('Game.Actions.Stop')()) end
  return true, brake and 'Navigation cancelled; braking.' or 'Navigation cancelled.'
end

function Commands:navigation ()
  local ship = self:ship()
  local action = ship and ship.getCurrentAction and ship:getCurrentAction()
  if not navigationAction(action) then return nil end
  local target = action.target or action.gate
  local gap = target and Targeting.SurfaceGap(target, ship)
  local speed = ship.getTopSpeed and ship:getTopSpeed()
  return { action = action, target = target,
    status = action.cancelled and 'cancelled' or (action.completed and 'complete' or 'active'),
    distance = gap, eta = gap and speed and speed > 0 and gap / speed or nil }
end

-- Read-only validity check. No action is pushed, no wallet is touched.
function Commands:validate (action, node)
  if not action or not action.id then return false, 'Invalid action.' end
  local id = action.id
  local target = self:target(node)
  local ship = self:ship()

  if id == 'interact' then
    if not target then return false, 'No target.' end
    return true
  end
  if not ship then return false, 'No controlling ship.' end

  if id == 'goto' then
    if not target or not TargetValidity.Usable(target) then
      return false, 'Target is not usable.'
    end
    local current = ship.getCurrentAction and ship:getCurrentAction()
    if current and not navigationAction(current) then return false, 'Ship is busy.' end
    return true
  elseif id == 'target' then
    if not target or not Targeting.IsTargetable(target) then
      return false, 'Target is not targetable.'
    end
    return true
  elseif id == 'scan' then
    if not target then return false, 'No target.' end
    local range = (Config.game and Config.game.scanRange) or 2000
    return self:range(target, range)
  elseif id == 'mine' then
    if not target or not target.hasYield or not target:hasYield() then
      return false, 'No minable target.'
    end
    local range = (Config.game and Config.game.miningRange) or 250
    return self:range(target, range)
  elseif id == 'dock' then
    if not target or not target.hasDockable or not target:hasDockable() then
      return false, 'Target cannot dock ships.'
    end
    if not TargetValidity.Usable(target) then return false, 'Target is not usable.' end
    local ok, why = self:range(target, DOCK_RANGE)
    if not ok then return false, why end
    if ship.getParent and ship:getParent() == target then return false, 'Already docked.' end
    local current = ship.getCurrentAction and ship:getCurrentAction()
    if current and not navigationAction(current) then return false, 'Ship is busy.' end
    return true
  elseif id == 'travel' then
    if not target or not target.isWormhole then return false, 'Target is not a jumpgate.' end
    local current = ship.getCurrentAction and ship:getCurrentAction()
    if current and not navigationAction(current) then return false, 'Ship is busy.' end
    return true
  elseif id == 'trade' or id:match('^buy:') or id:match('^sell:') then
    if not target or not target.hasMarket or not target:hasMarket() then
      return false, 'Target has no market.'
    end
    if id ~= 'trade' then
      if not action.item then return false, 'No item.' end
      if (tonumber(action.count) or 1) <= 0 then return false, 'No quantity.' end
    end
    local ok, why = self:range(target, DOCK_RANGE)
    if not ok then return false, why end
    if not ship.getParent or ship:getParent() ~= target then return false, 'Dock to trade.' end
    local market = target:getMarket()
    if not market or not market:isOpen() then return false, 'The market is closed.' end
    return true
  elseif id == 'repair' then
    local Progression = require('Game.NpcProgression')
    local Wallet = require('Game.ProgressionWallet')
    if not target or not target.hasDockable or not target:hasDockable() then
      return false, 'Target cannot dock ships.'
    end
    if not ship.getParent or ship:getParent() ~= target then return false, 'Dock to repair.' end
    local cost = Progression.RepairCost(ship)
    if cost <= 0 then return false, 'Nothing to repair.' end
    if not Wallet.Has(ship, cost) then return false, 'Insufficient credits.' end
    return true
  elseif id == 'refit' then
    local Progression = require('Game.NpcProgression')
    local ShipEquipment = require('Game.ShipEquipment')
    local SocketType = require('Game.SocketKind')
    local Wallet = require('Game.ProgressionWallet')
    if not target or not target.shipyard then return false, 'This dock has no shipyard.' end
    if not target.hasDockable or not target:hasDockable() then
      return false, 'Target cannot dock ships.'
    end
    if not ship.getParent or ship:getParent() ~= target then return false, 'Dock to refit.' end
    local moduleType = action.moduleType or SocketType.Turret
    local equipmentId = action.equipment or Progression.NextEquipment(ship, moduleType)
    local def = ShipEquipment.Get(equipmentId)
    if not def then return false, 'No further module upgrade is available.' end
    local cost = Progression.RefitCost(ship, def.type, nil, equipmentId)
    if not Wallet.Has(ship, cost) then return false, 'Insufficient credits.' end
    return true
  elseif id == 'transfer' or id:match('^transfer:') then
    if not action.item then return false, 'No item.' end
    local count = tonumber(action.count) or 1
    if count <= 0 then return false, 'No quantity.' end
    if not target or not target.addItem or not target.hasInventory
       or not target:hasInventory() then
      return false, 'Target cannot store cargo.'
    end
    if not ship.getParent or ship:getParent() ~= target then
      return false, 'Dock to transfer cargo.'
    end
    if not ship.hasItem or not ship:hasItem(action.item, count) then
      return false, 'Not enough cargo.'
    end
    return true
  elseif id == 'jettison' or id:match('^jettison:') then
    if not action.item then return false, 'No item.' end
    local count = tonumber(action.count) or 1
    if count <= 0 then return false, 'No quantity.' end
    if not ship.hasItem or not ship:hasItem(action.item, count) then
      return false, 'Not enough cargo.'
    end
    return true
  elseif id == 'view_inputs' or id == 'view_outputs' then
    if not target or not target.hasFactory or not target:hasFactory() then
      return false, 'Target has no factory.'
    end
    return true
  elseif id == 'hail' then
    return false, 'Communications are not available yet.'
  end
  return false, 'Action unavailable.'
end

function Commands:execute (action, node)
  local ok, message = self:run(action, node)
  -- The authoritative receipt: what actually happened, not what the badge
  -- promised. The UI shows the message and refreshes from live state.
  self.receipt = {
    ok = ok and true or false,
    message = tostring(message or ''),
    action = action and action.id or nil,
  }
  return ok, message
end

function Commands:run (action, node)
  local valid, why = self:validate(action, node)
  if not valid then return false, why end
  if self:needsConfirm(action) then
    return false, string.format('Confirm %s.', action.label or action.id)
  end

  local id = action.id
  local target = self:target(node)
  local ship = self:ship()

  if id == 'interact' then
    if self.app and self.app.openInteraction then
      self.app:openInteraction(target)
      return true, 'Interaction opened.'
    end
    return false, 'Interaction is unavailable.'
  elseif id == 'goto' then
    local prepared, prepareWhy = self:prepareNavigation()
    if not prepared then return false, prepareWhy end
    local MoveTo = require('Game.Actions.MoveTo')
    ship:pushAction(MoveTo(target, action.range or 100))
    if ship.setTarget then ship:setTarget(target) end
    return true, 'Course set.'
  elseif id == 'target' then
    ship:setTarget(target)
    return true, 'Target locked.'
  elseif id == 'scan' then
    if ship.scanTarget then
      local scanned, status = ship:scanTarget(target)
      return scanned, scanned and 'Scan started.' or tostring(status)
    end
    ship:pushAction(require('Game.Actions.Scan')(target))
    return true, 'Scan started.'
  elseif id == 'mine' then
    if ship.mineTarget then
      local mined, status = ship:mineTarget(target)
      return mined, mined and 'Mining started.' or tostring(status)
    end
    ship:pushAction(require('Game.Actions.MineAt')(target, (Config.game and Config.game.miningRange) or 250))
    ship:pushAction(require('Game.Actions.Stop')())
    return true, 'Mining started.'
  elseif id == 'dock' then
    local prepared, prepareWhy = self:prepareNavigation()
    if not prepared then return false, prepareWhy end
    ship:pushAction(require('Game.Actions.DockAt')(target))
    return true, 'Docking approach started.'
  elseif id == 'travel' then
    local prepared, prepareWhy = self:prepareNavigation()
    if not prepared then return false, prepareWhy end
    ship:pushAction(require('Game.Actions.TravelTo')(target))
    return true, 'Jumpgate approach started.'
  elseif id == 'repair' then
    ship:pushAction(require('Game.Actions.Repair')(target))
    return true, 'Repair started.'
  elseif id == 'refit' then
    local Progression = require('Game.NpcProgression')
    local ShipEquipment = require('Game.ShipEquipment')
    local SocketType = require('Game.SocketKind')
    local moduleType = action.moduleType or SocketType.Turret
    local equipmentId = action.equipment or Progression.NextEquipment(ship, moduleType)
    local def = ShipEquipment.Get(equipmentId)
    if not def then return false, 'No further module upgrade is available.' end
    ship:pushAction(require('Game.Actions.Refit')(target, def.type, {
      equipment = def.id, replace = true,
    }))
    return true, 'Refit started: ' .. def.name .. '.'
  elseif id == 'transfer' or id:match('^transfer:') then
    local count = math.min(tonumber(action.count) or 1, ship:getItemCount(action.item))
    if count <= 0 then return false, 'Nothing to transfer.' end
    if not ship:removeItem(action.item, count) then
      return false, 'Cargo transfer failed.'
    end
    if not target:addItem(action.item, count) then
      -- The station hold is full: put the cargo back, so a failed transfer
      -- changes nothing.
      ship:addItem(action.item, count)
      return false, 'The station hold is full.'
    end
    return true, string.format('Transferred %d x %s.', count, action.item:getName())
  elseif id == 'jettison' or id:match('^jettison:') then
    local count = math.min(tonumber(action.count) or 1, ship:getItemCount(action.item))
    if count <= 0 then return false, 'Nothing to jettison.' end
    if not ship:removeItem(action.item, count) then
      return false, 'Jettison failed.'
    end
    -- A space drop (a recoverable canister) is future work; the hold is the
    -- authoritative record today.
    return true, string.format('Jettisoned %d x %s.', count, action.item:getName())
  elseif id == 'trade' or id:match('^buy:') or id:match('^sell:') then
    local market = target:getMarket()
    if action.item then
      if id:match('^buy:') then
        local count, total = market:buy(ship, action.item, action.count or 1)
        if count <= 0 then return false, 'Buy failed: no stock, cargo space or credits.' end
        return true, string.format('Bought %d units for %d credits.', count, total or 0)
      else
        local count, total = market:sell(ship, action.item, action.count or 1)
        if count <= 0 then return false, 'Sell failed: no demand or cargo.' end
        return true, string.format('Sold %d units for %d credits.', count, total or 0)
      end
    end
    local screen = self.app and self.app.dockScreen
    if screen then
      if screen.refresh then screen:refresh() end
      if screen.open then screen:open() end
    end
    return true, 'Market opened.'
  elseif id == 'view_inputs' or id == 'view_outputs' then
    local names = {}
    for _, prod in ipairs(target:getFactory().prods or {}) do
      local iter = id == 'view_inputs' and prod.type.iterInputs or prod.type.iterOutputs
      for entry in iter(prod.type) do names[#names + 1] = tostring(entry.item) end
    end
    return true, string.format('%s: %s', id == 'view_inputs' and 'Inputs' or 'Outputs',
      #names > 0 and table.concat(names, ', ') or 'none')
  end
  return false, 'Action unavailable.'
end

return Commands
