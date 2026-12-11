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
local NodeGraphUtil = require('UI.NodeGraphUtil')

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

  -- An action node: one intent, validated once for the badge and again by
  -- the router when it runs (the badge is advisory only).
  function P.actionUnit (out, target, spec)
    local action = {
      id = spec.id, label = spec.label,
      item = spec.item, count = spec.count,
    }
    local ok, why
    if spec.unavailable then
      ok, why = false, spec.unavailable
    elseif P.commands then
      ok, why = P.commands:validate(action, { interactionTarget = target })
    else
      ok = true
    end
    action.enabled = ok
    action.reason = why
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
        local stats = {
          { label = 'Bid', value = quote.bid and fmt(quote.bid) or '--' },
          { label = 'Ask', value = quote.ask and fmt(quote.ask) or '--' },
          { label = 'Depth', value = fmt(quote.bidCount) .. ' / ' .. fmt(quote.askCount) },
        }
        P.actionUnit(out, target, {
          id = 'buy:' .. name, nodeId = 'trade:buy:' .. name,
          label = 'Buy ' .. name, item = item, count = 1, cat = 'trade',
          stats = stats, subtitle = 'One unit at the best ask',
        })
        P.actionUnit(out, target, {
          id = 'sell:' .. name, nodeId = 'trade:sell:' .. name,
          label = 'Sell ' .. name, item = item, count = 1, cat = 'trade',
          stats = stats, subtitle = 'One unit at the best bid',
        })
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

  function P.servicesUnits (target, out)
    if target.hasDockable and target:hasDockable() then
      infoUnit(out, 'service:repair', 'service', 'Repair',
        'Docking service', 'Hull repair arrives with the transactions phase.',
        GROUP_COLOR.services)
      infoUnit(out, 'service:refit', 'service', 'Refit',
        'Docking service', 'Refit and upgrades arrive with the transactions phase.',
        GROUP_COLOR.services)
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
