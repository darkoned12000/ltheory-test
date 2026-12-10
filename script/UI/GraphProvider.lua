-- GraphProvider -- data-source seam for NodeGraph (node-ui extensibility).
--
-- NodeGraph owns the *view* (table merge, fit, declutter, draw, input, drill
-- stack). A provider owns the *data*: which units exist at a context, how they
-- are classified/labeled, which links join them, and whether a node can be
-- drilled into. Swapping the provider is how the same widget becomes a system
-- map, a ship-systems tree, an inventory, a crafting tree, a comms view.
--
-- Provider contract (all methods optional; defaults below are no-ops):
--   provider.classify(entity)   -> worthy, major, cat   (cat: 'station'|'ship'|'rock')
--   provider.children(ctx)      -> array of unit records:
--        { entity = e, major = bool, cat = string, x = number, y = number,
--          r = number, label = string|nil }
--   provider.links(ctx, nodes)  -> array of { a = id, b = id, kind = string, job = any }
--   provider.drillable(entity)  -> bool  (may this node become a context?)
--   provider.layout(nodes)      -> optional; assign node x/y for logical views
--                                  (world views leave this nil: x/y are world coords)

local GraphProvider = {}

-- Default system/sector provider: entities as nodes, sockets + parent links +
-- economy jobs as edges. Extracted verbatim from NodeGraph (behavior-preserving).
function GraphProvider.system (opts)
  local P = {}
  local o = opts or {}
  -- The sectors of the galaxy. The GALAXY level's nodes are the sectors, and
  -- the links between them are the jumpgates -- the same shape the old
  -- Limit Theory's map had, where a system was a node and a wormhole was a
  -- link to the next system.
  local getSectors = o.getSectors

  -- Returns worthy, major, cat ('station' | 'ship' | 'rock').
  function P.classify (entity)
    if entity.deleted then return false end
    -- A PLACE: somewhere you can go and do things.
    --   * it has a name and a crowd of children -- a named zone or field
    --   * it has economy capability -- a factory, a trader, a market
    --   * it is a planet (typeName carries the planet type)
    --   * it has children of its own and no actions -- a station with
    --     turrets and modules
    --
    -- The old rule was "scale >= 50 means a place". That was written when a
    -- rock was 2..5 units across. The STREAMED asteroid field now makes
    -- rocks 40..540 units (AsteroidField's minScale/maxScale), so that rule
    -- promoted EVERY ROCK to a place -- and the map became hundreds of
    -- labelled rings over the asteroid field, instead of the dots the legend
    -- says a rock is. Size is not what makes a body a place.
    --
    -- The scale is still read, but only to SIZE the node, never to decide
    -- what kind of thing it is.
    local isPlanet = entity.typeName ~= nil
    if entity.name then
      local okC, ch = pcall(entity.getChildren, entity)
      if okC and ch and #ch >= 5 then return true, true, 'station' end
    end
    if entity.hasFactory and entity:hasFactory() then return true, true, 'station' end
    if entity.hasTrader and entity:hasTrader() then return true, true, 'station' end
    if entity.hasMarket and entity:hasMarket() then return true, true, 'station' end
    if isPlanet then return true, true, 'station' end
    -- A JUMPGATE is a place, and a place you travel through -- so it gets
    -- its own category, which gives it its own colour and its own symbol on
    -- the map. (The old Limit Theory drew its wormholes as wormholes too.)
    --
    -- There are two kinds, and the player has to be able to tell them
    -- apart: a 'sector' gate is a JUMPGATE and leads out of the sector
    -- entirely, and a 'region' gate is an intra-sector link and leads
    -- somewhere else inside it. They are different sizes of journey and the
    -- map says which is which.
    if entity.isWormhole then
      return true, true, (entity.kind == 'region') and 'gate' or 'jumpgate'
    end
    -- Ships have SOCKETS -- a hull with hardpoints. A station does not, and
    -- that is what separates the two: both have actions and both have
    -- children, so neither the action nor the child count can tell them
    -- apart on its own.
    if entity.hasSockets and entity:hasSockets() then return true, false, 'ship' end
    -- A body with children and no sockets is a station with modules.
    if entity.hasChildren and entity:hasChildren() then return true, true, 'station' end
    -- Anything else that can act is a small craft.
    if entity.hasActions and entity:hasActions() then return true, false, 'ship' end
    -- Yield alone is minor: whole ore fields carry yield, and 60 labeled rocks
    -- are an unreadable band. Mineables are dots labeled on zoom/focus.
    return true, false, 'rock'
  end

  -- Units to seed at this context: top-level children only (ship components
  -- stay hidden until drill-down); zone members hide behind their zone node at
  -- sector level but ARE the level when the zone itself is the context.
  -- Scratch tables live on the provider (per NodeGraph) so this per-frame call
  -- does not allocate.
  --
  -- `isRoot` is passed by NodeGraph (ctx == system). Zone-ness must NOT be
  -- inferred from `.name` alone: a named sector root would then be treated as
  -- a zone and skip member suppression (leaking every zone member into the
  -- sector view).
  local function sectorRegions (sec)
    if not sec then return nil end
    local Sector = rawget(_G, 'Sector')
    if not Sector then
      local ok, api = pcall(require, 'Game.Region')
      if ok then Sector = api end
    end
    if not Sector or not Sector.Region or not Sector.Region.place then return nil end
    return Sector.Region.place(sec.seed, sec.center, sec.radius)
  end

  local function sectorPreview (sec)
    if sec._holoPreview then return sec._holoPreview end
    local regions = sectorRegions(sec)
    if not regions then return nil end
    local points = {}
    for i = 1, #regions do
      local r = regions[i]
      points[i] = { id = 'sector:' .. sec.index .. ':region:' .. r.index,
        x = r.center.x - sec.center.x, y = r.center.y - sec.center.y,
        z = r.center.z - sec.center.z }
    end
    sec._holoPreview = { layout = 'spatial', points = points }
    return sec._holoPreview
  end

  -- The GALAXY level: the sectors are the nodes.
  --
  -- The old Limit Theory's map was ONE node graph, and the galaxy was its
  -- outermost level: a Universe's children were Regions, a Region's children
  -- were Systems, and the wormholes were the LINKS between the siblings.
  -- (Its object types included "Universe", "Region", "System" and
  -- "Wormhole" side by side.) So the sectors are nodes here too, and the
  -- gates are links -- not a separate map with its own camera.
  function P.galaxyChildren (sectors, currentIndex)
    local out = P._units
    if not out then out = {}; P._units = out end
    for i = #out, 1, -1 do out[i] = nil end
    local current = sectors and sectors[(currentIndex or 0) + 1] or sectors and sectors[1]
    local cx = current and current.center.x or 0
    local cy = current and (current.center.y or 0) or 0
    local cz = current and current.center.z or 0
    for _, sec in ipairs(sectors or {}) do
      local r = sec.radius or 60000
      local regions = sectorRegions(sec)
      local count = regions and #regions or 0
      out[#out + 1] = {
        id    = 'sector:' .. sec.index,
        contextId = 'sector:' .. sec.index,
        drillable = true,
        major = true,
        cat   = 'sector',
        x = sec.center.x, y = sec.center.z, wy = sec.center.y or 0,
        layoutX = sec.center.x - cx, layoutY = sec.center.z - cz,
        layoutZ = (sec.center.y or 0) - cy,
        r = r,
        current = sec.index == currentIndex,
        label = sec.name .. (sec.index == currentIndex and '  (you are here)' or ''),
        preview = sectorPreview(sec),
        info = { title = sec.name, subtitle = 'Sector',
          description = count > 0 and string.format('%d seeded regions with their own places, lanes, and jumpgates.', count)
            or 'A seeded sector with deterministic places and jumpgate connections.',
          preview = 'region', stats = {
            { label = 'Regions', value = tostring(count) },
            { label = 'Sector seed', value = tostring(sec.seed) },
          } },
        actions = { { id = 'drill', label = 'Open Sector' } },
      }
    end
    return out
  end

  -- Resolve an entity-less galaxy node into either the live current system or
  -- a read-only seeded sector context. Browsing never enters/regenerates a world.
  function P.resolveContext (id, sectors, liveSystem, currentIndex)
    local index = tonumber(tostring(id):match('^sector:(%d+)$'))
    if not index then return nil end
    sectors = sectors or (getSectors and getSectors())
    local sec = sectors and sectors[index + 1]
    if not sec then return nil end
    if liveSystem and currentIndex ~= nil and sec.index == currentIndex then return liveSystem end
    return { id = id, label = sec.name, name = sec.name, isSectorContext = true,
      sector = sec, sectors = sectors, layout = 'spatial',
      hasChildren = function () return true end }
  end

  -- Which sector the player is in. The provider is per-NodeGraph, so this is
  -- just a field the map sets each frame.
  function P.setSectorIndex (i) P.sectorIndex = i end

  -- The links between the sectors: the jumpgates.
  function P.galaxyLinks (sectors)
    local out, seen = {}, {}
    local SectorGraph = require('Game.SectorGraph')
    for _, sec in ipairs(sectors or {}) do
      for _, g in ipairs(SectorGraph.gates(sectors, sec.index)) do
        local lo, hi = math.min(sec.index, g.partner), math.max(sec.index, g.partner)
        local key = lo .. ':' .. hi
        if not seen[key] then
          seen[key] = true
          out[#out + 1] = {
            a = 'sector:' .. sec.index,
            b = 'sector:' .. g.partner,
            kind = 'warp',
            label = g.otherName,
          }
        end
      end
    end
    return out
  end

  function P.sectorChildren (ctx)
    local out = P._units
    if not out then out = {}; P._units = out end
    for i = #out, 1, -1 do out[i] = nil end
    local sec = ctx.sector
    local regions = sectorRegions(sec) or {}
    local radius = math.max(1, sec.radius or 60000)
    for i = 1, #regions do
      local r = regions[i]
      out[#out + 1] = {
        id = ctx.id .. ':region:' .. r.index,
        entity = nil, major = true, cat = 'station',
        x = r.center.x, y = r.center.z, wy = r.center.y,
        layoutX = (r.center.x - sec.center.x) / radius * 320,
        layoutY = (r.center.z - sec.center.z) / radius * 320,
        layoutZ = (r.center.y - sec.center.y) / radius * 90,
        r = 18, label = r.name,
        info = { title = r.name, subtitle = tostring(r.kind or 'region') .. ' region',
          description = 'A deterministic seeded region with its own environmental character and place.',
          preview = 'region', stats = {
            { label = 'Kind', value = tostring(r.kind or 'unknown') },
            { label = 'Reach', value = string.format('%.0f u', r.reach or 0) },
          } },
      }
    end
    local SectorGraph = require('Game.SectorGraph')
    for _, gate in ipairs(SectorGraph.gates(ctx.sectors or {}, sec.index)) do
      out[#out + 1] = {
        id = ctx.id .. ':gate:' .. gate.partner,
        entity = nil, major = true, cat = 'jumpgate',
        x = gate.self.x, y = gate.self.z, wy = gate.self.y,
        layoutX = (gate.self.x - sec.center.x) / radius * 320,
        layoutY = (gate.self.z - sec.center.z) / radius * 320,
        layoutZ = (gate.self.y - sec.center.y) / radius * 90,
        r = 16, label = gate.otherName .. ' Wormhole',
        info = { title = gate.otherName .. ' Wormhole', subtitle = 'Jumpgate',
          description = 'A seeded jumpgate endpoint. Physical travel still requires docking with a live gate.',
          preview = 'station', stats = {
            { label = 'Destination', value = gate.otherName },
          } },
      }
    end
    return out
  end

  function P.children (ctx, isRoot)
    local out = P._units
    if not out then out = {}; P._units = out end
    for i = #out, 1, -1 do out[i] = nil end
    if ctx.isSectorContext then return P.sectorChildren(ctx) end
    local ctxIsZone = (not isRoot) and ctx.name ~= nil
    local memberOfZone = P._memberOfZone
    if not memberOfZone then memberOfZone = {}; P._memberOfZone = memberOfZone end
    for k in pairs(memberOfZone) do memberOfZone[k] = nil end
    if not ctxIsZone then
      for _, z in ctx:iterChildren() do
        if z and not z.deleted and z.name then
          local okC, ch = pcall(z.getChildren, z)
          if okC and ch and #ch >= 5 then
            for _, m in ipairs(ch) do
              if m and m.id and m ~= ctx then memberOfZone[m.id] = true end
            end
          end
        end
      end
    end
    for _, e in ctx:iterChildren() do
      if e and not e.deleted then
        local parent = e.getParent and e:getParent()
        -- Zone members are parented to the SYSTEM (Zone:add is loose, no
        -- reparent), so when the zone IS the context its members are top-level.
        local topLevel = (parent == nil or parent == ctx or ctxIsZone)
        local worthy, major, cat = P.classify(e)
        if worthy and topLevel and not memberOfZone[e.id] then
          -- Not every child has a body (particles, markers): no pos, no node.
          local okP, p = pcall(e.getPos, e)
          if okP and p then
            local okS, s = pcall(e.getScale, e)
            out[#out + 1] = {
              entity = e,
              major  = major,
              cat    = cat or 'rock',
              x = p.x, y = p.z,
              -- The world Y as well: the map is a top-down X/Z projection, but
              -- "is this body in that region" is a 3D question, and the
              -- region membership is defined in 3D.
              wy = p.y,
              r = (okS and type(s) == 'number') and s or 1,
            }
          end
        end
      end
    end
    -- Regions: zones live in `system.zones`, NOT in the child tree, so they
    -- never appear via iterChildren. At the sector level add each zone as a
    -- major region node (bounding radius over its members) so the field has a
    -- drill anchor — the ore view the map was missing.
    if isRoot and ctx.getZones then
      local okZ, zones = pcall(ctx.getZones, ctx)
      if okZ and zones then
        for _, z in ipairs(zones) do
          local okP, zp = pcall(z.getPos, z)
          if okP and zp then
            local rr = 600
            local okC, ch = pcall(z.getChildren, z)
            if okC and ch then
              local r2 = 0
              for _, m in ipairs(ch) do
                local okM, mp = pcall(m.getPos, m)
                if okM and mp then
                  local dx, dy = mp.x - zp.x, mp.z - zp.z
                  local d2 = dx * dx + dy * dy
                  if d2 > r2 then r2 = d2 end
                end
              end
              if r2 > 0 then rr = math.sqrt(r2) end
            end
            -- Squared distances can be dominated by a far outlier member;
            -- clamp so the region's size is sane and it still contributes to
            -- the fit (the fit skips r >= 5000 as "planet-scale").
            if rr < 600 then rr = 600 end
            if rr > 4000 then rr = 4000 end
            out[#out + 1] = {
              entity = z, major = true, cat = 'station',
              x = zp.x, y = zp.z, wy = zp.y, r = rr,
            }
          end
        end
      end
    end
    -- The OTHER END of each gate.
    --
    -- The old Limit Theory put the two wormhole endpoints at fixed world
    -- positions -- 400000 units either side of the line between the two
    -- systems -- so the map at the system level could draw the wormhole AND
    -- its link out to the other end. That is the useful thing about it: you
    -- could see which way the exit lay.
    --
    -- Here the partner is in another sector, but its position is known just
    -- as well, so the same trick works: a ghost node at the far end, and a
    -- dotted link to it.
    if getSectors then
      local SectorGraph = require('Game.SectorGraph')
      local sectors = getSectors()
      if sectors and #sectors > 0 then
        local SectorGraph_ = SectorGraph
        for _, g in ipairs(SectorGraph_.gates(sectors, P.sectorIndex or 0)) do
          -- The far end of the gate, as a GHOST node placed in the
          -- DIRECTION of the exit.
          --
          -- It used to be placed at the partner sector's own position --
          -- which is a GALAXY-space coordinate, hundreds of thousands of
          -- units away, and the map is a sector-local projection. So every
          -- gate's link was drawn out towards the galaxy's centre, and the
          -- map filled up with bright wedges all converging on one point
          -- that meant nothing. The old Limit Theory had the same trick and
          -- did it properly: its two wormhole endpoints were at fixed
          -- world positions either side of the line between the two
          -- systems, so on the map the link pointed at the exit and the far
          -- end sat off the edge of the view.
          --
          -- One sector-radius out in the exit's direction does that here.
          local dx, dz = g.other.x - g.self.x, g.other.z - g.self.z
          local d = math.sqrt(dx * dx + dz * dz)
          local k = (d > 1e-3) and (60000 / d) or 1
          out[#out + 1] = {
            id    = 'gatefar:' .. g.partner,
            major = false,
            cat   = 'gatefar',
            x = g.self.x + dx * k, y = g.self.z + dz * k,
            r = 300,
            label = g.otherName,
          }
        end
      end
    end

    -- The drill parent itself (non-root levels): keep the body you drilled
    -- into visible at the centre, so its satellites read in context
    -- ("the planet, with moons slowly orbiting it").
    if not isRoot then
      local already = false
      for i = 1, #out do if out[i].entity == ctx then already = true break end end
      if not already then
        local okP, p = pcall(ctx.getPos, ctx)
        if okP and p then
          local okS, s = pcall(ctx.getScale, ctx)
          out[#out + 1] = {
            entity = ctx, major = true, cat = 'station',
            x = p.x, y = p.z, wy = p.y,
            r = (okS and type(s) == 'number') and s or 1,
            context = true,
          }
        end
      end
    end
    return out
  end

  function P.sectorLinks (ctx, nodes)
    local out = {}
    for id, node in pairs(nodes) do
      if id:find(':region:', 1, true) then
        out[#out + 1] = { a = '__hub', b = id, kind = 'lane', label = node.label }
      end
    end
    return out
  end

  -- Edges: sockets (child plugs) + parent hierarchy + economy jobs. Only links
  -- whose BOTH endpoints are seeded draw, so the sector root cannot starburst.
  function P.links (ctx, nodes)
    if ctx.isSectorContext then return P.sectorLinks(ctx, nodes) end
    local out, n = {}, 0
    local function link (a, b, kind, job)
      if a and b and nodes[a.id] and nodes[b.id] and a.id ~= b.id then
        n = n + 1
        out[n] = { a = a.id, b = b.id, kind = kind, job = job }
      end
    end
    for _, node in pairs(nodes) do
      local e = node.entity
      if e and not e.deleted then
        if e.hasSockets and e:hasSockets() then
          for _, s in ipairs(e:getSockets()) do
            if s.child then link(e, s.child, 'solid') end
          end
        end
        if e.getParent then
          local p = e:getParent()
          if p then link(p, e, 'solid') end
        end
      end
    end
    -- Each gate is LINKED to the ghost node standing for its far end -- the
    -- other side of the pair, which is in another sector.
    --
    -- This is the old Limit Theory's map trick: the two wormhole endpoints
    -- were at fixed world positions, so the map could draw the wormhole AND
    -- its link out to the other end, and you could see which way the exit
    -- lay. Here the far end is in another sector, but its position is known
    -- just as well, so the same trick works.
    for _, e in pairs(nodes) do
      if e.entity and e.entity.isWormhole then
        if e.entity.partnerEntity then
          -- A LANE: its partner is another entity in THIS level, so the
          -- link is between two things you can both see.
          local pid = e.entity.partnerEntity.id
          if nodes[pid] then
            out[#out + 1] = { a = e.id, b = pid, kind = 'lane',
                              label = e.entity.partnerName }
          end
        elseif e.entity.partnerSector then
          -- A WORMHOLE: its far end is in another sector, so it is a ghost
          -- node standing for that other side of the pair.
          local far = 'gatefar:' .. e.entity.partnerSector
          if nodes[far] then
            out[#out + 1] = { a = e.id, b = far, kind = 'warp',
                              label = e.entity.partnerName }
          end
        end
      end
    end

    -- The sector hub-to-region star is real containment/topology, not a
    -- fallback spoke to every ship. Classic rendering ignores the virtual
    -- __hub endpoint because it is not in the node table; Holo resolves it.
    if ctx.getZones then
      local okZ, zones = pcall(ctx.getZones, ctx)
      if okZ and zones then
        for _, zone in ipairs(zones) do
          for id, node in pairs(nodes) do
            if node.entity == zone then
              out[#out + 1] = { a = '__hub', b = id, kind = 'lane', label = zone.name }
              break
            end
          end
        end
      end
    end

    if ctx.hasEconomy and ctx:hasEconomy() then
      local eco = ctx:getEconomy()
      -- CAPPED. Every mine job in the sector is an edge, and a sector with a
      -- few thousand ore-bearing rocks has a few thousand of them -- drawn
      -- as a starburst of overlapping lines from the station out to every
      -- rock, which drowned the whole map in a white wedge and hid the
      -- things the map is FOR (the region names, the places, the gates).
      --
      -- A hundred of them is plenty to say "this station is working this
      -- field": the hundredth is not more informative than the tenth, and
      -- the map is a picture, not a spreadsheet.
      local drawn = 0
      for _, job in ipairs(eco.jobs or {}) do
        if drawn >= 100 then break end
        if job.src and job.dst then
          link(job.src, job.dst, job.item and 'trade' or 'mine', job)
          drawn = drawn + 1
        end
      end
    end
    return out
  end

  -- Why a node cannot be drilled (for the UI's failed-drill feedback).
  -- nil = don't flash (childless rock, or a ship that belongs to another view).
  function P.noDrillReason (entity)
    if not (entity and entity.hasChildren and entity:hasChildren()) then return nil end
    if entity.hasActions and entity:hasActions() then return nil end
    if P.drillable(entity) then return nil end
    return 'empty'
  end

  -- Drillable: has children AND at least one child can seed (has a body).
  -- Factory socket children (turrets/thrusters) are bodyless -> no drill.
  function P.drillable (entity)
    if entity and entity.isSectorContext then return true end
    if not (entity and entity.hasChildren and entity:hasChildren()) then return false end
    -- Ships drill into components -> that belongs to the ship-systems /
    -- inventory view, not the sector map. Ships are not drill targets here.
    if entity.hasActions and entity:hasActions() then return false end
    local okC, ch = pcall(entity.getChildren, entity)
    if not (okC and ch) then return false end
    for _, c in ipairs(ch) do
      if c and not c.deleted and c.getPos then
        local okP, p = pcall(c.getPos, c)
        if okP and p then return true end
      end
    end
    return false
  end

  return P
end

-- A deterministic grid layout for LOGICAL views (inventory, crafting, comms)
-- where nodes have no world position. `cols` nodes per row, `pad` spacing.
-- Returns a function(nodes) that assigns n.x / n.y in canvas units.
function GraphProvider.grid (cols, pad)
  cols = cols or 6
  pad = pad or 400
  return function (nodes)
    -- Deterministic order by id so the layout is stable frame to frame.
    local ids = {}
    for id in pairs(nodes) do ids[#ids + 1] = id end
    table.sort(ids)
    for i, id in ipairs(ids) do
      local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
      local n = nodes[id]
      n.x = (col - (cols - 1) * 0.5) * pad
      n.y = row * pad
    end
  end
end

-- A single-node/aggregate provider stub, for future views (inventory stacks,
-- comms threads). Kept here as the documented starting point:
--   P.children(ctx) -> { { entity = <item>, major = ..., cat = ... } }
--   P.links(ctx, nodes) -> quantity/recipe edges
--   P.layout = GraphProvider.grid(...)   -- logical, no world coords

return GraphProvider
