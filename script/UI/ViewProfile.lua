-- ViewProfile -- binds one NodeGraph instance to the meaning of a screen.
--
-- The widget owns camera, focus, drill stack and filters; a profile owns what
-- the graph MEANS: which categories exist, which filter hides them, how the
-- Holo adapter places them, and how they are colored. The sector map is the
-- first profile; the Ship and Interaction views (docs/ltheory-nodeui-part3.md)
-- are siblings, not rewrites.
--
-- Pure data + functions: no UI or engine calls, so profiles are unit-testable.

local ViewProfile = {}

local HOOKS = {
  'contextKey', 'extent', 'origin', 'contextLayout', 'contextLabel',
  'makesHub', 'hubRadius', 'include', 'decorate', 'allowsField', 'isShipNode',
}

-- Generic fallbacks so a minimal profile still drives the Holo adapter.
local DEFAULTS = {
  contextKey = function (_, owner)
    local ctx = owner.context
    return tostring(ctx and (ctx.id or ctx.label or ctx.name) or 'context')
  end,
  extent = function () return nil end,
  origin = function (_, owner)
    local ctx = owner.context
    if ctx and ctx.getPos then
      local ok, p = pcall(ctx.getPos, ctx)
      if ok and p then return p end
    end
    return { x = 0, y = 0, z = 0 }
  end,
  contextLayout = function (_, owner)
    if owner.holoLayout then return owner.holoLayout end
    local ctx = owner.context or {}
    return ctx.layout or ctx.childLayout or 'radial'
  end,
  contextLabel = function (_, owner)
    local ctx = owner.context or {}
    return ctx.label or ctx.name or 'Context'
  end,
  makesHub = function () return true end,
  hubRadius = function (_, owner)
    return (owner.context and owner.context.radius) or 26
  end,
  include = function (_, owner, node)
    if owner.isHidden and owner:isHidden(node) then return nil end
    if node.cat == 'rock' then return 'field' end
    return 'graph'
  end,
  -- Is this node a free-roaming SHIP marker (placed from live world
  -- positions, outside the place layout, no topology line) rather than a
  -- place in the constellation? The map's ships are; the Ship View's hull is
  -- a place -- it is the centre of its own schematic.
  isShipNode = function (_, owner, node)
    local e = node.entity
    return node.cat == 'ship' or (e ~= nil and e.hasSockets ~= nil and e:hasSockets())
      or false
  end,
  decorate = function () end,
  allowsField = function () return false end,
}

local function indexBy (list, key)
  local out = {}
  for i = 1, #list do out[list[i][key]] = list[i] end
  return out
end

-- Spec fields:
--   id, title, adapter ('sector'|'logical'), hints
--   categories  { { id, label, color, shape }, ... }
--   palette     { [cat] = color }
--   filters     { { id, label, key, default, edges }, ... }
--   filterFor   function (cat) -> filter id
--   edgeFilter  filter id that gates edges (map: 'routes')
--   colorFor    optional function (entity, unit, graph) -> color
--   shapeFor    optional function (cat) -> shape
--   layout      optional default layout mode
--   Holo adapter hooks (all optional):
--     contextKey(owner), extent(owner), origin(owner), contextLayout(owner),
--     contextLabel(owner), makesHub(owner), hubRadius(owner),
--     include(owner, node) -> 'graph'|'field'|nil,
--     isShipNode(owner, node) -> boolean,
--     decorate(view, vis, node, owner), allowsField(owner)
function ViewProfile.Create (spec)
  spec = spec or {}
  local self = {
    id = spec.id or 'view',
    title = spec.title or 'View',
    adapter = spec.adapter or 'logical',
    hints = spec.hints,
    categories = spec.categories or {},
    palette = spec.palette or {},
    filters = spec.filters or {},
    edgeFilter = spec.edgeFilter,
    filterFor = spec.filterFor,
    colorFor = spec.colorFor,
    shapeFor = spec.shapeFor,
    layout = spec.layout,
    hasGalaxyLevel = spec.hasGalaxyLevel == true,
    viewScale = spec.viewScale,
    backgroundAlpha = spec.backgroundAlpha,
    showTitle = spec.showTitle == true,
    showLegend = spec.showLegend == true,
    accent = spec.accent,
    onAction = spec.onAction,
  }
  self.categoryById = indexBy(self.categories, 'id')
  self.filterById = indexBy(self.filters, 'id')
  for _, key in ipairs(HOOKS) do
    self[key] = spec[key] or DEFAULTS[key]
  end
  return self
end

-- The live filter table for a profile: id -> boolean.
function ViewProfile.defaultFilter (profile)
  local out = {}
  for i = 1, #(profile and profile.filters or {}) do
    local f = profile.filters[i]
    out[f.id] = f.default ~= false
  end
  return out
end

-- Whether a node category is currently hidden by the profile's filters.
-- A category the profile does not map is always visible.
function ViewProfile.hiddenFor (profile, filters, cat, node)
  if not (profile and filters) then return false end
  local id = (node and node.filter) or (profile.filterFor and profile.filterFor(cat)) or nil
  if not id then return false end
  return filters[id] == false
end

function ViewProfile.color (profile, cat)
  if not profile then return nil end
  local category = profile.categoryById and profile.categoryById[cat]
  return profile.palette[cat] or (category and category.color)
end

function ViewProfile.shape (profile, cat)
  if not profile then return nil end
  if profile.shapeFor then return profile.shapeFor(cat) end
  local category = profile.categoryById and profile.categoryById[cat]
  return category and category.shape
end

--[[ The sector map profile: exactly today's behavior, expressed as data.

  Filters are the four the map already has (ships/rocks/places/routes) with
  the same F1-F4 keys. The Holo hooks are the functions that used to live
  inside HoloView; they are moved here verbatim so a second view can share the
  adapter without inheriting sector assumptions. ]]
function ViewProfile.Map ()
  return ViewProfile.Create({
    id = 'map', title = 'Sector Map', adapter = 'sector',
    hints = '[Click/Enter] Select/Drill   [RMB drag] Tilt   [RMB] Back   '
      .. '[MMB] Pan   [Wheel] Zoom   [Tab] Layout   [F1-F4] Filters',
    categories = {
      { id = 'station', label = 'Place', shape = 'ring' },
      { id = 'ship', label = 'Ship', shape = 'diamond' },
      { id = 'rock', label = 'Asteroid', shape = 'dot' },
      { id = 'jumpgate', label = 'Jumpgate', shape = 'ring' },
      { id = 'gate', label = 'Gate', shape = 'ring' },
      { id = 'gatefar', label = 'Wormhole Exit', shape = 'ring' },
      { id = 'sector', label = 'Sector', shape = 'ring' },
    },
    filters = {
      { id = 'ships', label = 'Ships', key = 'F1', default = true },
      { id = 'rocks', label = 'Asteroids', key = 'F2', default = true },
      { id = 'places', label = 'Places', key = 'F3', default = true },
      { id = 'routes', label = 'Routes', key = 'F4', default = true, edges = true },
    },
    edgeFilter = 'routes',
    hasGalaxyLevel = true,
    accent = { r = 0.30, g = 0.72, b = 1.00, a = 0.95 },
    filterFor = function (cat)
      if cat == 'ship' then return 'ships' end
      if cat == 'rock' then return 'rocks' end
      return 'places'
    end,
    layout = 'spatial',

    contextKey = function (_, owner)
      local ctx = owner.context
      local region = owner.regionContext
      return tostring(ctx and (ctx.id or ctx.label or ctx.name) or 'context')
        .. '|' .. tostring(owner.galaxyLevel and 1 or 0)
        .. '|' .. tostring(region and (region.id or region.index) or '')
    end,

    extent = function (_, owner)
      if owner.galaxyLevel then return nil end
      local region = owner.regionContext
      if region and region.reach and region.reach > 0 then return region.reach * 2 end
      local st = owner.regionState
      if st and st.radius and st.radius > 0 then return st.radius end
      return nil
    end,

    contextLabel = function (_, owner)
      local ctx = owner.context or {}
      if owner.galaxyLevel then return ctx.label or ctx.name or 'Universe' end
      if ctx == owner.system and owner.regionState and owner.regionState.sectorName then
        return owner.regionState.sectorName
      end
      return ctx.label or ctx.name
        or (owner.regionState and owner.regionState.sectorName) or 'Sector'
    end,

    contextLayout = function (_, owner)
      if owner.holoLayout then return owner.holoLayout end
      if owner.galaxyLevel then return 'spatial' end
      local ctx = owner.context or {}
      if ctx.layout or ctx.childLayout then return ctx.layout or ctx.childLayout end
      if ctx.isSectorContext or (owner.regionState and owner.regionState.hub) then
        return 'spatial'
      end
      return 'radial'
    end,

    origin = function (_, owner)
      if owner.galaxyLevel then
        local st = owner.regionState
        local sectors = st and st.sectors
        local sec = sectors and sectors[(st.sectorIndex or 0) + 1]
        if sec then return sec.center end
      end
      local ctx = owner.context
      if ctx and ctx ~= owner.system then
        if ctx.isSectorContext and ctx.sector then return ctx.sector.center end
        if ctx.getPos then
          local ok, p = pcall(ctx.getPos, ctx)
          if ok and p then return p end
        end
      end
      local st = owner.regionState
      return st and st.hub or { x = 0, y = 0, z = 0 }
    end,

    makesHub = function (_, owner) return not owner.galaxyLevel end,
    hubRadius = function (_, owner)
      return (owner.context and owner.context.radius) or 26
    end,
    allowsField = function () return true end,

    include = function (_, owner, node)
      if owner:isHidden(node) then return nil end
      if node.cat == 'rock' then return 'field' end
      local graphNode = node.major or node.cat == 'ship' or node.cat == 'gatefar'
        or node.cat == 'sector'
        or (owner.focusEntity ~= nil and node.entity == owner.focusEntity)
      if graphNode then return 'graph' end
      return nil
    end,
  })
end

-- A generic logical profile: no sector assumptions, no world field, radial by
-- default. This is the starting point for ship systems, cargo and interaction
-- contexts that provide their own layout coordinates.
function ViewProfile.Logical (opts)
  opts = opts or {}
  return ViewProfile.Create({
    id = opts.id or 'logical', title = opts.title or 'View', adapter = 'logical',
    categories = opts.categories or {},
    palette = opts.palette or {},
    filters = opts.filters or {},
    filterFor = opts.filterFor,
    edgeFilter = opts.edgeFilter,
    colorFor = opts.colorFor,
    shapeFor = opts.shapeFor,
    layout = opts.layout or 'radial',
    hints = opts.hints,
    contextKey = function (_, owner)
      local ctx = owner.context
      return tostring(ctx and (ctx.id or ctx.label or ctx.name) or 'context')
    end,
    extent = function () return nil end,
    contextLabel = function (_, owner)
      local ctx = owner.context or {}
      return ctx.label or ctx.name or 'Context'
    end,
    contextLayout = function (_, owner)
      if owner.holoLayout then return owner.holoLayout end
      local ctx = owner.context or {}
      return ctx.layout or ctx.childLayout or 'radial'
    end,
    origin = function (_, owner)
      local ctx = owner.context
      if ctx and ctx.getPos then
        local ok, p = pcall(ctx.getPos, ctx)
        if ok and p then return p end
      end
      return { x = 0, y = 0, z = 0 }
    end,
    makesHub = function () return true end,
    hubRadius = function (_, owner)
      return (owner.context and owner.context.radius) or 26
    end,
    allowsField = function () return false end,
    include = function (_, owner, node)
      if owner.isHidden and owner:isHidden(node) then return nil end
      return 'graph'
    end,
  })
end

-- The Ship View profile: the player's own ship, systems and status.
function ViewProfile.Ship ()
  return ViewProfile.Create({
    id = 'ship', title = 'Ship Informational View', adapter = 'logical',
    showTitle = true,
    showLegend = true,
    accent = { r = 0.42, g = 0.95, b = 0.74, a = 0.95 },
    hints = '[Click/Enter] Inspect/Drill   [RMB drag] Tilt   [RMB] Back   '
      .. '[MMB] Pan   [Wheel] Zoom   [Tab] Layout   [F1-F3] Filters',
    filters = {
      { id = 'systems', label = 'Systems', key = 'F1', default = true },
      { id = 'status', label = 'Status', key = 'F2', default = true },
      { id = 'inventory', label = 'Inventory', key = 'F3', default = true },
    },
    filterFor = function (cat)
      if cat == 'stat' then return 'status' end
      if cat == 'system' then return nil end
      if cat == 'cargo' or cat == 'cargoGroup' or cat == 'item' then return 'inventory' end
      if cat == 'credit' or cat == 'org' or cat == 'asset' then return nil end
      return 'systems'
    end,
    layout = 'radial',
    hasGalaxyLevel = false,
    -- Keep the game visible around and through the instrument, but dark
    -- enough that labels and thin node edges stay readable over a bright
    -- nebula or a lit planet.
    viewScale = 0.72,
    backgroundAlpha = 0.85,
    -- Every node in this view is part of the one hull schematic -- the hull
    -- itself included. None is a free-flying ship marker, so the hull joins
    -- the place layout and its module edges draw instead of being dropped as
    -- "ship topology".
    isShipNode = function () return false end,
    -- The systems context is the hull itself: no separate hub ring on top of
    -- the ship. The status context keeps a centre to read values around.
    makesHub = function (_, owner)
      local ctx = owner.context
      return not (ctx and ctx.isShipViewContext and ctx.id == 'ship:systems')
    end,
    hubRadius = function () return 30 end,
    -- Size the hull schematic by the ship itself, not by the socket cloud:
    -- hardpoints sit close to the centre on a big ship and far apart on a
    -- tiny one, and the separation pass handles the rest.
    extent = function (_, owner)
      local provider = owner.provider
      local ship = provider and provider.ship and provider.ship()
      if ship and ship.getRadius then
        local ok, radius = pcall(ship.getRadius, ship)
        if ok and radius then return radius end
      end
      return nil
    end,
    decorate = function (_, vis, node)
      if node.cat == 'hull' then
        vis.isShip = false
        vis.shape = 'planet'
      end
    end,
  })
end

-- The Interaction View profile: one target, its capabilities and actions.
function ViewProfile.Interaction ()
  return ViewProfile.Create({
    id = 'interaction', title = 'Interaction View', adapter = 'logical',
    showTitle = true,
    showLegend = true,
    accent = { r = 1.00, g = 0.78, b = 0.34, a = 0.95 },
    hints = '[Click/Enter] Select/Drill   [RMB drag] Tilt   [RMB] Back   '
      .. '[MMB] Pan   [Wheel] Zoom   [Tab] Layout   [F1-F4] Filters',
    filters = {
      { id = 'target', label = 'Target', key = 'F1', default = true },
      { id = 'systems', label = 'Systems', key = 'F2', default = true },
      { id = 'trade', label = 'Trade', key = 'F3', default = true },
      { id = 'navigation', label = 'Navigation', key = 'F4', default = true },
    },
    filterFor = function (cat)
      if cat == 'identity' or cat == 'stat' or cat == 'service' or cat == 'social' then
        return 'target'
      end
      if cat == 'module' or cat == 'socket' then return 'systems' end
      if cat == 'trade' then return 'trade' end
      if cat == 'nav' or cat == 'asset' then return 'navigation' end
      return nil
    end,
    layout = 'radial',
    hasGalaxyLevel = false,
    viewScale = 0.72,
    backgroundAlpha = 0.85,
    isShipNode = function () return false end,
    makesHub = function () return true end,
    hubRadius = function () return 30 end,
  })
end

return ViewProfile
