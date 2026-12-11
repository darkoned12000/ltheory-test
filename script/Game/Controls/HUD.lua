local CameraBindings = require('Game.Controls.CameraBindings')
local Cargo = require('Game.Cargo')
local ShipBindings = require('Game.Controls.ShipBindings')
local Disposition = require('Game.Components.Dispositions')
local Frustum = require('Game.Frustum')
local Radar = require('Game.Radar')
local ScannerDB = require('Game.ScannerDB')
local Sector = require('Game.Region')
local Seed = require('Game.Seed')
local Targeting = require('Game.Targeting')
local Container = require('UI.Container')

-- Scratch vector for the frustum pre-cull in drawTargets. The target list
-- holds every live, damageable entity in the system -- with a streamed
-- asteroid field that is ~10,600 rocks -- and the loop below runs every
-- frame. Allocating a Vec3f per entity per frame was pure GC pressure.
local scratchPos = Vec3f()

local HUD = {}
HUD.__index = HUD
setmetatable(HUD, UI.Panel)

HUD.name      = 'HUD'
HUD.focusable = true
HUD:setPadUniform(8)

function HUD:onEnable ()
  -- TODO : Wtf does this do? Who wrote this?? WHY.
  local pCamera = self.gameView.camera
  local camera = self.gameView.camera
  camera:warp()
  camera:lerpFrom(pCamera.pos, pCamera.rot)
  self:refreshRadarContacts()
end

--[[
  drawTargets -- target brackets + pick the lock candidate
  ----------------------------------------------------------------------------
  Iterates `self.targets.tracked` (every live, damageable entity in the system
  -- see Util/TrackingList.lua) and draws a bracket around those on screen. It
  ALSO decides which entity `self.target` is: the alive, friendly-ish tracked
  entity closest to the screen center (within 128px). That candidate is what
  `LockTarget` (key T) locks onto. The bracket drawing itself is gated by
  Config.ui.showTrackers, but the `self.target` selection always runs so
  locking works even with brackets hidden.
]]
-- Bluish clickable boxes for NPC caps near the player (docs/npcwork.md).
-- The boxes are rebuilt every frame in drawTargets and consumed by the click
-- handler in onInput: a click inside a box opens the NPC info panel
-- (GameView.infoPanel) and sets its subject to the cap.
function HUD:resetNpcBoxes ()
  self.npcBoxes = {}
end

function HUD:addNpcBox (e, bx, by, bw, bh)
  self.npcBoxes[#self.npcBoxes + 1] = { e = e, x = bx, y = by, w = bw, h = bh }
end

function HUD:usesMouseAim ()
  return Targeting.UsesMouseAim(Input.GetActiveDeviceType())
end

function HUD:getAimPoint ()
  local camera = self.gameView.camera
  if self:usesMouseAim() then
    return camera:windowToScreen(Input.GetMousePosition())
  end
  return Vec2f(self.sx * 0.5 + self.sx * 0.5 * (self.aimX or 0),
    self.sy * 0.5 - self.sy * 0.5 * (self.aimY or 0))
end

function HUD:getAimRay ()
  local camera = self.gameView.camera
  if self:usesMouseAim() then
    return camera:mouseToRay(1e9)
  end
  return camera:ndcToRay(Vec3f(self.aimX or 0, self.aimY or 0, 0), 1e9)
end

function HUD:getScannerDirection ()
  local ray = self:getAimRay()
  return Vec3f(ray.dirx, ray.diry, ray.dirz)
end

function HUD:pickTarget ()
  local ray = self:getAimRay()
  local planes = Frustum.getCurrent()
  local playerShip = self.player:getControlling()
  local best, bestDistance
  for i = 1, #self.targets.tracked do
    local target = self.targets.tracked[i]
    if target ~= playerShip and Targeting.IsTargetable(target) then
      local pos
      if target.body then target.body:getPos(scratchPos); pos = scratchPos
      else
        local okP, p = pcall(target.getPos, target)
        if okP then pos = p end
      end
      if not pos then goto continue end
      do
        local radius = Targeting.Radius(target)
        if not planes or Frustum.sphereVisible(planes, pos.x, pos.y, pos.z, radius * 1.15) then
          local distance = Targeting.RaySphereDistance(
            ray.px, ray.py, ray.pz, ray.dirx, ray.diry, ray.dirz,
            pos.x, pos.y, pos.z, radius)
          if distance and distance >= ray.tMin and distance <= ray.tMax
             and (not bestDistance or distance < bestDistance) then
            best, bestDistance = target, distance
          end
        end
      end
    end
    ::continue::
  end
  return best
end

function HUD:drawTargets (a)
  local camera = self.gameView.camera
  self:resetNpcBoxes()

  local cTarget = Color(1.0, 0.5, 0.1, 1.0 * a)
  local cLock = Color(1.0, 0.5, 0.1, 1.0 * a)

  local player = self.player
  local playerShip = player:getControlling()
  local playerTarget = playerShip:getTarget()

  local closest, closestDistance = nil, math.huge
  local aim = self:getAimPoint()
  local showTrackers = Config.ui.showTrackers
  local ray = showTrackers and self:getAimRay() or nil

  -- The tracked list is EVERY live, damageable entity in the system. With a
  -- streamed asteroid field that is ~10,600 rocks, and this loop ran over all
  -- of them every frame: one Vec3f allocation for the position and five more
  -- inside the NDC transform, per rock, per frame. Measured at 1.78 ms -- the
  -- largest item in the frame that was not the scene render itself.
  --
  -- The frustum cull below is what removes that cost. The view cone (built
  -- once per frame by GameView, and still current when the UI pass runs) says
  -- whether an entity can be on screen at all. An entity outside the cone
  -- cannot be the lock candidate -- the candidate test requires it to be
  -- inside the screen rectangle -- so it only contributes the off-screen
  -- hostile indicator, which is drawn solely for HOSTILE entities
  -- (disposition < 0). Everything else can be dropped without projecting it.
  --
  -- The test is a sphere, not a point, and the sphere is the entity's own
  -- bounding radius: a big rock straddling the screen edge still has geometry
  -- on screen, and the bracket is drawn from its bounding box, not its centre.
  local planes = Frustum.getCurrent()

  for i = 1, #self.targets.tracked do
    local target = self.targets.tracked[i]
    if target ~= playerShip and Targeting.IsTargetable(target) then
      local disp = target.getOwnerDisposition and target:getOwnerDisposition(player) or 0
      local pos
      if target.body then target.body:getPos(scratchPos); pos = scratchPos
      else
        local okP, p = pcall(target.getPos, target)
        if okP then pos = p end
      end
      if not pos then goto continue end
      do
      local radius = Targeting.Radius(target)
      local culled = false
      if planes and disp >= 0 then
        culled = not Frustum.sphereVisible(planes, pos.x, pos.y, pos.z, radius * 1.15)
      end
      if not culled then
        if ray then
          local pickDistance = Targeting.RaySphereDistance(
            ray.px, ray.py, ray.pz, ray.dirx, ray.diry, ray.dirz,
            pos.x, pos.y, pos.z, radius)
          if pickDistance and pickDistance >= ray.tMin and pickDistance <= ray.tMax
             and pickDistance < closestDistance then
            closest, closestDistance = target, pickDistance
          end
        end
        local ndc = camera:worldToNDC(pos)
        local ndcMax = max(abs(ndc.x), abs(ndc.y))

        if ndcMax <= 1.0 and ndc.z > 0 then
          if showTrackers then
            local c = Disposition.GetColor(disp)
            c.a = a * c.a
            do -- Draw rounded box corners
              local bx1, by1, bsx, bsy = camera:entityToScreenSphere(target)
              local bx2, by2 = bx1 + bsx, by1 + bsy
              UI.DrawEx.Wedge(bx2, by1, 4, 4, 0.125, 0.2, c)
              UI.DrawEx.Wedge(bx1, by1, 4, 4, 0.375, 0.2, c)
              UI.DrawEx.Wedge(bx1, by2, 4, 4, 0.625, 0.2, c)
              UI.DrawEx.Wedge(bx2, by2, 4, 4, 0.875, 0.2, c)
              if playerTarget == target then
                UI.DrawEx.Wedge(bx2, by1, 12, 12, 0.125, 0.3, cLock)
                UI.DrawEx.Wedge(bx1, by1, 12, 12, 0.375, 0.3, cLock)
                UI.DrawEx.Wedge(bx1, by2, 12, 12, 0.625, 0.3, cLock)
                UI.DrawEx.Wedge(bx2, by2, 12, 12, 0.875, 0.3, cLock)
              elseif self.target == target then
                UI.DrawEx.Wedge(bx2, by1, 8, 8, 0.125, 0.2, cTarget)
                UI.DrawEx.Wedge(bx1, by1, 8, 8, 0.375, 0.2, cTarget)
                UI.DrawEx.Wedge(bx1, by2, 8, 8, 0.625, 0.2, cTarget)
                UI.DrawEx.Wedge(bx2, by2, 8, 8, 0.875, 0.2, cTarget)
              end
            end
          end

          local ss = camera:ndcToScreen(ndc)
          local dist = ss:distance(aim)
          -- Bluish clickable boxes for NPC caps near the player (docs/npcwork.md).
          -- The click handler is HUD:onInput; setSubject opens the info panel.
          -- Passive boxes are range-gated to visual range; the player's own
          -- target always shows them.
          if target.getOwner and target:getOwner() and (playerTarget == target or dist < 6000) then
            local bx, by = ss.x - 6, ss.y - 8
            local bw, bh = 20, 14
            UI.DrawEx.Rect(bx, by, bw, bh, Color(0, 0.5, 1.0, 0.85))
            self:addNpcBox(target, bx, by, bw, bh)
          end
          -- NPC cap names: draw near the bracket, above the box.
          if target.name and (playerTarget == target or dist < 6000) then
            local name = target.getRegistryName and target:getRegistryName(false) or target:getName()
            UI.DrawEx.TextAdditive('NovaMono', name, 14,
              ss.x + 8, ss.y - 8, 0, 0, 1, 1, 1, a, 0.0, 0.0)
          end
        else
          if showTrackers then
            ndc.x = ndc.x / ((1 + 16/camera.sx) * ndcMax)
            ndc.y = ndc.y / ((1 + 16/camera.sy) * ndcMax)
            local x = ( ndc.x + 1)/2 * camera.sx
            local y = (-ndc.y + 1)/2 * camera.sy
            if disp < 0.0 then
              local c = Disposition.GetColor(disp)
              c.a = a * c.a * 0.5
              UI.DrawEx.Point(x, y, 64, c)
            end
          end
        end
      end
      end
    end
    ::continue::
  end

  -- Stash the best lock candidate for controlTargetLock to consume (see
  -- HUD:onInput -> ShipBindings.LockTarget).
  self.target = showTrackers and closest or nil
end

--[[
  drawLock -- reticle arrow + health bar for the LOCKED target
  ----------------------------------------------------------------------------
  `self.player:getControlling():getTarget()` is the entity the player locked
  with T. We draw a direction arrow toward it and, if it has health, a colored
  health bar with `cur / max` text. If the locked target has been destroyed we
  clear the lock so the HUD stops tracking a corpse.
]]
function HUD:drawLock (a)
  local playerShip = self.player:getControlling()
  local target = self.player:getControlling():getTarget()
  -- Dead or swept target: drop the stale lock. (A cap killed by
  -- System:sweepDestroyed() gets its body invalidated on the same frame the
  -- next draw runs -- see docs/npcwork.md.)
  if target and not Targeting.IsTargetable(target) then
    playerShip:setTarget(nil)
    target = nil
  end
  if not target or (target.isDestroyed and target:isDestroyed()) then
    -- Target died (or was swept from the world): drop the lock.
    if target then playerShip:setTarget(nil) end
    self:updateInfoPanel(nil)
    return
  end
  local camera = self.gameView.camera
  local center = Vec2f(self.sx / 2, self.sy / 2)

  -- Registry-style target bracket. This remains visible even when passive
  -- trackers are disabled, so the player always sees what T has locked.
  local bx, by, bw, bh = camera:entityToScreenSphere(target)
  local box = math.min(140, math.max(28, math.max(bw, bh) * 1.25))
  local mx, my = bx + bw * 0.5 - box * 0.5, by + bh * 0.5 - box * 0.5
  local hostile = target.getOwnerDisposition and target:getOwnerDisposition(self.player) < 0 or false
  local pulse = 0.82 + 0.18 * math.sin(Time.GetRaw() * 0.006)
  local bracket = hostile and Color(1.0, 0.15, 0.1, a * pulse)
    or Color(0.1, 0.75, 1.0, a * pulse)
  local outer = box + 8
  local ox, oy = mx - 4, my - 4
  local echo = hostile and Color(1.0, 0.15, 0.1, 0.25 * a)
    or Color(0.1, 0.75, 1.0, 0.25 * a)
  UI.DrawEx.Wedge(ox + outer, oy, 18, 18, 0.125, 0.22, echo)
  UI.DrawEx.Wedge(ox, oy, 18, 18, 0.375, 0.22, echo)
  UI.DrawEx.Wedge(ox, oy + outer, 18, 18, 0.625, 0.22, echo)
  UI.DrawEx.Wedge(ox + outer, oy + outer, 18, 18, 0.875, 0.22, echo)
  UI.DrawEx.Wedge(mx + box, my, 18, 18, 0.125, 0.34, bracket)
  UI.DrawEx.Wedge(mx, my, 18, 18, 0.375, 0.34, bracket)
  UI.DrawEx.Wedge(mx, my + box, 18, 18, 0.625, 0.34, bracket)
  UI.DrawEx.Wedge(mx + box, my + box, 18, 18, 0.875, 0.34, bracket)
  UI.DrawEx.Cross(mx + box * 0.5, my + box * 0.5, 4, bracket)

  -- Shield bar for locked targets that carry one.
  if target.hasShield and target:hasShield() then
    local ndc = camera:worldToNDC(target:getPos())
    local ndcMax = max(abs(ndc.x), abs(ndc.y))
    if ndcMax <= 1.0 and ndc.z > 0 then
      local ss = camera:ndcToScreen(ndc)
      local bw, bh = 120, 6
      local bx, by = ss.x - bw / 2, ss.y - 18
      local frac = target:getShieldNormalized()
      UI.DrawEx.Rect(bx, by, bw, bh, Color(0.05, 0.12, 0.20, 0.8 * a))
      UI.DrawEx.Rect(bx, by, bw * frac, bh, Color(0.25, 0.65, 1.0, a))
    end
  end

  -- Health bar for the locked target (only if it is damageable)
  if target.health then
    local ndc = camera:worldToNDC(target:getPos())
    local ndcMax = max(abs(ndc.x), abs(ndc.y))
    if ndcMax <= 1.0 and ndc.z > 0 then
      local ss = camera:ndcToScreen(ndc)
      local bw, bh = 120, 10
      local bx, by = ss.x - bw / 2, ss.y - 40
      local frac = target:getHealthNormalized()
      UI.DrawEx.Rect(bx, by, bw, bh, Color(0.1, 0.1, 0.1, 0.7 * a))
      UI.DrawEx.Rect(bx, by, bw * frac, bh,
        frac > 0.5 and Color(0.2, 0.9, 0.2, a)
        or frac > 0.25 and Color(0.9, 0.8, 0.2, a)
        or Color(0.9, 0.2, 0.2, a))
      UI.DrawEx.TextAdditive('NovaMono',
        string.format('%d / %d', target:getHealth(), target.healthMax),
        14, bx, by - 16, bw, 16, 1, 1, 1, a, 0.0, 0.0)
      -- The target's name above the bar (NPC caps are named -- docs/npcwork.md).
      if target.name then
        UI.DrawEx.TextAdditive('NovaMono', target:getName(), 14,
          bx, by - 70, bw, 14, 1, 1, 1, a, 0.0, 0.0)
      end
    end
  end

  do -- Direction indicator
    local r = 96
    local pos = target:getPos()
    local ndc = camera:worldToNDC(pos)
    local ndcMax = max(abs(ndc.x), abs(ndc.y))
    if ndcMax > 1 or ndc.z <= 0 then ndc:idivs(ndcMax) end
    local ss = camera:ndcToScreen(ndc)
    local dir = ss - center
    local dist = dir:length()
    if dist > 1 then
      dir:inormalize()
      ss = center + dir:scale(r)
      local a = a * (1.0 - exp(-max(0.0, dist / (r + 16) - 1.0)))
      UI.DrawEx.Arrow(ss, dir:scale(6), Color(1.0, 0.5, 0.1, a))
    end
  end

  -- Impact point
  if playerShip.socketSpeedMax > 0 and target.body then
    local tHit, pHit = Math.Impact(
      playerShip:getPos(),
      target:getPos(),
      playerShip:getVelocity(),
      target:getVelocity(),
      playerShip.socketSpeedMax)

    if tHit then
      local ndc = camera:worldToNDC(pHit)
      local ndcMax = max(abs(ndc.x), abs(ndc.y))
      if ndcMax <= 1 and ndc.z > 0 then
        local ss = camera:ndcToScreen(ndc)
        UI.DrawEx.Cross(ss.x, ss.y, 4, Color(1.0, 0.5, 0.1, a))
      end
    end
  end
end

function HUD:setNotice (text)
  self.notice = text
  self.noticeTime = 3
end

function HUD:drawInteractionPrompt (a)
  local ship = self.player:getControlling()
  if not (ship and ship.body) then return end
  local x, y, sx, sy = self:getRectGlobal()
  local text = self.noticeTime > 0 and self.notice or nil
  local target = ship:getTarget()
  if not text and ship.actions then
    for i = #ship.actions, 1, -1 do
      local action = ship.actions[i]
      if action.getName and action:getName():sub(1, 4) == 'Scan' then
        text = string.format('SCANNING %d%%', math.min(100,
          math.floor(((action.t or 0) / math.max(0.01, action.duration or 1)) * 100)))
        break
      end
    end
  end
  if not text and ship.actions then
    for i = #ship.actions, 1, -1 do
      local action = ship.actions[i]
      if action.getName and action:getName():sub(1, 6) == 'MineAt' then
        if action.maxCount then
          local item = action.target:getYield().item:getName()
          local left = action.target.getYieldRemaining and action.target:getYieldRemaining() or 0
          text = string.format('EXTRACTING %s  %d / %d  LEFT %d', item,
            action.extracted or 0, action.maxCount, left)
        else
          text = 'BRAKING TO MINE'
        end
        break
      end
    end
  end
  if not text and target and target.hasYield then
    local scanStatus = ship:getScanStatus(target)
    local mineStatus = ship:getMiningStatus(target)
    if scanStatus == 'ready' then text = 'C  SCAN'
    elseif scanStatus == 'out of range' then text = string.format('SCAN RANGE %d m', (Config.game and Config.game.scanRange) or 2000)
    elseif mineStatus == 'ready' then text = 'X  MINE'
    elseif mineStatus == 'mining' then text = 'EXTRACTING'
    elseif mineStatus == 'approach' then text = string.format('APPROACH %d m TO MINE', (Config.game and Config.game.miningRange) or 250)
    elseif mineStatus == 'stop' then text = 'X  BRAKE & MINE'
    elseif mineStatus == 'align' then text = 'ALIGN WITH DEPOSIT TO MINE'
    elseif mineStatus == 'cargo full' then text = 'CARGO FULL - DEPOSIT REMAINS'
    end
  end
  local root = ship:getRoot()
  if not text and ship.scanNotice and root and root.getTime and root:getTime() < (ship.scanNoticeUntil or 0) then
    text = ship.scanNotice
  end
  if text then
    UI.DrawEx.TextAdditive('NovaMono', text, 15, x + sx * 0.5, y + sy - 118,
      0, 0, 0.4, 0.9, 1.0, a, 0.5, 0)
  end
end

function HUD:drawCargoPanel (a)
  local ship = self.player:getControlling()
  if not (ship and ship.body and ship.hasInventory and ship:hasInventory()) then return end
  local x, y, sx, sy = self:getRectGlobal()
  local lines = Cargo.Lines(ship)
  local shown = math.min(#lines, 4)
  local width = math.min(230, sx * 0.24)
  local height = 42 + shown * 17 + (#lines > shown and 17 or 0)
  local left, top = x + sx - width - 12, y + sy - height - 58
  UI.DrawEx.Panel(left, top, width, height, Color(0.02, 0.03, 0.06, 0.72 * a), 0.5)
  UI.DrawEx.RectOutline(left, top, width, height, Color(0.25, 0.55, 0.75, 0.55 * a))
  UI.DrawEx.TextAdditive('NovaMono', Cargo.FormatSummary(ship), 13,
    left + 10, top + 8, 0, 0, 0.45, 0.85, 1.0, a, 0, 0)
  if #lines == 0 then
    UI.DrawEx.TextAdditive('NovaMono', 'HOLD EMPTY', 12,
      left + 10, top + 29, 0, 0, 0.65, 0.75, 0.8, a, 0, 0)
    return
  end
  for i = 1, shown do
    local entry = lines[i]
    UI.DrawEx.TextAdditive('NovaMono', string.format('%s  x%d  (%d)',
      entry.name, entry.count, entry.mass), 12,
      left + 10, top + 28 + (i - 1) * 17, 0, 0, 0.75, 0.82, 0.88, a, 0, 0)
  end
  if #lines > shown then
    UI.DrawEx.TextAdditive('NovaMono', string.format('+%d MORE', #lines - shown), 12,
      left + 10, top + 28 + shown * 17, 0, 0, 0.65, 0.75, 0.8, a, 0, 0)
  end
end

function HUD:drawRadar (a)
  local ship = self.player:getControlling()
  if not (ship and ship.body) then return end
  local x, y, sx, sy = self:getRectGlobal()
  local base = math.min(72, sx * 0.08)
  local radius = math.min(sy * 0.28, base * (self.radarExpanded and 1.45 or 1) * (self.radarScale or 1))
  local range = ((Config.game and Config.game.radarRange) or 50000) * (self.radarScale or 1)
  local cx, cy = x + radius + 24, y + sy - radius - 28
  self.radarBounds = { x = cx, y = cy, radius = radius }
  local dim = Color(0.05, 0.35, 0.55, 0.55 * a)
  UI.DrawEx.Ring(cx, cy, radius, dim)
  UI.DrawEx.Ring(cx, cy, radius * 0.5, dim)
  UI.DrawEx.Line(cx - radius, cy, cx + radius, cy, dim)
  UI.DrawEx.Line(cx, cy - radius, cx, cy + radius, dim)
  UI.DrawEx.TextAdditive('NovaMono', Radar.FormatRange(range), 10,
    cx + radius * 0.68, cy - radius * 0.72, 0, 0, 0.35, 0.75, 0.9, 0.7 * a, 0, 0)
  UI.DrawEx.TextAdditive('NovaMono', Radar.FormatRange(range * 0.5), 10,
    cx + radius * 0.34, cy - radius * 0.36, 0, 0, 0.35, 0.75, 0.9, 0.7 * a, 0, 0)
  local sweep = Time.GetRaw() * 0.001
  UI.DrawEx.Line(cx, cy, cx + math.cos(sweep) * radius,
    cy + math.sin(sweep) * radius, Color(0.1, 0.8, 1.0, 0.35 * a))

  local origin = ship:getPos()
  local right, forward = ship:getRight(), ship:getForward()
  local contacts = self.radarContacts or {}
  for _, contact in ipairs(contacts) do
    if Radar.ShowSignal(contact.signal, Config.ui and Config.ui.radarFilters) then
    local p = contact.position
    if p then
      local delta = Vec3f(p.x - origin.x, p.y - origin.y, p.z - origin.z)
      local blip = Radar.Blip(delta, right, forward, range, radius)
      if blip then
        local tier = contact.tier or 1
        local color
        if contact.signal == 'star' then color = Color(1.0, 0.85, 0.35, a)
        elseif contact.signal == 'planet' then color = Color(0.65, 0.45, 1.0, a)
        elseif contact.signal == 'station' then color = Color(0.2, 0.9, 1.0, a)
        elseif contact.signal == 'ore' then color = Color(0.2, 1.0, 0.5, a)
        elseif contact.signal == 'asteroid' then color = Color(0.12, 0.65, 0.35, 0.8 * a)
        else color = tier >= 3 and Color(0.1, 0.9, 1.0, a) or Color(0.1, 0.45, 0.9, 0.7 * a) end
        UI.DrawEx.Point(cx + blip.x, cy + blip.y,
          contact.signal == 'star' and 6 or (tier >= 3 and 4 or 3), color)
      end
    end
    end
  end

  local buttonSize = 22
  local plusX, minusX = cx + radius + 8, cx + radius + 8
  local plusY, minusY = cy - buttonSize - 4, cy + 4
  self.radarButtons = {
    plus = { x = plusX, y = plusY, sx = buttonSize, sy = buttonSize },
    minus = { x = minusX, y = minusY, sx = buttonSize, sy = buttonSize },
  }
  for _, button in pairs(self.radarButtons) do
    UI.DrawEx.Rect(button.x, button.y, button.sx, button.sy, Color(0.01, 0.05, 0.08, 0.8 * a))
    UI.DrawEx.RectOutline(button.x, button.y, button.sx, button.sy, Color(0.1, 0.7, 1.0, 0.8 * a))
  end
  UI.DrawEx.TextAdditive('NovaMono', '+', 16, plusX, plusY, buttonSize, buttonSize,
    1, 1, 1, a, 0.5, 0.5)
  UI.DrawEx.TextAdditive('NovaMono', '-', 16, minusX, minusY, buttonSize, buttonSize,
    1, 1, 1, a, 0.5, 0.5)
  local rockCount = 0
  for _, contact in ipairs(contacts) do
    if contact.signal == 'ore' or contact.signal == 'asteroid' then rockCount = rockCount + 1 end
  end
  UI.DrawEx.TextAdditive('NovaMono', string.format('RADAR %s  ROCKS %d',
    Radar.FormatRange(range), rockCount), 11,
    cx - radius, cy + radius + 4, 0, 0, 0.4, 0.8, 1.0, 0.8 * a, 0, 0)
  UI.DrawEx.TextAdditive('NovaMono', 'SPACE expand / wheel zoom', 10,
    cx - radius, cy + radius + 20, 0, 0, 0.3, 0.7, 1.0, 0.6 * a, 0, 0)
end

function HUD:drawScannerSpectrum (a)
  local ship = self.player:getControlling()
  if not (ship and ship.body) then return end
  local x, y, sx, sy = self:getRectGlobal()
  local width = math.min(440, sx * 0.42)
  local height = 58
  local left = x + (sx - width) * 0.5
  local top = y + sy - height - 28
  UI.DrawEx.Panel(left - 10, top - 12, width + 20, height + 30,
    Color(0.01, 0.03, 0.06, 0.45 * a), 0.4)
  local bars = (Config.game and Config.game.scannerBars) or 64
  local contacts = self.radarContacts or {}
  local aperture = (Config.game and Config.game.scannerAperture) or 45
  local values = Radar.Spectrum(contacts, ship:getPos(), Time.GetRaw() * 0.001, bars,
    self:getScannerDirection(), math.cos(math.rad(aperture)))
  local step = width / bars
  for i = 1, bars do
    local h = math.max(1, values[i] * height)
    UI.DrawEx.Rect(left + (i - 1) * step, top + height - h,
      math.max(1, step - 1), h, Color(0.08, 0.65, 1.0, (0.35 + values[i] * 0.65) * a))
  end
  UI.DrawEx.Line(left, top + height, left + width, top + height, Color(0.1, 0.7, 1.0, 0.7 * a))
  UI.DrawEx.TextAdditive('NovaMono', 'Hz', 10, left, top + height + 4,
    0, 0, 0.3, 0.8, 1.0, 0.7 * a, 0, 0)
  UI.DrawEx.TextAdditive('NovaMono', 'MHz', 10, left + width * 0.45, top + height + 4,
    0, 0, 0.3, 0.8, 1.0, 0.7 * a, 0, 0)
  UI.DrawEx.TextAdditive('NovaMono', 'GHz', 10, left + width * 0.78, top + height + 4,
    0, 0, 0.3, 0.8, 1.0, 0.7 * a, 0, 0)
  UI.DrawEx.TextAdditive('NovaMono', 'THz', 10, left + width - 24, top + height + 4,
    0, 0, 0.3, 0.8, 1.0, 0.7 * a, 0, 0)
end

function HUD:drawReticle (a)
  -- The reticle does not draw over the debug panel: the custom pointer is
  -- there. The reticle tracks the aim input; with a mouse the aim point is
  -- the cursor (and turrets fire along camera:mouseToRay, so the ring ==
  -- the impact point on screen). With a controller (no cursor) it tracks
  -- the aim stick (self.aimX/aimY from the thrust controller).
  local debugWindow = self.gameView.debugWindow
  local overPanel = debugWindow and debugWindow:isEnabled()
                    and debugWindow:containsPoint(
                      Input.GetMousePosition().x, Input.GetMousePosition().y)
  if overPanel then return end

  local c = Color(0.1, 0.5, 1.0, a)
  local aim = self:getAimPoint()
  local x, y = aim.x, aim.y
  UI.DrawEx.Ring(x, y, 16, c)
  UI.DrawEx.Cross(x, y, 5, Color(0.2, 0.8, 1.0, 0.8 * a))
end

-- The name of the key a binding is bound to, if it is a plain key.
--
-- The dock prompt used to say "Press ??? to Dock", which is no use at all:
-- the player cannot act on a prompt that does not say which key, and for a
-- JUMPGATE it did not say where the gate went either.
-- The name of the key a binding is bound to, if it is a plain key.
--
-- Button.ToString returns the raw ENUM NAME -- "Button_Keyboard_F" -- so
-- the prefix is stripped: the prompt should say "Press F to Dock", not
-- "Press Button_Keyboard_F to Dock".
local function bindingKeyName (binding)
  local c = binding and binding.control
  if not c then return nil end
  local raw
  if c.key then
    raw = tostring(Button.ToString(c.key))
  elseif c.controls then
    for _, sub in ipairs(c.controls) do
      if sub.key then raw = tostring(Button.ToString(sub.key)) break end
    end
  end
  if not raw then return nil end
  return raw:match('Button_Keyboard_(.+)$')
      or raw:match('Button_Gamepad_(.+)$')
      or raw
end

function HUD:drawDockPrompt (a)
  local x, y, sx, sy = self:getRectGlobal()
  local text = 'Press ??? to Dock'
  local key = bindingKeyName(ShipBindings.Dock)
  if key then text = 'Press ' .. key .. ' to Dock' end

  -- A jumpgate says where it goes. "Press F to Dock" is fine for a station;
  -- for a gate, where you will END UP is the entire question.
  local d = self.dockable
  if d and d.getPartnerName then
    local dest = d:getPartnerName()
    if dest and dest ~= '' then
      text = text .. '  --  ' .. dest
    end
  elseif d and d.shipyard then
    text = text .. '  [SHIPYARD: REPAIR / REFIT / UPGRADE]'
  end

  UI.DrawEx.TextAdditive(
    'NovaMono',
    text,
    16,
    x, y, sx, sy,
    1, 1, 1, self.dockPromptAlpha * a,
    0.5, 0.99
  )
end

function HUD:drawAtmosphereWarning (a)
  local ship = self.player:getControlling()
  if not (ship and ship.atmoWarning) then return end

  local text  = Config.render.planet.atmoBubbleMsg or 'ATMOSPHERE - PULL UP'
  local bound = Cache.Font('NovaMono', 20):getSize(text)

  -- Blink so it reads as an alert, but never fully vanish.
  local blink = 0.65 + 0.35 * math.sin(Time.GetRaw() * 0.012)

  -- LTheory-styled plate: a dark plate + accent border behind bright text.
  -- (Additive red text over a bright nebula was unreadable.)
  local padX, padY = 28, 14
  local bw, bh = bound.z + padX * 2, bound.w + padY * 2
  local x, y, sx, sy = self:getRectGlobal()
  local bx = x + (sx - bw) / 2
  local by = y + sy * 0.10

  UI.DrawEx.PushAlpha(a * blink)
  UI.DrawEx.Panel(bx, by, bw, bh, Color(0.22, 0.015, 0.03, 0.95), 0.6)
  UI.DrawEx.RectOutline(bx, by, bw, bh, Color(1.0, 0.15, 0.25, 1.0))
  UI.DrawEx.TextAlpha('NovaMono', text, 20,
    bx, by, bw, bh,
    1.0, 0.90, 0.88, 1.0,
    0.5, 0.5)
  UI.DrawEx.PopAlpha()
end

-- The app, reached through the game view: HUD instances are created by
-- MasterControl, which never hands them the LTheory instance itself, so
-- `self.ltheory` alone is nil and any check gated on it is dead. GameView
-- carries the app.
function HUD:app ()
  return self.ltheory or (self.gameView and self.gameView.ltheory)
end

-- Does a UI view own gameplay input right now? Every modal page (the menu, a
-- station screen) and every node view (map, ship, interaction) does. One
-- predicate, read by every control path, so a new view cannot leak ship
-- controls by forgetting a check.
function HUD:uiOwnsInput ()
  local app = self:app()
  if not app then return false end
  if app.isNodeViewOpen and app:isNodeViewOpen() then return true end
  if app.anyScreenOpen and app:anyScreenOpen() then return true end
  return false
end

-- Put the ship down while the UI is up. The node views do NOT pause the
-- world, so the thrust and turret commands we issued last frame stay applied
-- unless they are cleared here -- and the HUD's input handler returns early
-- while a view is open, so this is the only place that can clear them.
--
-- FIRE IS LATCHED, not just dropped: the click that closes a view (or a
-- click that lands on a node) is still a held mouse button on the next
-- frame, and would otherwise become a shot. The latch holds until the
-- trigger is actually released.
function HUD:stopShipControls ()
  if ShipBindings.Fire:get() > 0 then self.fireLatched = true end

  local ship = self.player and self.player:getControlling()
  if ship and ship.hasThrustController and ship:hasThrustController() then
    ship:getThrustController():setThrust(0, 0, 0, 0, 0, 0, 0)
  end
  if ship and ship.iterSocketsByType then
    local SocketType = require('Game.SocketKind')
    for turret in ship:iterSocketsByType(SocketType.Turret) do turret.firing = 0 end
  end
  self.aimX = 0
  self.aimY = 0
end

function HUD:controlThrust (e)
  if not e:hasThrustController() then return end
  local c = e:getThrustController()

  -- The ship's controls are read straight from the key bindings here, not
  -- through the UI input tree, so a screen or node view has to be asked for
  -- explicitly. See uiOwnsInput / stopShipControls.
  if self:uiOwnsInput() then
    c:setThrust(0, 0, 0, 0, 0, 0, 0)
    self.aimX = 0
    self.aimY = 0
    return
  end

  c:setThrust(
    ShipBindings.ThrustZ:get(),
    ShipBindings.ThrustX:get(),
    0,
    ShipBindings.Yaw:get(),
   -ShipBindings.Pitch:get(),
    ShipBindings.Roll:get(),
    ShipBindings.Boost:get())
  self.aimX = c.yaw
  self.aimY = c.pitch
end

function HUD:controlTurrets (e)
  local targetPos, targetVel
  local target = e:getTarget()
  -- Wormholes are lockable navigation targets but have no rigid body, so
  -- Entity:getVelocity() would assert. Only physical targets can drive
  -- projectile lead/auto-aim; a gate lock still uses the normal reticle aim.
  if target and target.body and target:getOwnerDisposition(self.player) <= 0.0 then
    targetPos = target:getPos()
    targetVel = target:getVelocity()
  end

  -- The turrets are the ship's too: a screen or node view takes them with it.
  local screenUp = self:uiOwnsInput()
  -- A latched trigger is a click the UI already used. Keep the turrets cold
  -- until the button is released, then resume normally.
  if self.fireLatched then
    if ShipBindings.Fire:get() > 0 then
      local SocketType = require('Game.SocketKind')
      for turret in e:iterSocketsByType(SocketType.Turret) do turret.firing = 0 end
      return
    end
    self.fireLatched = false
  end
  local firing   = (not screenUp) and ShipBindings.Fire:get() > 0 and 1 or 0
  local camera   = self.gameView.camera
  -- Reticle/turret parity: mouse aims via cursor (turrets along mouseToRay),
  -- controller has no cursor so aims via stick NDC (turrets along ndcToRay).
  -- drawReticle() uses the same branch, so the ring == impact point in both
  -- cases. Keep mouse path unchanged to avoid regressing KBM.
  local fallback
  if self:usesMouseAim() then
    fallback = camera:mouseToRay(1):getPoint(e.socketRangeMin)
  else
    local ndc = Vec3f(self.aimX or 0, self.aimY or 0)
    fallback = camera:ndcToRay(ndc, 1):getPoint(e.socketRangeMin)
  end

  -- Compute a firing solution separately for each turret to support
  -- different projectile velocities & ranges
  local SocketType = require('Game.SocketKind')
for turret in e:iterSocketsByType(SocketType.Turret) do
    if Config.game.autoTarget and targetPos then
      local solution = turret:aimAtTarget(target, fallback)
      turret.firing = solution and firing or 0
    else
      turret:aimAt(fallback)
      turret.firing = firing
    end
  end
end

function HUD:updateInfoPanel (target)
  local panel = self.gameView.infoPanel
  if not panel then return end
  if target then
    panel:setSubject(target)
    panel:enable()
  else
    panel:setSubject(nil)
    panel:disable()
  end
end

function HUD:controlTargetLock (e)
  if ShipBindings.LockTarget:get() > 0.5 then
    self.target = self:pickTarget()
    e:setTarget(self.target)
  end
  if ShipBindings.ClearTarget:get() > 0.5 then e:setTarget(nil) end
  -- NPC targeting keys (docs/npcwork.md).
  if ShipBindings.TargetNearestNpc:get() > 0.5 then e:targetNearestNpc() end
  if ShipBindings.CycleNpcTarget:get() > 0.5 then e:cycleNpcTarget() end
  if ShipBindings.TargetNearestThreat:get() > 0.5 then e:targetNearestThreat() end
  if ShipBindings.Scan:get() > 0.5 then
    local ok, reason = e:scanForResources()
    if not ok then self:setNotice('SCAN: ' .. tostring(reason or 'unavailable')) end
  end
  if ShipBindings.Mine:get() > 0.5 then
    local ok, reason = e:mineTarget(e:getTarget())
    if not ok then self:setNotice('MINE: ' .. tostring(reason or 'unavailable')) end
  end

  -- Any targetable object can occupy the generic target-info panel.
  self:updateInfoPanel(e:getTarget())
end

function HUD:preferredDockable (ship)
  local target = ship:getTarget()
  if target and target.hasDockable and target:hasDockable() and Targeting.IsTargetable(target) then
    local gap = Targeting.SurfaceGap(target, ship)
    local range = (Config.game and Config.game.dockRange) or 500
    if gap and gap <= range then return target end
  end
  return self.dockable
end

function HUD:onInput (state)
  -- A modal page owns gameplay input. In particular, never start DockAt or
  -- another action while the menu/popup has paused the world underneath it --
  -- and never leave the thrust or the trigger held down while a node view is
  -- up over a world that keeps running.
  if self:uiOwnsInput() then
    self:stopShipControls()
    return
  end
  local mp = Input.GetMousePosition()
  local bounds = self.radarBounds
  if bounds and Radar.Contains(bounds.x, bounds.y, bounds.radius + 36, mp.x, mp.y) then
    local handled = false
    if Input.GetPressed(Button.Keyboard.Space) then
      self.radarExpanded = not self.radarExpanded
      handled = true
    end
    local wheel = Input.GetValue(Button.Mouse.ScrollY)
    if wheel ~= 0 then
      self.radarScale = Radar.ClampScale((self.radarScale or 1) + (wheel > 0 and 0.25 or -0.25))
      self:refreshRadarContacts()
      handled = true
    end
    if Input.GetPressed(Button.Mouse.Left) then
      for name, button in pairs(self.radarButtons or {}) do
        if mp.x >= button.x and mp.x <= button.x + button.sx
           and mp.y >= button.y and mp.y <= button.y + button.sy then
          self.radarScale = Radar.ClampScale((self.radarScale or 1) + (name == 'plus' and 0.25 or -0.25))
          self:refreshRadarContacts()
          handled = true
          break
        end
      end
    end
    if handled then return end
  end

  -- Click handling for the bluish NPC-cap boxes (docs/npcwork.md): open the
  -- info panel for the clicked cap.
  if Input.GetDown(Button.Mouse.Left) then
    local mp = Input.GetMousePosition()
    for _, b in ipairs(self.npcBoxes or {}) do
      if mp.x >= b.x and mp.x <= b.x + b.w and mp.y >= b.y and mp.y <= b.y + b.h then
        local panel = self.gameView.infoPanel
        if panel then
          panel:setSubject(b.e)
          panel:enable()
        end
        break
      end
    end
  end

  local camera = self.gameView.camera
  camera:push()

  -- Seamless debug panel interaction: while the cursor is over the open panel,
  -- its widgets are interactive (they hold mouse focus), so don't aim/fire the
  -- ship's turrets or zoom the camera from the same mouse position. Only the
  -- panel scrolls its own content.
  local debugWindow = self.gameView.debugWindow
  local overPanel = debugWindow and debugWindow:isEnabled()
                    and debugWindow:containsPoint(state.mousePosX, state.mousePosY)
  -- Modal map: while the node graph is open it owns the mouse, so the ship
  -- holds thrust/aim/fire and the camera holds zoom. Same discipline, wider
  -- gate (open anywhere, not just hovered).
  local nodeGraph = self.gameView.nodeGraph
  local mapOpen = nodeGraph and nodeGraph:isEnabled() or false
  if not overPanel and not mapOpen then
    camera:modRadius(exp(-0.1 * CameraBindings.Zoom:get()))
  end
  -- camera:modYaw(0.005 * CameraBindings.Yaw:get())
  -- camera:modPitch(0.005 * CameraBindings.Pitch:get())

  local e = self.player:getControlling()
  local busy = not e:isIdle()
  if not mapOpen and not busy then self:controlThrust(e) end

  if not overPanel and not mapOpen and not busy then self:controlTurrets(e) end

  if busy then
    if ShipBindings.ClearTarget:get() > 0.5 then e:setTarget(nil) end
    self:updateInfoPanel(e:getTarget())
  else
    self:controlTargetLock(e)
  end
  camera:pop()

  if not busy then
    local d = self:preferredDockable(e)
    if d and ShipBindings.Dock:get() > 0 then
      if d.warpOnDock and d.warp then
        -- A JUMPGATE: the ship warps on the spot. The generic dock action
        -- would fly the ship at a point BELOW the dockable, which is right
        -- for a station you pull up to and wrong for a portal you fly into.
        d:warp(e)
      else
        e:pushAction(Actions.DockAt(d))
      end
      self.dockable = nil
    end
  end
end

function HUD:refreshRadarContacts ()
  local ship = self.player:getControlling()
  if not (ship and ship.body) then self.radarContacts = {}; return end
  local origin = ship:getPos()
  local range = ((Config.game and Config.game.radarRange) or 50000) * (self.radarScale or 1)
  local range2 = range * range
  local limit = 64
  local contacts = {}
  local db = self.player:getScannerDB()
  for i = 1, #self.targets.tracked do
    local entity = self.targets.tracked[i]
    if entity ~= ship and entity.body and not entity.deleted then
      entity.body:getPos(scratchPos)
      local dx, dy, dz = scratchPos.x - origin.x, scratchPos.y - origin.y, scratchPos.z - origin.z
      local dist2 = dx*dx + dy*dy + dz*dz
      if dist2 <= range2 then
        local key = ScannerDB.Key(entity)
        local saved = ScannerDB.ContactFor(db, entity)
        local tier = math.max(ScannerDB.TierForRange(math.sqrt(dist2)) or 1, saved and saved.tier or 0)
        local signal = Radar.SignalFor(entity)
        if Radar.ShowSignal(signal, Config.ui and Config.ui.radarFilters) then
          contacts[#contacts + 1] = { key = key, entity = entity, tier = tier,
            signal = signal, distance2 = dist2,
            position = { x = scratchPos.x, y = scratchPos.y, z = scratchPos.z } }
        end
      end
    end
  end
  local world = ship:getRoot()
  if world and world.starDir and Radar.ShowSignal('star', Config.ui and Config.ui.radarFilters) then
    local sd = world.starDir
    contacts[#contacts + 1] = { key = 'system:star', signal = 'star', tier = 1,
      distance2 = 1e10,
      position = { x = origin.x + sd.x * 100000, y = origin.y + sd.y * 100000,
        z = origin.z + sd.z * 100000 } }
  end
  self.radarContacts = Radar.SelectContacts(contacts, limit)
end

function HUD:onUpdate (state)
  self.noticeTime = math.max(0, (self.noticeTime or 0) - state.dt)
  self.targets:update()
  self.dockables:update()
  self.radarTimer = (self.radarTimer or 0) + state.dt
  local screenOpen = self:app() and self:app():anyScreenOpen()
  if screenOpen then
    -- Keep the menu/dock screens responsive; refresh immediately on close.
    self.radarTimer = 0.5
  elseif self.radarTimer >= 0.5 then
    self.radarTimer = 0
    self:refreshRadarContacts()
  end

  -- V opens the map on the GALAXY level, and swaps between the two levels
  -- when it is already open.
  --
  -- It is handled HERE, and not in the map's own input handler, because that
  -- only runs while the map is open -- so pressing V in the game did nothing.
  -- The map's two levels are the SECTOR level (the bodies, the regions, the
  -- gates) and the GALAXY level (the sectors, and the gates between them),
  -- and they are LEVELS of the one node graph rather than two separate maps.
  if Input.GetPressed(Button.Keyboard.V) then
    local graph = self.gameView and self.gameView.nodeGraph
    if graph then
      if not graph:isEnabled() then
        -- One node view owns the screen at a time, exactly as with F10/I/O.
        local app = self:app()
        if app and app.closeOtherNodeViews then app:closeOtherNodeViews(graph) end
        graph:toggleEnabled()
        graph:setGalaxyLevel(true)
      else
        graph:setGalaxyLevel(not graph.galaxyLevel)
      end
    end
  end

  local f = 1.0 - exp(-state.dt * 8.0)
  local alphaT = self.dockable and 1 or 0
  self.dockPromptAlpha = Math.Lerp(self.dockPromptAlpha, alphaT, f)

  local pPos    = self.player:getControlling():getPos()
  local pRad    = self.player:getControlling():getRadius()
  local minDist = Config.game.dockRange
  self.dockable = nil
  for i = 1, #self.dockables.tracked do
    local dockable = self.dockables.tracked[i]

    local dPos = dockable:getPos()
    local dRad = dockable:getRadius()
    local dist = pPos:distance(dPos) - pRad - dRad
    if dist < minDist then
      minDist = dist
      self.dockable = dockable
    end
  end

  self:updateSectorInfo(pPos)
end

--[[---------------------------------------------------------------------------
  updateSectorInfo -- work out where you are, once per frame.

  Kept out of onDraw because the panel and the bearing marker both need it and
  it must be the SAME answer: a panel saying one region and an arrow pointing
  at another would be worse than neither.

  The heavy part -- the boundary bearing -- is recomputed only every few
  frames. The boundary does not move quickly (the ship crosses one in
  minutes), and the bearing search samples a ring of directions, so a few
  frames of staleness is invisible.
----------------------------------------------------------------------------]]
local BEARING_INTERVAL = 8   -- frames between bearing recomputes

function HUD:updateSectorInfo (shipPos)
  local app = self.gameView and self.gameView.ltheory
  local system = app and app.system
  if not (system and shipPos) then
    self.sectorInfo = nil
    return
  end

  -- The sector state is computed ONCE per frame, by the app, and shared with
  -- the map -- so the panel and the map can never disagree about which
  -- region you are in. (The HUD computes its own copy only if the app has
  -- not provided one, which keeps the HUD usable on its own.)
  local st = app.sectorState
  if not st then
    st = Sector.state(app.seed or Seed.get(), shipPos.x, shipPos.y, shipPos.z)
  end

  local region = st.region
  if not region then
    self.sectorInfo = nil
    return
  end

  -- The boundary bearing, recomputed on an interval.
  self.bearingTick = (self.bearingTick or 0) + 1
  if not self.bearingDir or self.bearingTick >= BEARING_INTERVAL then
    self.bearingTick = 0
    -- The direction and the distance to the nearest boundary come from the
    -- same call: the boundary is an Apollonius surface, so both fall out of
    -- one closed-form computation (see Game/Region.lua).
    self.bearingDir  = st.boundaryDir
    self.bearingDist = st.boundaryDist
    -- Whether the position is still inside the sector. Past the edge the
    -- marker points BACK, because there is nothing out there yet.
    self.bearingInside = st.boundaryInside
  end

  local boundaryDist = self.bearingDist

  local info = self.sectorInfo or {}
  info.sectorLabel  = st.sectorName
  info.regionLabel  = region.name

  -- The region's CHARACTER, and the transition into the next one (13f).
  --
  -- The archetype name on its own is the DOMINANT region's, which is a lie
  -- exactly where it matters: halfway between a "Solar Graveyard" and a
  -- "Silent Deep" the field is a blend of the two, and the player should be
  -- able to SEE that they are in between rather than being told they are
  -- in one place or the other.
  --
  -- So the second archetype is named too, once the blend has actually
  -- reached it -- the field is continuous, so the two names fade into each
  -- other rather than switching.
  local archLabel = ''
  if region.archetype then
    archLabel = region.archetype.name
    local field = st.regions and Sector.Region.field(st.regions,
                                                    shipPos.x, shipPos.y, shipPos.z)
    if field and field.weights then
      local second, secondW = nil, 0
      for _, e in ipairs(field.weights) do
        if e.region ~= region and e.region.archetype and e.w > secondW then
          second, secondW = e.region.archetype, e.w
        end
      end
      -- Only when the character actually CHANGES. Two neighbouring regions
      -- can share an archetype (the field does not care), and naming the
      -- same one twice would read as a bug.
      if second and secondW > 0.2 and second.name ~= archLabel then
        archLabel = archLabel .. ' -> ' .. second.name
      end
    end
  end
  info.archetypeLabel = archLabel
  info.bearingDir   = self.bearingDir
  info.bearingDist  = boundaryDist
  -- The map shows the region the PLAYER is in, so the two always agree.
  info.mapRegion    = region

  -- The bearing readout: how far the nearest boundary is. Always shown when
  -- there IS a boundary -- the arrow points at it, so the number belongs
  -- beside it. The earlier version hid it beyond 12 km, which meant the
  -- line was usually absent exactly when the player was looking for it.
  if boundaryDist then
    if self.bearingInside == false then
      -- Past the sector edge. There is NOTHING out there yet -- no jumpgates
      -- exist -- so the useful thing to say is that you are out of the
      -- sector, and the arrow points back in (the bearing direction is
      -- flipped to face the boundary once you are past it).
      info.bearingLabel = 'outside the sector'
    else
      info.bearingLabel = string.format('%.0f km to boundary', boundaryDist / 1000)
    end
  else
    info.bearingLabel = ''
  end

  -- The nearest gate and where it leads.
  --
  -- This is the "how do I get out of here" line. The panel carries it
  -- ALWAYS, so the player never has to open the map and hunt for a gate,
  -- and never has to guess where a gate leads -- which is the thing the
  -- map could not tell them on its own.
  local ng = st.nearestGate
  if ng and ng.name then
    local what = (ng.kind == 'region') and 'gate to' or 'jumpgate to'
    info.gateLabel = string.format('Nearest %s %s  %.0f km',
                                   what, ng.name, ng.dist / 1000)
  else
    info.gateLabel = ''
  end

  -- The nearest LANE. A lane is the intra-sector transport, and it is hard
  -- to find -- so the panel says where the nearest one is.
  local nl = st.nearestLane
  if nl and nl.name then
    info.laneLabel = string.format('Nearest lane to %s  %.0f km',
                                   nl.name, nl.dist / 1000)
  else
    info.laneLabel = ''
  end

  self.sectorInfo = info
end

--[[---------------------------------------------------------------------------
  The HUD is a Container, so its children (the icon button, and the sector
  panel) need the standard layout and update hooks. The HUD draws its HUD
  elements straight into the UI pass, so it overrides onDraw -- which means it
  has to drive the children's update and layout ITSELF, or they never poll
  their content and never get positioned.
----------------------------------------------------------------------------]]
function HUD:onUpdateChildren (state)
  Container.onUpdateChildren(self, state)
end

function HUD:onLayoutSizeChildren ()
  Container.onLayoutSizeChildren(self)
end

function HUD:onLayoutPosChildren ()
  Container.onLayoutPosChildren(self)
end

function HUD:onDraw (focus, active)
  Profiler.Begin('HUD.DrawTargets') self:drawTargets   (self.enabled) Profiler.End()
  Profiler.Begin('HUD.DrawLock')    self:drawLock      (self.enabled) Profiler.End()
  Profiler.Begin('HUD.DrawReticle') self:drawReticle   (self.enabled) Profiler.End()
  Profiler.Begin('HUD.DrawCargo') self:drawCargoPanel (self.enabled) Profiler.End()
  Profiler.Begin('HUD.DrawRadar') self:drawRadar (self.enabled) Profiler.End()
  Profiler.Begin('HUD.DrawSpectrum') self:drawScannerSpectrum (self.enabled) Profiler.End()
  Profiler.Begin('HUD.DrawInteraction') self:drawInteractionPrompt (self.enabled) Profiler.End()
  Profiler.Begin('HUD.DrawPrompt')  self:drawDockPrompt(self.enabled) Profiler.End()
  Profiler.Begin('HUD.AtmoWarn')    self:drawAtmosphereWarning(self.enabled) Profiler.End()
  Profiler.Begin('HUD.DrawSector')  self:drawSectorPanel(self.enabled) Profiler.End()
  Profiler.Begin('HUD.DrawRegion')  self:drawRegionBearing(self.enabled) Profiler.End()
  -- The HUD's own widgets (the icon button, and the sector panel added as a
  -- child) are drawn LAST, on top of the world-space overlay. The HUD draws
  -- its HUD elements straight into the UI pass, so the children have to be
  -- drawn explicitly -- Container:onDraw is what does that, and overriding
  -- onDraw without calling it leaves every child invisible.
  Container.onDraw(self, focus, active)
end

--[[---------------------------------------------------------------------------
  drawSectorPanel -- the upper-left readout of where you are.

  Phase A of the region work: name the place you are in. Without it a region
  is a NUMBER in a field, and crossing one changes nothing you can see or
  read.

  The panel itself is a UI.SectorPanel widget (see script/UI/SectorPanel.lua)
  added as a child of the HUD, so it lays itself out and picks up the theme.
  This function only keeps its content up to date.
----------------------------------------------------------------------------]]
function HUD:drawSectorPanel (a)
  local panel = self.sectorPanel
  if not panel then return end
  panel.alpha = a
end

--[[---------------------------------------------------------------------------
  drawRegionBearing -- an arrow toward the nearest region boundary.

  Phase B of the region work, and the answer to "which way do I fly?".

  The idiom is the one the sun marker already established (GameView:drawSunMarker):
  project the direction, and when it falls outside the view rect, CLAMP it to
  the edge so it reads as a bearing rather than disappearing. A marker that
  vanishes exactly when you need it is worse than no marker.

  This works at ANY distance, because the boundary is defined by the FIELD --
  a pure function of position -- and not by geometry. That matters: a region
  is far larger than the visible reach of the medium (the volumetric march
  stops at ~14k units; a region spans far more), so a marker that only
  worked for boundaries you could SEE would be useless most of the time.
----------------------------------------------------------------------------]]
function HUD:drawRegionBearing (a)
  local info = self.sectorInfo
  if not info or not info.bearingDir or a <= 0.01 then return end

  local camera = self.gameView.camera
  local w, h = camera.sx, camera.sy
  if not (w and h and w > 1 and h > 1) then return end

  -- The bearing direction is a WORLD direction. Project it far away so it
  -- lands at the right screen position.
  local dir = info.bearingDir
  local far = camera.pos + Vec3f(dir.x, dir.y, dir.z):normalize():muls(1e5)
  local ndc = camera:worldToNDC(far)
  if not (ndc and ndc.z and ndc.z > 0) then return end
  local s = camera:ndcToScreen(ndc)
  local cx, cy = tonumber(s and s.x), tonumber(s and s.y)
  if not (cx and cy and cx == cx and cy == cy) then return end

  -- Rim clamp, exactly as the sun marker does it: clamp each axis by the
  -- scale that puts it on the edge, and take the SMALLER, so the marker
  -- exits through the nearest edge and keeps its bearing.
  local inset = 40
  local mx, my = w * 0.5, h * 0.5
  local dx, dy = cx - mx, cy - my
  local halfW, halfH = mx - inset, my - inset
  local scaleW = dx ~= 0 and (halfW / math.abs(dx)) or 1e30
  local scaleH = dy ~= 0 and (halfH / math.abs(dy)) or 1e30
  local edge = math.min(scaleW, scaleH)
  local offScreen = edge < 1.0
  if offScreen then
    cx, cy = mx + dx * edge, my + dy * edge
  end

  -- The arrow points the way you would fly to reach the boundary.
  local ang = math.atan2(dy, dx)
  local r = offScreen and 16 or 12
  local alpha = a * (offScreen and 0.85 or 0.6)

  -- A small chevron, drawn in the UI pass (screen space), so it reads as an
  -- instrument rather than as part of the world.
  local nx, ny = -math.sin(ang), math.cos(ang)
  local px, py = math.cos(ang), math.sin(ang)
  UI.DrawEx.PushAlpha(alpha)
  for i = -1, 1 do
    local o = i * 5
    UI.DrawEx.Line(cx + px * r + nx * o, cy + py * r + ny * o,
                   cx + px * (r * 0.45), cy + py * (r * 0.45),
                   Color(0.55, 0.75, 0.95, 1))
  end
  UI.DrawEx.PopAlpha()
end

function HUD:onDrawIcon (iconButton, focus, active)
  local borderColor = iconButton == active
                      and Config.ui.color.controlActive
                      or iconButton == focus
                         and Config.ui.color.controlFocused
                         or Config.ui.color.control
  local contentColor = self:isEnabled()
                       and Config.ui.color.controlFocused
                       or Config.ui.color.control

  local x, y, sx, sy = iconButton:getRectGlobal()
  UI.DrawEx.RectOutline(x, y, sx, sy, borderColor)

  local cx = x + sx/2
  local w1y, w1sx, w1sy = 10, 10, 8
  local w2y, w2sx, w2sy =  0,  5, 4
  local ty, by = y + 8, y + sy - 12
  UI.DrawEx.Line(cx,     ty,       cx,        by,              contentColor)
  UI.DrawEx.Line(cx + 2, ty + w1y, cx + w1sx, ty + w1y + w1sy, contentColor)
  UI.DrawEx.Line(cx - 2, ty + w1y, cx - w1sx, ty + w1y + w1sy, contentColor)
  UI.DrawEx.Line(cx + 2, by,       cx + w2sx, by + w2y + w2sy, contentColor)
  UI.DrawEx.Line(cx - 2, by,       cx - w2sx, by + w2y + w2sy, contentColor)
end

function HUD.Create (gameView, player)
  local self = setmetatable({
    gameView        = gameView,
    player          = player,
    icon            = UI.Icon(),

    target          = nil,
    targets         = TrackingList(player, Targeting.IsTargetable),

    -- TODO Probably want a reusable prompt thing
    dockPromptAlpha = 0,
    dockable        = nil,
    dockables       = TrackingList(player, Entity.hasDockable),
    aimX            = 0,
    aimY            = 0,
    impacts         = 0,
    radarScale      = 1,
    radarExpanded   = false,
    radarButtons    = {},
    radarContacts   = {},
    notice          = nil,
    noticeTime      = 0,

    children  = List(),
  }, HUD)

  -- The sector/region readout, in the upper left. It is a UI widget (not raw
  -- draw calls) so it lays itself out and picks up the theme colours; see
  -- script/UI/SectorPanel.lua.
  self.sectorPanel = UI.SectorPanel()
  -- The panel reads the info through a FUNCTION, not a field: the panel's
  -- labels poll their text during the panel's own update, and the HUD's update
  -- (which computes the info) can land either side of that in the UI tree's
  -- update and draw passes. A function is read when the text is generated, so
  -- the ordering cannot leave the panel a frame stale -- and the very first
  -- frame cannot leave it empty.
  self.sectorPanel.infoFn = function () return self.sectorInfo end
  -- `add`, not `addImmediate`: `add` queues the child with the canvas, and
  -- the canvas flushes that queue (Canvas:DeferredAddRemove) at the top of
  -- every update -- so the panel joins the tree on the next frame. Adding it
  -- directly would bypass the canvas's widget bookkeeping.
  self:add(self.sectorPanel)

  self.icon:setOnDraw(function (ib, focus, active)
    self:onDrawIcon(ib, focus, active)
  end)
  self.targets:update()
  self.dockables:update()
  return self
end

return HUD
