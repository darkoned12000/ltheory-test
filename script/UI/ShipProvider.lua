-- ShipProvider -- read-only node data for the Ship View.
--
-- The graph is about the PLAYER's ship: systems, modules and status. A node is
-- either backed by a live entity (hull, turret, thruster) or is a virtual
-- context with its own info. Nothing here mutates the ship: actions are intent
-- strings for the command router (docs/ltheory-nodeui-part3.md).
--
-- Methods are plain functions on the provider table (called with dot, like
-- GraphProvider.system), so a provider instance owns its own state.

local ShipEquipment = require('Game.ShipEquipment')
local TargetInfo = require('Game.TargetInfo')
local Cargo = require('Game.Cargo')
local Wallet = require('Game.ProgressionWallet')
local NodeActions = require('UI.NodeActions')
local NodeGraphUtil = require('UI.NodeGraphUtil')
require('Game.Content')
local Item = require('Game.Item')

local Provider = {}

-- Severity ramp for the overall damage indicator (the user-facing thresholds).
local GREEN  = { r = 0.35, g = 0.95, b = 0.55, a = 0.95 }
local YELLOW = { r = 1.00, g = 0.85, b = 0.30, a = 0.95 }
local ORANGE = { r = 1.00, g = 0.55, b = 0.20, a = 0.95 }
local RED    = { r = 1.00, g = 0.25, b = 0.30, a = 0.95 }

local MODULE_COLORS = {
  Turret   = { r = 1.00, g = 0.58, b = 0.32, a = 0.95 },
  Thruster = { r = 0.45, g = 0.95, b = 0.75, a = 0.95 },
  Generator = { r = 0.95, g = 0.82, b = 0.35, a = 0.95 },
}

local KIND_ORDER = { 'Raw', 'Gas', 'Refined', 'Byproduct', 'Other' }
local KIND_LABEL = {
  Raw = 'Raw Materials', Gas = 'Captured Gases', Refined = 'Refined Goods',
  Byproduct = 'Byproducts', Other = 'Other',
}

local CREDIT_COLOR = { r = 1.00, g = 0.82, b = 0.30, a = 0.95 }
local ORG_COLOR    = { r = 0.95, g = 0.72, b = 0.42, a = 0.95 }
local ASSET_COLOR  = { r = 0.50, g = 0.92, b = 0.80, a = 0.95 }
local ITEM_COLOR   = { r = 0.55, g = 0.82, b = 1.00, a = 0.95 }
local FRIENDLY_COLOR = { r = 0.35, g = 0.95, b = 0.55, a = 0.95 }
local NEUTRAL_COLOR  = { r = 0.55, g = 0.78, b = 0.95, a = 0.95 }
local HOSTILE_COLOR  = { r = 1.00, g = 0.30, b = 0.34, a = 0.95 }

-- Thousands separators for credit balances ('12400' -> '12,400').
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

local function signed (n)
  n = tonumber(n) or 0
  return string.format('%+d', math.floor(n + 0.5))
end

local function attitude (value)
  if value >= 0.5 then return 'Friendly' end
  if value <= -0.5 then return 'Hostile' end
  return 'Neutral'
end

local function attitudeColor (value)
  if value >= 0.5 then return FRIENDLY_COLOR end
  if value <= -0.5 then return HOSTILE_COLOR end
  return NEUTRAL_COLOR
end

local function standingColor (value)
  if value > 0 then return FRIENDLY_COLOR end
  if value < 0 then return HOSTILE_COLOR end
  return NEUTRAL_COLOR
end

-- A readable name for a disposition target: entities go through the shared
-- target naming, anything else falls back to its id / index.
local function dispositionName (target, index)
  if target == nil then return 'Contact #' .. tostring(index) end
  local ok, name = pcall(TargetInfo.Name, target)
  if ok and name and name ~= '' and name ~= 'Object' then return name end
  if type(target) == 'table' and (target.id or target.name) then
    return tostring(target.name or target.id)
  end
  return tostring(target)
end

local kindCache
local function itemKind (item)
  if not kindCache then
    kindCache = {}
    for _, it in ipairs(Item.T1 or {}) do kindCache[it] = 'Raw' end
    for _, it in ipairs(Item.Gas or {}) do kindCache[it] = 'Gas' end
    for _, it in ipairs(Item.T2 or {}) do kindCache[it] = 'Refined' end
    if Item.Waste then kindCache[Item.Waste] = 'Byproduct' end
  end
  return kindCache[item] or 'Other'
end

local function context (id, label, layout)
  return {
    id = id, label = label, layout = layout,
    isShipViewContext = true,
    hasChildren = function () return true end,
  }
end

local function fmt (n, pattern)
  return string.format(pattern or '%.0f', tonumber(n) or 0)
end

local function clear (out)
  for i = #out, 1, -1 do out[i] = nil end
  return out
end

local function sortIds (nodes)
  local ids = {}
  for id in pairs(nodes or {}) do ids[#ids + 1] = id end
  table.sort(ids, function (a, b) return tostring(a) < tostring(b) end)
  return ids
end

-- Socket positions live in ship-local 3D space. The map plane is the hull's
-- X/Z (a top-down schematic); world Y becomes Holo depth.
local function socketPoint (socket)
  local p = socket and socket.pos
  if not p then return 0, 0, 0 end
  return tonumber(p.x) or 0, tonumber(p.z) or 0, tonumber(p.y) or 0
end

function Provider.Create (player, commands)
  local P = {
    player = player,
    commands = commands,
    _units = {},
    contexts = {},
  }
  P.root = context('ship:root', 'Ship', 'radial')
  P.contexts[P.root.id] = P.root
  P.contexts['ship:systems'] = context('ship:systems', 'Ship Systems', 'spatial')
  P.contexts['ship:status'] = context('ship:status', 'Status', 'rectilinear')
  P.contexts['ship:inventory'] = context('ship:inventory', 'Ship Inventory', 'rectilinear')
  P.contexts['ship:character'] = context('ship:character', 'Character', 'radial')
  P.contexts['ship:relations'] = context('ship:relations', 'Relations', 'radial')
  P.contexts['ship:assets'] = context('ship:assets', 'Assets', 'rectilinear')

  function P.ship ()
    if not player then return nil end
    local ship = player.getControlling and player:getControlling() or nil
    if not ship and player.getPrimaryShip then ship = player:getPrimaryShip() end
    return ship
  end

  function P.rootContext () return P.root end

  -- Overall damage: the WORST of the hull, the shield and every installed
  -- module, so a damaged hardpoint pulls the Status indicator down with the
  -- hull. 1.0 = pristine, 0.0 = destroyed.
  function P.overall (ship)
    local worst = 1
    if ship.hasHealth and ship:hasHealth() then
      worst = math.min(worst, (ship.health or 0) / math.max(1, ship.healthMax or 1))
    end
    if ship.hasShield and ship:hasShield() then
      worst = math.min(worst, ship:getShield() / math.max(1, ship:getShieldMax()))
    end
    local sockets = ship.getSockets and ship:getSockets() or ship.sockets or {}
    for i = 1, #sockets do
      local child = sockets[i].child
      if child and not child.deleted and child.hasHealth and child:hasHealth() then
        worst = math.min(worst, (child.health or 0) / math.max(1, child.healthMax or 1))
      end
    end
    return math.max(0, math.min(1, worst))
  end

  function P.severityColor (ship)
    local v = P.overall(ship)
    if v >= 0.75 then return GREEN end
    if v >= 0.5 then return YELLOW end
    if v >= 0.25 then return ORANGE end
    return RED
  end

  function P.groupContext (kind)
    local id = 'ship:inventory:' .. kind
    local ctx = P.contexts[id]
    if not ctx then
      ctx = context(id, KIND_LABEL[kind] or kind, 'rectilinear')
      ctx.groupKind = kind
      P.contexts[id] = ctx
    end
    return ctx
  end

  -- One detail context per commodity stack. Keyed by the item's canonical
  -- name (items are singletons, and names are unique in Content.lua).
  function P.itemContext (item, kind)
    local id = 'ship:item:' .. tostring(item:getName())
    local ctx = P.contexts[id]
    if not ctx then
      ctx = context(id, item:getName(), 'rectilinear')
      ctx.item, ctx.itemKind = item, kind
      P.contexts[id] = ctx
    end
    return ctx
  end

  function P.dispositionContext ()
    local id = 'ship:relations:dispositions'
    local ctx = P.contexts[id]
    if not ctx then
      ctx = context(id, 'Dispositions', 'rectilinear')
      ctx.listDispositions = true
      P.contexts[id] = ctx
    end
    return ctx
  end

  function P.hullUnit (ship)
    local stats = {}
    if ship.hasHealth and ship:hasHealth() then
      stats[#stats + 1] = { label = 'Hull',
        getValue = function () return fmt(ship:getHealth()) .. ' / ' .. fmt(ship.healthMax) end }
    end
    if ship.hasShield and ship:hasShield() then
      stats[#stats + 1] = { label = 'Shield',
        getValue = function () return fmt(ship:getShield()) .. ' / ' .. fmt(ship:getShieldMax()) end }
    end
    if ship.hasCharge and ship:hasCharge() then
      stats[#stats + 1] = { label = 'Charge',
        getValue = function () return fmt(ship:getCharge()) .. ' / ' .. fmt(ship:getChargeMax()) end }
    end
    local radius = 22
    if ship.getRadius then
      local ok, r = pcall(ship.getRadius, ship)
      if ok and r then radius = math.max(20, math.min(32, r * 0.03)) end
    end
    return {
      id = 'ship:hull', entity = ship, cat = 'hull', major = true,
      label = TargetInfo.Name(ship), x = 0, y = 0,
      layoutX = 0, layoutY = 0, layoutZ = 0, r = radius,
      info = {
        authoritative = true,
        title = TargetInfo.Name(ship), subtitle = 'Hull',
        description = 'The controlling ship. Modules are installed on its hardpoints; '
          .. 'status values are live.',
        preview = { kind = 'mesh', entity = ship },
        stats = stats,
      },
      actions = { { id = 'inspect', label = 'Inspect' } },
    }
  end

  function P.moduleUnit (socket, index)
    local child = socket.child
    local px, py, pz = socketPoint(socket)
    if not child or child.deleted then
      return {
        id = 'socket:' .. tostring(index), cat = 'socket', major = false,
        label = 'Empty ' .. tostring(socket.type or 'Module') .. ' Hardpoint',
        x = px, y = py, layoutX = px, layoutY = py, layoutZ = pz, r = 8,
        info = { title = 'Empty Hardpoint',
          subtitle = tostring(socket.type or 'Module') .. ' socket',
          description = 'No module installed in this hardpoint.' },
      }
    end
    local def = ShipEquipment.Get(child.equipmentId)
    local stats = {}
    if def then
      stats[#stats + 1] = { label = 'Tier', value = tostring(def.tier or 1) }
      if def.damage then stats[#stats + 1] = { label = 'Damage', value = fmt(def.damage) } end
      if def.range then stats[#stats + 1] = { label = 'Range', value = fmt(def.range) .. ' u' } end
      if def.thrust then stats[#stats + 1] = { label = 'Thrust', value = 'x' .. fmt(def.thrust, '%.2f') } end
    end
    if child.hasHealth and child:hasHealth() then
      stats[#stats + 1] = { label = 'Hull',
        getValue = function () return fmt(child:getHealth()) .. ' / ' .. fmt(child.healthMax) end }
    end
    return {
      id = 'module:' .. tostring(child.id), entity = child, cat = 'module',
      major = true, label = def and def.name or tostring(socket.type or 'Module'),
      color = MODULE_COLORS[socket.type],
      x = px, y = py, layoutX = px, layoutY = py, layoutZ = pz, r = 14,
      info = {
        authoritative = true,
        title = def and def.name or tostring(socket.type or 'Module'),
        subtitle = tostring(socket.type or 'Module') .. ' / Hardpoint ' .. tostring(index),
        description = 'An installed ship module. Equipment tier and stats come from '
          .. 'the canonical ShipEquipment definitions.',
        preview = { kind = 'mesh', entity = child },
        stats = stats,
      },
      actions = { { id = 'inspect', label = 'Inspect' } },
    }
  end

  function P.capacityUnit (ship)
    local used, capacity, free = Cargo.Summary(ship)
    return {
      id = 'cargo:capacity', cat = 'cargo', major = true, label = 'Cargo Hold',
      x = 0, y = 0, r = 16,
      info = { title = 'Cargo Hold', subtitle = 'Inventory capacity',
        description = 'Total mass held against the hull capacity.',
        stats = {
          { label = 'Used', value = fmt(used) },
          { label = 'Capacity', value = fmt(capacity) },
          { label = 'Free', value = fmt(free) },
        } },
    }
  end

  function P.groupUnit (kind, lines)
    P.groupContext(kind)
    local stacks, count, mass = 0, 0, 0
    for i = 1, #lines do
      local line = lines[i]
      if itemKind(line.item) == kind then
        stacks, count, mass = stacks + 1, count + line.count, mass + line.mass
      end
    end
    return {
      id = 'cargo:group:' .. kind, contextId = 'ship:inventory:' .. kind,
      cat = 'cargoGroup', major = true, drillable = true,
      label = KIND_LABEL[kind] or kind, x = 0, y = 0, r = 16,
      info = { title = KIND_LABEL[kind] or kind, subtitle = 'Cargo group',
        description = 'Commodities of this type carried in the hold.',
        stats = {
          { label = 'Stacks', value = tostring(stacks) },
          { label = 'Units', value = fmt(count) },
          { label = 'Mass', value = fmt(mass) },
        } },
    }
  end

  function P.cargoUnit (line, kind)
    local item, count = line.item, line.count
    local itemCtx = P.itemContext(item, kind)
    return {
      id = 'cargo:' .. tostring(item:getName()), cat = 'cargo', major = true,
      item = item, count = count,
      contextId = itemCtx.id, drillable = true,
      label = string.format('%s x%d', line.name, count),
      x = 0, y = 0, r = math.max(8, math.min(18, 6 + math.sqrt(count))),
      info = { title = line.name,
        subtitle = (KIND_LABEL[kind] or kind) .. ' commodity',
        description = 'A stack in the ship cargo hold. Drill for the full item sheet.',
        stats = {
          { label = 'Count', value = tostring(count) },
          { label = 'Unit mass', value = fmt(item:getMass(), '%.2f') },
          { label = 'Total mass', value = fmt(line.mass) },
          { label = 'Energy', value = fmt(item:getEnergy(), '%.2f') },
        } },
      actions = { { id = 'inspect', label = 'Inspect' } },
    }
  end

  function P.statusUnits (ship, out)
    local function add (id, label, value, detail, color)
      out[#out + 1] = {
        id = id, cat = 'stat', major = true, label = label, x = 0, y = 0, r = 12,
        color = color,
        info = { title = label, subtitle = 'Ship status', description = detail or '',
          stats = { { label = 'Value', value = value } } },
      }
    end
    if ship.hasHealth and ship:hasHealth() then
      add('stat:hull', 'Hull Integrity',
        fmt(ship:getHealth()) .. ' / ' .. fmt(ship.healthMax),
        'Structural health. At zero the ship is destroyed.', P.severityColor(ship))
    end
    if ship.hasShield and ship:hasShield() then
      add('stat:shield', 'Shield',
        fmt(ship:getShield()) .. ' / ' .. fmt(ship:getShieldMax()),
        'Regenerating shield layer; absorbs damage before the hull.')
    end
    if ship.hasCharge and ship:hasCharge() then
      add('stat:charge', 'Capacitor',
        fmt(ship:getCharge()) .. ' / ' .. fmt(ship:getChargeMax()),
        'Stored energy for weapons and systems.')
    end
    add('stat:dps', 'Weapon DPS', fmt(ShipEquipment.WeaponDps(ship), '%.1f'),
      'Summed damage per second of all installed turrets.')
    local thrust = ShipEquipment.ThrustFactors(ship)
    add('stat:thrust', 'Thrust', 'x' .. fmt(thrust.thrust, '%.2f'),
      'Average thrust multiplier across installed thrusters.')
    if ship.getTopSpeed then
      local ok, speed = pcall(ship.getTopSpeed, ship)
      if ok and speed then
        add('stat:speed', 'Top Speed', fmt(speed), 'Current maximum speed with this loadout.')
      end
    end
    return out
  end

  -- Detail sheet for one commodity stack: the numbers the two-line info card
  -- cannot fit, one value per node so each is readable on its own.
  function P.itemDetailUnits (ctx, ship, out)
    local item, kind = ctx.item, ctx.itemKind
    local count, mass = 0, 0
    if ship then
      local lines = Cargo.Lines(ship)
      for i = 1, #lines do
        if lines[i].item == item then count, mass = lines[i].count, lines[i].mass end
      end
    end
    local function add (id, label, value, detail)
      out[#out + 1] = {
        id = id, cat = 'item', major = true, label = label, x = 0, y = 0, r = 10,
        color = ITEM_COLOR,
        info = { title = label, subtitle = item:getName(),
          description = detail or '',
          stats = { { label = 'Value', value = tostring(value) } } },
      }
    end
    add('item:count', 'Count', tostring(count), 'Units in the hold this frame.')
    add('item:mass', 'Unit Mass', fmt(item:getMass(), '%.2f'), 'Mass of one unit.')
    add('item:total', 'Total Mass', fmt(mass), 'Count x unit mass.')
    add('item:energy', 'Energy Density', fmt(item:getEnergyDensity(), '%.2f'),
      'Stored energy per unit of mass.')
    local price = Item.Price and Item.Price[item]
    if price then
      add('item:price', 'Unit Value', money(price) .. ' cr', 'Anchor market price.')
      add('item:value', 'Stack Value', money(price * count) .. ' cr',
        'Anchor price x units held.')
    end
    add('item:kind', 'Classification', KIND_LABEL[kind] or kind,
      'Commodity tier used by the market and the filters.')

    -- Transactions: transfer to the station you are docked at, or jettison.
    -- Both go through the router, so the confirmation and the final check
    -- live there; these nodes only carry the intent and the quantity.
    local station = ship and ship.getParent and ship:getParent() or nil
    if station and not (station.hasInventory and station:hasInventory()) then
      station = nil
    end
    if count > 0 then
      local list = NodeActions.quantities(count)
      for i = 1, #list do
        local n = list[i]
        if station then
          local transfer = NodeActions.make(P.commands, station, {
            id = 'transfer', label = 'Transfer ' .. n, item = item, count = n,
            confirmLabel = 'Transfer ' .. n .. ' x ' .. item:getName(),
          })
          out[#out + 1] = {
            id = 'cargo:transfer:' .. n, interactionTarget = station,
            cat = 'item', major = true, label = 'Transfer ' .. n, x = 0, y = 0, r = 11,
            color = ITEM_COLOR, actions = { transfer },
            info = { title = 'Transfer ' .. n, subtitle = item:getName(),
              description = 'Move units from the ship hold to the docked station.',
              stats = { { label = 'Units', value = tostring(n) } } },
          }
        end
        local jettison = NodeActions.make(P.commands, ship, {
          id = 'jettison', label = 'Jettison ' .. n, item = item, count = n,
          dangerous = true, confirmLabel = 'Jettison ' .. n .. ' x ' .. item:getName(),
        })
        out[#out + 1] = {
          id = 'cargo:jettison:' .. n, interactionTarget = ship,
          cat = 'item', major = true, label = 'Jettison ' .. n, x = 0, y = 0, r = 11,
          color = RED, actions = { jettison },
          info = { title = 'Jettison ' .. n, subtitle = item:getName(),
            description = 'Drop units out of the hold. This cannot be undone.',
            stats = { { label = 'Units', value = tostring(n) } } },
        }
      end
    end
    return out
  end

  function P.characterUnits (ship, out)
    local balance = ship and Wallet.Balance(ship) or 0
    local holder, isItem
    if ship then holder, isItem = Wallet.Destination(ship) end
    local holderName = 'ship'
    if holder then
      local ok, name = pcall(TargetInfo.Name, holder)
      holderName = (ok and name ~= '' and name) or tostring(holder.id or 'ship')
    end
    out[#out + 1] = {
      id = 'credit:balance', cat = 'credit', major = true, label = 'Credits',
      x = 0, y = 0, r = 18, color = CREDIT_COLOR,
      info = { title = 'Credits', subtitle = money(balance) .. ' cr',
        description = 'Liquid funds the wallet resolver can spend for this ship.',
        stats = {
          { label = 'Balance', value = money(balance) .. ' cr' },
          { label = 'Stored as', value = isItem and 'Credit item' or 'Credits component' },
          { label = 'Holder', value = holderName },
        } },
    }
    return out
  end

  function P.relationsUnits (player, out)
    local standing = player and player.organizationStanding or {}
    local current = player and player.getOrganization and player:getOrganization() or nil
    local ids, seen = {}, {}
    for id in pairs(standing) do ids[#ids + 1] = id; seen[id] = true end
    if current and not seen[current] then ids[#ids + 1] = current end
    table.sort(ids, function (a, b) return tostring(a) < tostring(b) end)

    if #ids == 0 then
      out[#out + 1] = {
        id = 'org:independent', cat = 'org', major = true, label = 'Independent',
        x = 0, y = 0, r = 14, color = NEUTRAL_COLOR,
        info = { title = 'Independent', subtitle = 'No organisation',
          description = 'The player is not affiliated with an organisation.',
          stats = { { label = 'Standing', value = '0' } } },
      }
    end
    for i = 1, #ids do
      local id = ids[i]
      local value
      if player and player.getOrganizationStanding then
        value = player:getOrganizationStanding(id)
      else
        value = tonumber(standing[id]) or 0
      end
      out[#out + 1] = {
        id = 'org:' .. tostring(id), cat = 'org', major = true,
        label = tostring(id) .. ' ' .. signed(value), x = 0, y = 0, r = 14,
        color = standingColor(value),
        info = { title = tostring(id),
          subtitle = id == current and 'Your organisation' or 'Organisation',
          description = 'Standing the player holds with this organisation.',
          stats = {
            { label = 'Standing', value = signed(value) },
            { label = 'Attitude', value = value > 0 and 'Positive'
                or value < 0 and 'Negative' or 'Neutral' },
          } },
      }
    end

    -- Dispositions are per entity, not per organisation, so they get a
    -- summary here and their own drilled list.
    local disp = player and player.dispositions or {}
    local count, sum, friendly, hostile = 0, 0, 0, 0
    for _, v in pairs(disp) do
      v = tonumber(v) or 0
      count, sum = count + 1, sum + v
      if v >= 0.5 then friendly = friendly + 1
      elseif v <= -0.5 then hostile = hostile + 1 end
    end
    local avg = count > 0 and sum / count or 0
    local ctx = P.dispositionContext()
    out[#out + 1] = {
      id = 'disposition:summary', cat = 'org', major = true,
      label = 'Dispositions (' .. count .. ')', x = 0, y = 0, r = 16,
      color = attitudeColor(avg), contextId = ctx.id, drillable = count > 0,
      info = { title = 'Dispositions', subtitle = 'Per-entity relations',
        description = 'How other entities regard the player. Drill for the '
          .. 'contact list.',
        stats = {
          { label = 'Contacts', value = tostring(count) },
          { label = 'Average', value = string.format('%.2f', avg) },
          { label = 'Friendly / hostile', value = friendly .. ' / ' .. hostile },
        } },
    }
    return out
  end

  function P.dispositionUnits (player, out)
    local entries = {}
    for target, value in pairs(player and player.dispositions or {}) do
      entries[#entries + 1] = { target = target, value = tonumber(value) or 0 }
    end
    table.sort(entries, function (a, b)
      return dispositionName(a.target, 0) < dispositionName(b.target, 0)
    end)
    for i = 1, #entries do
      local entry = entries[i]
      local name = dispositionName(entry.target, i)
      local key = type(entry.target) == 'table' and (entry.target.id or name) or name
      out[#out + 1] = {
        id = 'disp:' .. i .. ':' .. tostring(key), cat = 'org', major = true,
        label = name .. ' ' .. string.format('%.2f', entry.value),
        x = 0, y = 0, r = 12, color = attitudeColor(entry.value),
        info = { title = name, subtitle = attitude(entry.value),
          description = 'Disposition towards the player entity.',
          stats = {
            { label = 'Value', value = string.format('%.2f', entry.value) },
            { label = 'Attitude', value = attitude(entry.value) },
          } },
      }
    end
    if #entries == 0 then
      out[#out + 1] = {
        id = 'disp:none', cat = 'stat', major = true, label = 'No known contacts',
        x = 0, y = 0, r = 10,
        info = { title = 'No known contacts',
          subtitle = 'Nothing has a disposition yet', description = '' },
      }
    end
    return out
  end

  function P.assetUnits (player, ship, out)
    local list = {}
    if player and player.iterAssets then
      for asset in player:iterAssets() do list[#list + 1] = asset end
    elseif player and player.getAssets then
      local assets = player:getAssets() or {}
      for i = 1, #assets do list[#list + 1] = assets[i] end
    end
    for i = 1, #list do
      local asset = list[i]
      local name = TargetInfo.Name(asset)
      if name == '' or name == 'Object' then name = 'Asset #' .. i end
      local stats = { { label = 'Type', value = tostring(asset.typeName or 'Asset') } }
      if asset.isAlive then
        stats[#stats + 1] = { label = 'Status',
          value = asset:isAlive() and 'Operational' or 'Destroyed' }
      end
      local nav = ship and NodeGraphUtil.navTo(asset, ship)
      if nav then
        stats[#stats + 1] = { label = 'Distance', value = fmt(nav.d3) .. ' u' }
        if nav.bearing then
          stats[#stats + 1] = { label = 'Bearing',
            value = tostring(NodeGraphUtil.bearingLabel(nav.bearing)) }
        end
      end
      out[#out + 1] = {
        id = 'asset:' .. tostring(asset.id or i), entity = asset, cat = 'asset',
        major = true, label = name, x = 0, y = 0, r = 14, color = ASSET_COLOR,
        info = { authoritative = true, title = name, subtitle = 'Owned asset',
          description = 'An entity registered to the player.',
          stats = stats },
      }
    end
    if #list == 0 then
      out[#out + 1] = {
        id = 'asset:none', cat = 'asset', major = true, label = 'No registered assets',
        x = 0, y = 0, r = 10, color = NEUTRAL_COLOR,
        info = { title = 'Assets', subtitle = 'Nothing registered',
          description = 'The player owns no fleet ships, stations or bases yet.' },
      }
    end
    return out
  end

  function P.children (ctx, isRoot)
    local out = clear(P._units)
    local ship = P.ship()
    if ctx == P.root then
      out[1] = {
        id = 'ship:systems', contextId = 'ship:systems', label = 'Ship Systems',
        cat = 'system', filter = 'systems', major = true, drillable = true, x = 0, y = 0, r = 18,
        info = { title = 'Ship Systems', subtitle = 'Modules and hardpoints',
          description = 'Hull, installed modules and empty hardpoints, laid out '
            .. 'where they sit on the hull.' },
      }
      out[2] = {
        id = 'ship:status', contextId = 'ship:status', label = 'Status',
        cat = 'system', filter = 'status', major = true, drillable = true, x = 0, y = 0, r = 16,
        -- Overall damage indicator: worst of hull, shield and module health.
        color = ship and P.severityColor(ship) or nil,
        info = { title = 'Status', subtitle = 'Live ship values',
          description = 'Hull, shield, capacitor, weapons and thrust, read live '
            .. 'from the ship components. The node color is the overall damage '
            .. 'state (green > 75%, yellow > 50%, orange > 25%, red below).' },
      }
      out[3] = {
        id = 'ship:inventory', contextId = 'ship:inventory', label = 'Ship Inventory',
        cat = 'system', filter = 'inventory', major = true, drillable = true, x = 0, y = 0, r = 16,
        color = { r = 0.45, g = 0.95, b = 0.65, a = 0.95 },
        info = { title = 'Ship Inventory', subtitle = 'Cargo holds',
          description = 'Everything carried in the ship holds, grouped by '
            .. 'commodity type.' },
      }
      out[4] = {
        id = 'ship:character', contextId = 'ship:character', label = 'Character',
        cat = 'system', major = true, drillable = true, x = 0, y = 0, r = 16,
        color = CREDIT_COLOR,
        info = { title = 'Character', subtitle = 'Wallet and progression',
          description = 'The player as an actor: credit balance and the data '
            .. 'that belongs to the person rather than the hull.' },
      }
      out[5] = {
        id = 'ship:relations', contextId = 'ship:relations', label = 'Relations',
        cat = 'system', major = true, drillable = true, x = 0, y = 0, r = 16,
        color = ORG_COLOR,
        info = { title = 'Relations', subtitle = 'Organisations and dispositions',
          description = 'Organisation standing and how known entities regard '
            .. 'the player.' },
      }
      out[6] = {
        id = 'ship:assets', contextId = 'ship:assets', label = 'Assets',
        cat = 'system', major = true, drillable = true, x = 0, y = 0, r = 16,
        color = ASSET_COLOR,
        info = { title = 'Assets', subtitle = 'Fleet and holdings',
          description = 'Every entity registered to the player: fleet ships, '
            .. 'stations and bases.' },
      }
      return out
    end

    -- Player-level contexts: they read the Player entity, so they still work
    -- when there is no controlling ship (destroyed, between ships, docked).
    if ctx.isShipViewContext and ctx.id == 'ship:character' then
      return P.characterUnits(ship, out)
    end
    if ctx.isShipViewContext and ctx.id == 'ship:relations' then
      return P.relationsUnits(player, out)
    end
    if ctx.isShipViewContext and ctx.listDispositions then
      return P.dispositionUnits(player, out)
    end
    if ctx.isShipViewContext and ctx.id == 'ship:assets' then
      return P.assetUnits(player, ship, out)
    end

    if not ship then return out end

    if ctx.isShipViewContext and ctx.item then
      return P.itemDetailUnits(ctx, ship, out)
    end

    if ctx.isShipViewContext and ctx.id == 'ship:inventory' then
      local lines = Cargo.Lines(ship)
      local present = {}
      for i = 1, #lines do present[itemKind(lines[i].item)] = true end
      for _, kind in ipairs(KIND_ORDER) do
        if present[kind] then out[#out + 1] = P.groupUnit(kind, lines) end
      end
      out[#out + 1] = P.capacityUnit(ship)
      return out
    end

    if ctx.isShipViewContext and ctx.groupKind then
      local lines = Cargo.Lines(ship)
      for i = 1, #lines do
        if itemKind(lines[i].item) == ctx.groupKind then
          out[#out + 1] = P.cargoUnit(lines[i], ctx.groupKind)
        end
      end
      return out
    end

    if ctx.isShipViewContext and ctx.id == 'ship:systems' then
      out[#out + 1] = P.hullUnit(ship)
      local sockets = ship.getSockets and ship:getSockets() or ship.sockets or {}
      for i = 1, #sockets do
        out[#out + 1] = P.moduleUnit(sockets[i], i)
      end
      return out
    end

    if ctx.isShipViewContext and ctx.id == 'ship:status' then
      return P.statusUnits(ship, out)
    end

    return out
  end

  function P.links (ctx, nodes)
    local out = {}
    if ctx.isShipViewContext and ctx.id == 'ship:systems' then
      -- The hull is the centre of its own schematic: modules hang off it.
      local ids = sortIds(nodes)
      for i = 1, #ids do
        local node = nodes[ids[i]]
        if node.cat == 'module' then
          out[#out + 1] = { a = 'ship:hull', b = node.id, kind = 'solid',
            color = node.color }
        end
      end
      return out
    end
    if ctx == P.root or ctx.isShipViewContext then
      -- Every other context reads around its hub (the root's hub stands for
      -- the ship itself, so the domains are its spokes).
      local ids = sortIds(nodes)
      for i = 1, #ids do out[#out + 1] = { a = '__hub', b = ids[i], kind = 'lane' } end
    end
    return out
  end

  function P.drillable (ctx)
    return ctx ~= nil and ctx.isShipViewContext == true
  end

  function P.resolveContext (id)
    return P.contexts[id]
  end

  function P.classify (entity)
    if not entity or entity.deleted then return false end
    if entity.isShipViewContext then return true, true, 'system' end
    return true, false, 'module'
  end

  function P.noDrillReason () return nil end

  function P.categories ()
    return {
      { id = 'system', label = 'System', shape = 'ring' },
      { id = 'hull', label = 'Hull', shape = 'planet' },
      { id = 'module', label = 'Module', shape = 'diamond' },
      { id = 'socket', label = 'Hardpoint', shape = 'ring' },
      { id = 'stat', label = 'Stat', shape = 'dot' },
      { id = 'item', label = 'Item', shape = 'dot' },
      { id = 'credit', label = 'Credit', shape = 'ring' },
      { id = 'org', label = 'Relation', shape = 'ring' },
      { id = 'asset', label = 'Asset', shape = 'ring' },
    }
  end

  function P.palette ()
    return {
      system = { r = 0.50, g = 0.80, b = 1.00, a = 0.90 },
      hull   = { r = 1.00, g = 0.80, b = 0.25, a = 1.00 },
      module = { r = 0.45, g = 0.85, b = 1.00, a = 0.95 },
      socket = { r = 0.35, g = 0.50, b = 0.65, a = 0.55 },
      stat   = { r = 0.45, g = 0.95, b = 0.65, a = 0.90 },
      item   = ITEM_COLOR,
      credit = CREDIT_COLOR,
      org    = ORG_COLOR,
      asset  = ASSET_COLOR,
    }
  end

  return P
end

return Provider
