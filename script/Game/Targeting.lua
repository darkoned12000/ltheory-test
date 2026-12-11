-- Generic target eligibility shared by the HUD and player actions. Live ships,
-- minable asteroids, planets, and visible wormholes are targetable; destroyed,
-- deleted, and ordinary bodyless entities are not.

local Targeting = {}

function Targeting.UsesMouseAim (device)
  return device == DeviceType.Mouse or device == DeviceType.Keyboard
end

function Targeting.RaySphereDistance (ox, oy, oz, dx, dy, dz, cx, cy, cz, radius)
  if radius <= 0 then return nil end
  local px, py, pz = ox - cx, oy - cy, oz - cz
  local b = px*dx + py*dy + pz*dz
  local c = px*px + py*py + pz*pz - radius*radius
  if c <= 0 then return 0 end
  local h = b*b - c
  if h < 0 then return nil end
  local t = -b - math.sqrt(h)
  if t < 0 then t = -b + math.sqrt(h) end
  if t < 0 then return nil end
  return t
end

function Targeting.SurfaceGap (entity, ship)
  if not entity or not ship then return nil end
  if entity.body and ship.body and ship.getMinDistance then
    return ship:getMinDistance(entity)
  end
  -- Bodyless entities may override getPos (a wormhole does), but not every
  -- one overrides getRadius -- so never call the rigid-body accessors blind.
  local okE, ep = pcall(function () return entity.getPos and entity:getPos() end)
  local okS, sp = pcall(function () return ship.getPos and ship:getPos() end)
  if not (okE and ep and okS and sp) then return nil end
  local okR, er = pcall(function () return entity.getRadius and entity:getRadius() or 0 end)
  local okSR, sr = pcall(function () return ship.getRadius and ship:getRadius() or 0 end)
  local radius = (okR and tonumber(er) or 0) + (okSR and tonumber(sr) or 0)
  local dx, dy, dz = ep.x - sp.x, ep.y - sp.y, ep.z - sp.z
  return math.max(0, math.sqrt(dx*dx + dy*dy + dz*dz) - radius)
end

function Targeting.Radius (entity)
  if not entity then return 0 end
  if entity.body and entity.body.getBoundingRadius then
    return entity.body:getBoundingRadius()
  end
  if entity.getRadius then
    local ok, radius = pcall(entity.getRadius, entity)
    if ok and type(radius) == 'number' then return radius end
  end
  return 0
end

function Targeting.IsTargetable (entity)
  if not entity or entity.deleted then return false end
  if entity.isDestroyed and entity:isDestroyed() then return false end
  if entity.isWormhole then return true end
  if not entity.body then return false end
  if entity.isAlive and entity:isAlive() then return true end
  if entity.isPlanet then return true end
  return entity.hasYield and entity:hasYield() or false
end

function Targeting.ScreenScore (x, y, bx, by, bw, bh, aim, pad)
  pad = pad or 12
  if aim.x < bx - pad or aim.x > bx + bw + pad
     or aim.y < by - pad or aim.y > by + bh + pad then
    return nil
  end
  local dx, dy = aim.x - x, aim.y - y
  return dx*dx + dy*dy
end

return Targeting
