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

function Provider.Create (player)
  local P = {
    player = player,
    _units = {},
    contexts = {},
  }
  P.root = context('ship:root', 'Ship', 'radial')
  P.contexts[P.root.id] = P.root
  P.contexts['ship:systems'] = context('ship:systems', 'Ship Systems', 'spatial')
  P.contexts['ship:status'] = context('ship:status', 'Status', 'rectilinear')
  P.contexts['ship:inventory'] = context('ship:inventory', 'Ship Inventory', 'rectilinear')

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
    return {
      id = 'cargo:' .. tostring(item:getName()), cat = 'cargo', major = true,
      item = item, count = count,
      label = string.format('%s x%d', line.name, count),
      x = 0, y = 0, r = math.max(8, math.min(18, 6 + math.sqrt(count))),
      info = { title = line.name,
        subtitle = (KIND_LABEL[kind] or kind) .. ' commodity',
        description = 'A stack in the ship cargo hold.',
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
      return out
    end

    if not ship then return out end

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
    if ctx == P.root then
      local ids = { 'ship:systems', 'ship:status', 'ship:inventory' }
      for i = 1, #ids do
        if nodes[ids[i]] then out[#out + 1] = { a = '__hub', b = ids[i], kind = 'lane' } end
      end
    elseif ctx.isShipViewContext and (ctx.id == 'ship:inventory' or ctx.groupKind) then
      local ids = sortIds(nodes)
      for i = 1, #ids do out[#out + 1] = { a = '__hub', b = ids[i], kind = 'lane' } end
    elseif ctx.isShipViewContext and ctx.id == 'ship:systems' then
      local ids = sortIds(nodes)
      for i = 1, #ids do
        local node = nodes[ids[i]]
        if node.cat == 'module' then
          out[#out + 1] = { a = 'ship:hull', b = node.id, kind = 'solid',
            color = node.color }
        end
      end
    elseif ctx.isShipViewContext and ctx.id == 'ship:status' then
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
    }
  end

  function P.palette ()
    return {
      system = { r = 0.50, g = 0.80, b = 1.00, a = 0.90 },
      hull   = { r = 1.00, g = 0.80, b = 0.25, a = 1.00 },
      module = { r = 0.45, g = 0.85, b = 1.00, a = 0.95 },
      socket = { r = 0.35, g = 0.50, b = 0.65, a = 0.55 },
      stat   = { r = 0.45, g = 0.95, b = 0.65, a = 0.90 },
    }
  end

  return P
end

return Provider
