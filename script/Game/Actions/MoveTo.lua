local Action = require('Game.Action')
local TargetValidity = require('Game.Actions.TargetValidity')

local MoveTo = subclass(Action, function (self, target, range)
  assert(target)
  self.target = target
  self.range = range
  self.completed = false
  self.cancelled = false
end)

function MoveTo:clone ()
  return MoveTo(self.target, self.range)
end

function MoveTo:getName ()
  return format('MoveTo %s', self.target:getName())
end

function MoveTo:onStop (e)
  local controller = e.getThrustController and e:getThrustController()
  if controller then controller:clear() end
end

function MoveTo:onUpdateActive (e, dt)
  if not TargetValidity.Usable(self.target) then
    self.cancelled = true
    e:popAction()
    return
  end
  if e:getMinDistance(self.target) <= self.range then
    self.completed = true
    e:popAction()
    return
  end

  self:flyToward(e,
    self.target:getPos(),
    e:getForward(),
    e:getUp())
end

return MoveTo
