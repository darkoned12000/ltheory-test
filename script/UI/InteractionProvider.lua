-- InteractionProvider -- read-only node data for the Interaction View.
--
-- The root is whatever the player is interacting with (a locked target, a
-- node chosen on the map, the station they are docked at). Its children are
-- CAPABILITY GROUPS -- identity, status, systems, trade, services, social,
-- navigation -- and each group's children are concrete action or reading
-- nodes. Actions carry an intent id; Game.InteractionCommands validates and
-- executes them, and the enabled/reason badges here come from that same
-- validator so the UI cannot promise something the router will refuse.
--
-- Nothing in this file mutates game state: it reads entities and builds
-- descriptor tables (docs/ltheory-nodeui-part3.md §5).

local Targeting = require('Game.Targeting')
local TargetInfo = require('Game.TargetInfo')
local NodeActions = require('UI.NodeActions')
local NodeGraphUtil = require('UI.NodeGraphUtil')
local Progression = require('Game.NpcProgression')
local ShipEquipment = require('Game.ShipEquipment')
local SocketType = require('Game.SocketKind')
local Wallet = require('Game.ProgressionWallet')

local Provider = {}

local GROUP_ORDER = { 'identity', 'status', 'systems', 'trade', 'services', 'social', 'navigation' }
local GROUP_LABEL = {
  identity = 'Identity', status = 'Status', systems = 'Systems',
  trade = 'Trade', services = 'Services', social = 'Social',
  navigation = 'Navigation',
}
local GROUP_COLOR = {
  identity   = { r = 0.85, g = 0.90, b = 1.00, a = 0.95 },
  status     = { r = 0.45, g = 0.95, b = 0.65, a = 0.95 },
  systems    = { r = 0.45, g = 0.85, b = 1.00, a = 0.95 },
  trade      = { r = 1.00, g = 0.82, b = 0.30, a = 0.95 },
  services   = { r = 0.95, g = 0.72, b = 0.42, a = 0.95 },
  social     = { r = 0.90, g = 0.55, b = 0.90, a = 0.95 },
  navigation = { r = 0.50, g = 0.92, b = 0.80, a = 0.95 },
}

local FRIENDLY = { r = 0.35, g = 0.95, b = 0.55, a = 0.95 }
local NEUTRAL  = { r = 0.55, g = 0.78, b = 0.95, a = 0.95 }
local HOSTILE  = { r = 1.00, g = 0.30, b = 0.34, a = 0.95 }

local function clamp (v, lo, hi) return math.max(lo, math.min(hi, v)) end

local function fmt (n, pattern)
  return string.format(pattern or '%.0f', tonumber(n) or 0)
end

local function money (n)
  n = math.floor(tonumber(n) or 0)
  local sign = n < 0 and '-' or ''
  local digits = tostring(math.abs(n))
  local groups = {}
  while #digits > 3 do
    groups[#groups + 1] = digits:sub(-3)
    digits = digits:sub(1, -4)
  end
  groups[#groups + 1] = digits
  local out = {}
  for i = #groups, 1, -1 do out[#out + 1] = groups[i] end
  return sign .. table.concat(out, ',')
end

-- 1 / 10 / half / all, de-duplicated and capped at `maximum`.
local quantities = NodeActions.quantities

local function nameOf (e)
  if not e then return 'No target' end
  local ok, name = pcall(TargetInfo.Name, e)
  if ok and name and name ~= '' and name ~= 'Object' then return name end
  if type(e) == 'table' and (e.name or e.id) then return tostring(e.name or e.id) end
  return tostring(e)
end

local function classOf (e)
  if not e then return 'None' end
  local ok, tag = pcall(NodeGraphUtil.kindTag, e, 'short')
  if ok and tag then return tag end
  return tostring(e.typeName or 'Object')
end

local function attitude (value)
  if value >= 0.5 then return 'Friendly' end
  if value <= -0.5 then return 'Hostile' end
  return 'Neutral'
end

local function attitudeColor (value)
  if value >= 0.5 then return FRIENDLY end
  if value <= -0.5 then return HOSTILE end
  return NEUTRAL
end

local function gapTo (target, ship)
  if not (target and ship) then return nil end
  local ok, gap = pcall(Targeting.SurfaceGap, target, ship)
  if ok then return gap end
  return nil
end

local function liveValue (getter)
  local ok, value = pcall(getter)
  if not ok or value == nil then return '--' end
  if type(value) == 'number' then return fmt(value, '%.0f') end
  return tostring(value)
end

local function has (e, method)
  return e ~= nil and e[method] ~= nil
end

function Provider.Create (player, commands)
  local P = {
    player = player,
    commands = commands,
    _units = {},
    contexts = {},
    revision = 0,
  }
  P.root = {
    id = 'interact:root', label = 'Interaction', layout = 'radial',
    isInteractionContext = true, target = nil,
    hasChildren = function () return true end,
  }

  function P.ship ()
    if not player then return nil end
    return player.getControlling and player:getControlling() or nil
  end

  function P.rootContext () return P.root end
  function P.target () return P.root.target end
  function P.revisionId () return tostring(P.revision) end

  -- The one target switch. Group contexts are per-target, so they are
  -- discarded rather than allowed to show the previous target's market.
  function P.setTarget (target)
    if P.root.target == target then return end
    P.root.target = target
    P.root.label = target and nameOf(target) or 'Interaction'
    for id in pairs(P.contexts) do
      if id ~= 'interact:root' then P.contexts[id] = nil end
    end
    P.revision = P.revision + 1
  end

  function P.groupContext (group)
    local id = 'interact:' .. group
    local ctx = P.contexts[id]
    if not ctx then
      ctx = {
        id = id, label = GROUP_LABEL[group] or group, layout = 'rectilinear',
        isInteractionContext = true, group = group,
        hasChildren = function () return true end,
      }
      P.contexts[id] = ctx
    end
    return ctx
  end

  function P.tradeItemContext (item)
    local name = tostring(item and item.getName and item:getName() or item)
    local id = 'interact:trade:item:' .. name
    local ctx = P.contexts[id]
    if not ctx then
      ctx = {
        id = id, label = name, layout = 'rectilinear',
        isInteractionContext = true, tradeItem = item,
        hasChildren = function () return true end,
      }
      P.contexts[id] = ctx
    end
    return ctx
  end

  -- Which capabilities this target actually has. The provider decides what
  -- exists; the router still verifies each action against the live API.
  function P.capabilities (t)
    local caps = { identity = true, status = true }
    if not t then return caps end
    if has(t, 'getSockets') or has(t, 'getChildren') then caps.systems = true end
    if (t.hasMarket and t:hasMarket()) or (t.hasFactory and t:hasFactory()) then
      caps.trade = true
    end
    if (t.hasDockable and t:hasDockable()) or (t.hasFactory and t:hasFactory()) then
      caps.services = true
    end
    if (t.hasSockets and t:hasSockets()) or (t.hasDockable and t:hasDockable()) then
      caps.social = true
    end
    caps.navigation = true
    return caps
  end

  local function infoUnit (out, id, cat, label, value, detail, color)
    out[#out + 1] = {
      id = id, cat = cat or 'identity', major = true, label = label,
      x = 0, y = 0, r = 10, color = color,
      info = { title = label, subtitle = tostring(value),
        description = detail or '',
        stats = { { label = 'Value', value = tostring(value) } } },
    }
  end

  -- One intent descriptor, validated once for the badge and again by the
  -- router when it runs (the badge is advisory only). NodeActions owns the
  -- confirm-submenu rule; the router re-checks it too.
  function P.makeAction (target, spec)
    return NodeActions.make(P.commands, target, spec)
  end

  function P.actionUnit (out, target, spec)
    local action = P.makeAction(target, spec)
    local ok, why = action.enabled, action.reason
    out[#out + 1] = {
      id = spec.nodeId or ('action:' .. spec.id),
      interactionTarget = target,
      cat = spec.cat or 'nav', major = true, label = spec.label,
      x = 0, y = 0, r = 14, color = spec.color,
      actions = { action },
      info = {
        title = spec.label,
        subtitle = spec.subtitle or (ok and 'Available' or tostring(why)),
        description = spec.description
          or (why or 'Runs through the interaction command router.'),
        stats = spec.stats or {},
      },
    }
  end

  function P.identityUnits (target, out)
    infoUnit(out, 'identity:name', 'identity', 'Name', nameOf(target),
      'The object this interaction is about.')
    infoUnit(out, 'identity:class', 'identity', 'Class', classOf(target),
      'Capability tag derived from the entity.')
    if has(target, 'getOwner') then
      local ok, owner = pcall(target.getOwner, target)
      if ok and owner then
        infoUnit(out, 'identity:owner', 'identity', 'Owner', nameOf(owner),
          'Who the object belongs to.')
      end
    end
    local ship = P.ship()
    if ship and has(target, 'getDisposition') then
      local ok, value = pcall(target.getDisposition, target, ship)
      if ok and value then
        infoUnit(out, 'identity:disposition', 'identity', 'Disposition',
          string.format('%.2f (%s)', value, attitude(value)),
          'How the target regards your ship.', attitudeColor(value))
      end
    end
    return out
  end

  function P.statusUnits (target, out)
    local ship = P.ship()
    local function live (id, label, getter, detail)
      out[#out + 1] = {
        id = id, cat = 'stat', major = true, label = label, x = 0, y = 0, r = 10,
        info = { title = label, subtitle = detail or '',
          stats = { { label = 'Value', getValue = function () return liveValue(getter) end } } },
      }
    end
    if has(target, 'hasHealth') and target:hasHealth() then
      live('status:health', 'Health', function ()
        return fmt(target:getHealth()) .. ' / ' .. fmt(target.healthMax)
      end, 'Structural integrity.')
    end
    if has(target, 'hasShield') and target:hasShield() then
      live('status:shield', 'Shield', function ()
        return fmt(target:getShield()) .. ' / ' .. fmt(target:getShieldMax())
      end, 'Regenerating shield layer.')
    end
    if has(target, 'hasCharge') and target:hasCharge() then
      live('status:charge', 'Capacitor', function ()
        return fmt(target:getCharge()) .. ' / ' .. fmt(target:getChargeMax())
      end, 'Stored energy.')
    end
    if ship then
      local gap = gapTo(target, ship)
      if gap then
        live('status:gap', 'Surface Gap', function () return fmt(gapTo(target, ship)) .. ' u' end,
          'Closest distance between the two surfaces.')
      end
    end
    if has(target, 'getVelocity') then
      live('status:speed', 'Speed', function ()
        local v = target:getVelocity()
        return fmt(math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)) .. ' u/s'
      end, 'Current velocity.')
    end
    return out
  end

  function P.systemsUnits (target, out)
    local count = 0
    if has(target, 'getSockets') then
      local ok, sockets = pcall(target.getSockets, target)
      for i = 1, math.min(#(sockets or {}), 32) do
        local socket = sockets[i]
        local child = socket.child
        if child and not child.deleted then
          count = count + 1
          out[#out + 1] = {
            id = 'module:' .. tostring(child.id or i), entity = child,
            cat = 'module', major = true, label = nameOf(child),
            x = 0, y = 0, r = 12,
            info = { authoritative = true, title = nameOf(child),
              subtitle = tostring(socket.type or 'Module') .. ' hardpoint',
              description = 'Installed module on the target hull.',
              preview = { kind = 'mesh', entity = child },
              stats = { { label = 'Hardpoint', value = tostring(i) } } },
          }
        elseif socket.type then
          count = count + 1
          out[#out + 1] = {
            id = 'socket:' .. tostring(i), cat = 'socket', major = false,
            label = 'Empty ' .. tostring(socket.type),
            x = 0, y = 0, r = 8,
            info = { title = 'Empty Hardpoint',
              subtitle = tostring(socket.type) .. ' socket',
              description = 'No module installed.' },
          }
        end
      end
    elseif has(target, 'getChildren') then
      local ok, children = pcall(target.getChildren, target)
      local limit = math.min(#(children or {}), 24)
      for i = 1, limit do
        local child = children[i]
        out[#out + 1] = {
          id = 'child:' .. tostring(child.id or i), entity = child,
          cat = 'module', major = true, label = nameOf(child),
          x = 0, y = 0, r = 12,
          info = { authoritative = true, title = nameOf(child),
            subtitle = classOf(child), description = 'Attached subsystem.',
            stats = { { label = 'Index', value = tostring(i) } } },
        }
        count = count + 1
      end
      if #(children or {}) > limit then
        infoUnit(out, 'child:more', 'module', 'More',
          tostring(#children - limit) .. ' more', 'Only the first subsystems are listed.')
      end
    end
    if count == 0 then
      infoUnit(out, 'systems:none', 'module', 'No subsystems',
        'None', 'The target exposes no modules or attached children.')
    end
    return out
  end

  local function quoteFor (market, item)
    if not (market and market.quotes) then return nil end
    local ok, quotes = pcall(market.quotes, market)
    if not ok then return nil end
    for i = 1, #quotes do
      if quotes[i].item == item then return quotes[i] end
    end
    return nil
  end

  local function maxBuy (ship, item, market, quote)
    local supply = quote and quote.askCount or 0
    if market and market.depth then
      local ok, depth = pcall(market.depth, market, item)
      if ok and depth then supply = depth.supply or supply end
    end
    local ask = quote and quote.ask or 0
    local balance = ship and Wallet.Balance(ship) or 0
    local byCredits = ask > 0 and math.floor(balance / ask) or 0
    local byCargo = math.huge
    if ship and ship.hasInventory and ship:hasInventory() then
      byCargo = math.floor(ship:getInventoryFree() / math.max(1e-9, item:getMass()))
    end
    return math.max(0, math.min(supply or 0, byCredits, byCargo))
  end

  local function maxSell (ship, item, market, quote)
    local demand = quote and quote.bidCount or 0
    if market and market.depth then
      local ok, depth = pcall(market.depth, market, item)
      if ok and depth then demand = depth.demand or demand end
    end
    local held = ship and ship.getItemCount and ship:getItemCount(item) or 0
    return math.max(0, math.min(demand or 0, held))
  end

  local function priceFor (market, item, count, buying, quote)
    if market and market.priceFor then
      local ok, total = pcall(market.priceFor, market, item, count, buying)
      if ok and total and total > 0 then return total end
    end
    local unit = quote and (buying and quote.ask or quote.bid) or 0
    return (unit or 0) * count
  end

  function P.tradeUnits (target, out)
    if target.hasMarket and target:hasMarket() then
      P.actionUnit(out, target, {
        id = 'trade', nodeId = 'trade:open', label = 'Open Market', cat = 'trade',
        color = GROUP_COLOR.trade,
        description = 'Opens the existing dock market screen for this station.',
      })
      local market = target:getMarket()
      local quotes = market and market.quotes and market:quotes() or {}
      for i = 1, math.min(#quotes, 16) do
        local quote = quotes[i]
        local item = quote.item
        local name = item and item.getName and item:getName() or tostring(item)
        local ctx = P.tradeItemContext(item)
        out[#out + 1] = {
          id = 'trade:item:' .. name, contextId = ctx.id, interactionTarget = target,
          cat = 'trade', major = true, drillable = true, label = name,
          x = 0, y = 0, r = 13,
          info = { title = name, subtitle = 'Market quote',
            description = 'Drill for buy/sell quantities. Quick actions trade one unit.',
            stats = {
              { label = 'Bid', value = quote.bid and fmt(quote.bid) or '--' },
              { label = 'Ask', value = quote.ask and fmt(quote.ask) or '--' },
              { label = 'Depth', value = fmt(quote.bidCount) .. ' / ' .. fmt(quote.askCount) },
            } },
          actions = {
            P.makeAction(target, { id = 'buy:' .. name, label = 'Buy 1',
              item = item, count = 1, cost = quote.ask }),
            P.makeAction(target, { id = 'sell:' .. name, label = 'Sell 1',
              item = item, count = 1 }),
          },
        }
      end
    end
    if target.hasFactory and target:hasFactory() then
      P.actionUnit(out, target, {
        id = 'view_inputs', nodeId = 'trade:inputs', label = 'Factory Inputs',
        cat = 'trade', color = GROUP_COLOR.services,
        description = 'What the production line consumes.',
      })
      P.actionUnit(out, target, {
        id = 'view_outputs', nodeId = 'trade:outputs', label = 'Factory Outputs',
        cat = 'trade', color = GROUP_COLOR.services,
        description = 'What the production line makes.',
      })
    end
    return out
  end

  function P.tradeItemUnits (target, item, out)
    local ship = P.ship()
    local market = target.getMarket and target:getMarket()
    local quote = quoteFor(market, item)
    local name = item:getName()
    local buyMax = maxBuy(ship, item, market, quote)
    local sellMax = maxSell(ship, item, market, quote)
    infoUnit(out, 'trade:book', 'trade', 'Book',
      fmt(quote and quote.bid) .. ' / ' .. fmt(quote and quote.ask),
      'Best bid / best ask. Bid is the price you sell at, ask the price you buy at.')
    local function addTrades (buying, maximum)
      local list = quantities(maximum)
      for i = 1, #list do
        local n = list[i]
        local cost = buying and priceFor(market, item, n, true, quote) or nil
        local proceeds = not buying and priceFor(market, item, n, false, quote) or nil
        local label = (buying and 'Buy ' or 'Sell ') .. n
          .. (cost and cost > 0 and (' (' .. money(cost) .. ' cr)')
            or proceeds and proceeds > 0 and (' (+' .. money(proceeds) .. ' cr)') or '')
        P.actionUnit(out, target, {
          id = (buying and 'buy:' or 'sell:') .. name,
          nodeId = (buying and 'trade:buy:' or 'trade:sell:') .. n,
          label = label, item = item, count = n,
          cost = buying and cost or nil, cat = 'trade',
          confirmLabel = (buying and 'Buy ' or 'Sell ') .. n .. ' ' .. name,
          description = buying and 'Purchase at the market ask.'
            or 'Sell into the market bid.',
        })
      end
      if #list == 0 then
        infoUnit(out, buying and 'trade:nobuy' or 'trade:nosell', 'trade',
          buying and 'No buy capacity' or 'No sell capacity', '0',
          buying and 'No stock, cargo space or credits.'
            or 'No demand or cargo held.')
      end
    end
    addTrades(true, buyMax)
    addTrades(false, sellMax)
    return out
  end

  function P.servicesUnits (target, out)
    local ship = P.ship()
    if target.hasDockable and target:hasDockable() then
      if ship then
        local okCost, repairCost = pcall(Progression.RepairCost, ship)
        if okCost and repairCost and repairCost > 0 then
          P.actionUnit(out, target, {
            id = 'repair', nodeId = 'service:repair', label = 'Repair Hull',
            cat = 'service', color = GROUP_COLOR.services, cost = repairCost,
            confirmLabel = 'Repair Hull',
            description = 'Dock and repair hull and shields; charged at the berth.',
            stats = { { label = 'Cost', value = money(repairCost) .. ' cr' } },
          })
        else
          infoUnit(out, 'service:repair', 'service', 'Repair',
            'No damage', 'Hull and shields are already at full strength.',
            GROUP_COLOR.services)
        end
        local function upgrade (moduleType)
          local equipmentId = Progression.NextEquipment(ship, moduleType)
          local def = ShipEquipment.Get(equipmentId)
          if not def then return end
          local ok, cost = pcall(Progression.RefitCost, ship, moduleType, nil, equipmentId)
          P.actionUnit(out, target, {
            id = 'refit', nodeId = 'service:refit:' .. tostring(moduleType),
            label = 'Upgrade to ' .. def.name, cat = 'service',
            color = GROUP_COLOR.services, cost = ok and cost or 0,
            moduleType = moduleType, equipment = equipmentId,
            confirmLabel = 'Upgrade to ' .. def.name,
            description = 'Replaces the lowest-tier module with this one.',
            stats = { { label = 'Cost', value = money(ok and cost or 0) .. ' cr' } },
          })
        end
        upgrade(SocketType.Turret)
        upgrade(SocketType.Thruster)
      else
        infoUnit(out, 'service:repair', 'service', 'Repair',
          'No ship', 'No controlling ship to service.', GROUP_COLOR.services)
      end
    end
    if target.hasFactory and target:hasFactory() then
      infoUnit(out, 'service:production', 'service', 'Production',
        'Automatic', 'Factory lines run on their own; input and output details are under Trade.',
        GROUP_COLOR.services)
    end
    if target.hasMarket and target:hasMarket() then
      infoUnit(out, 'service:market', 'service', 'Market',
        'Dock required', 'Trade opens the market screen; the station must be docked.',
        GROUP_COLOR.services)
    end
    if not (target.hasDockable and target:hasDockable())
      and not (target.hasFactory and target:hasFactory())
      and not (target.hasMarket and target:hasMarket()) then
      infoUnit(out, 'service:none', 'service', 'No services',
        'None', 'This target offers no station services.')
    end
    return out
  end

  function P.socialUnits (target, out)
    P.actionUnit(out, target, {
      id = 'hail', nodeId = 'social:hail', label = 'Hail', cat = 'social',
      color = GROUP_COLOR.social,
      description = 'Open a communication channel (not implemented yet).',
    })
    if target.hasDockable and target:hasDockable() and target.getDocked then
      local ok, docked = pcall(target.getDocked, target)
      for i = 1, math.min(#(docked or {}), 12) do
        local d = docked[i]
        out[#out + 1] = {
          id = 'docked:' .. tostring(d.id or i), entity = d, cat = 'asset',
          major = true, label = nameOf(d), x = 0, y = 0, r = 12,
          info = { authoritative = true, title = nameOf(d),
            subtitle = 'Docked vessel', description = 'Currently docked at this station.',
            stats = { { label = 'Class', value = classOf(d) } } },
        }
      end
    end
    return out
  end

  function P.navigationUnits (target, out)
    P.actionUnit(out, target, {
      id = 'goto', nodeId = 'nav:goto', label = 'Set Course',
      cat = 'nav', color = GROUP_COLOR.navigation,
      description = 'Fly to the target and stop within range.',
    })
    P.actionUnit(out, target, {
      id = 'target', nodeId = 'nav:target', label = 'Lock Target',
      cat = 'nav', color = GROUP_COLOR.navigation,
      description = 'Make this the ship target.',
    })
    if target.hasDockable and target:hasDockable() then
      P.actionUnit(out, target, {
        id = 'dock', nodeId = 'nav:dock', label = 'Dock',
        cat = 'nav', color = GROUP_COLOR.navigation,
        description = 'Approach and dock at the target.',
      })
    end
    if target.isWormhole then
      P.actionUnit(out, target, {
        id = 'travel', nodeId = 'nav:travel', label = 'Approach Gate',
        cat = 'nav', color = GROUP_COLOR.navigation,
        description = 'Approach the jumpgate and jump through.',
      })
    end
    local nav = P.commands and P.commands.navigation and P.commands:navigation()
    if nav then
      infoUnit(out, 'nav:active', 'nav', 'Active Route',
        nav.status or 'active',
        string.format('%s%s', nav.distance and ('Distance ' .. fmt(nav.distance) .. ' u. ') or '',
          nav.eta and ('ETA ' .. fmt(nav.eta) .. ' s.') or ''),
        GROUP_COLOR.navigation)
    end
    return out
  end

  function P.children (ctx, isRoot)
    local out = P._units
    for i = #out, 1, -1 do out[i] = nil end
    local target = P.root.target

    if ctx == P.root then
      if not target then
        out[1] = {
          id = 'interact:none', cat = 'system', major = true,
          label = 'No target selected', x = 0, y = 0, r = 16,
          info = { title = 'No target selected',
            subtitle = 'Interaction needs a subject',
            description = 'Lock a target, click a node on the map and choose '
              .. 'Interact, or dock at a station.' },
        }
        return out
      end
      local caps = P.capabilities(target)
      for _, group in ipairs(GROUP_ORDER) do
        if caps[group] then
          local groupCtx = P.groupContext(group)
          out[#out + 1] = {
            id = 'group:' .. group, contextId = groupCtx.id,
            label = GROUP_LABEL[group], cat = 'system', major = true,
            drillable = true, x = 0, y = 0, r = 18,
            color = GROUP_COLOR[group],
            info = { title = GROUP_LABEL[group],
              subtitle = nameOf(target),
              description = 'Capabilities the target exposes for this interaction.' },
          }
        end
      end
      return out
    end

    if not target then return out end
    if ctx.tradeItem then return P.tradeItemUnits(target, ctx.tradeItem, out) end
    if ctx.group == 'identity' then return P.identityUnits(target, out) end
    if ctx.group == 'status' then return P.statusUnits(target, out) end
    if ctx.group == 'systems' then return P.systemsUnits(target, out) end
    if ctx.group == 'trade' then return P.tradeUnits(target, out) end
    if ctx.group == 'services' then return P.servicesUnits(target, out) end
    if ctx.group == 'social' then return P.socialUnits(target, out) end
    if ctx.group == 'navigation' then return P.navigationUnits(target, out) end
    return out
  end

  function P.links (ctx, nodes)
    local out = {}
    if ctx.isInteractionContext then
      local ids = {}
      for id in pairs(nodes or {}) do ids[#ids + 1] = id end
      table.sort(ids, function (a, b) return tostring(a) < tostring(b) end)
      for i = 1, #ids do out[#out + 1] = { a = '__hub', b = ids[i], kind = 'lane' } end
    end
    return out
  end

  function P.drillable (ctx)
    return ctx ~= nil and ctx.isInteractionContext == true
  end

  function P.resolveContext (id)
    return P.contexts[id]
  end

  function P.classify (entity)
    if not entity or entity.deleted then return false end
    if entity.isInteractionContext then return true, true, 'system' end
    return true, true, 'station'
  end

  function P.noDrillReason () return nil end

  function P.categories ()
    return {
      { id = 'system', label = 'Capability', shape = 'ring' },
      { id = 'identity', label = 'Identity', shape = 'ring' },
      { id = 'stat', label = 'Reading', shape = 'dot' },
      { id = 'module', label = 'Subsystem', shape = 'diamond' },
      { id = 'trade', label = 'Trade', shape = 'ring' },
      { id = 'service', label = 'Service', shape = 'ring' },
      { id = 'social', label = 'Social', shape = 'ring' },
      { id = 'nav', label = 'Navigation', shape = 'diamond' },
      { id = 'asset', label = 'Vessel', shape = 'diamond' },
      { id = 'socket', label = 'Hardpoint', shape = 'ring' },
    }
  end

  function P.palette ()
    return {
      system   = { r = 0.50, g = 0.80, b = 1.00, a = 0.90 },
      identity = GROUP_COLOR.identity,
      stat     = { r = 0.45, g = 0.95, b = 0.65, a = 0.90 },
      module   = { r = 0.45, g = 0.85, b = 1.00, a = 0.95 },
      trade    = GROUP_COLOR.trade,
      service  = GROUP_COLOR.services,
      social   = GROUP_COLOR.social,
      nav      = GROUP_COLOR.navigation,
      asset    = { r = 0.50, g = 0.92, b = 0.80, a = 0.95 },
      socket   = { r = 0.35, g = 0.50, b = 0.65, a = 0.55 },
    }
  end

  return P
end

return Provider
