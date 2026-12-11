-- NodeActions -- shared action descriptor + confirmation rules for the node
-- providers. The command router stays the authority: this only asks it for the
-- badge, and attaches the two-step confirm submenu when the router says the
-- action commits something worth confirming.
--
-- Pure Lua (no UI/engine calls), so providers and validators can share it.

local NodeActions = {}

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
NodeActions.money = money

-- 1 / 10 / half / all, de-duplicated and capped at `maximum`.
function NodeActions.quantities (maximum)
  maximum = math.floor(tonumber(maximum) or 0)
  if maximum <= 0 then return {} end
  local list, seen = {}, {}
  local candidates = { 1, 10, math.floor(maximum / 2), maximum }
  for i = 1, #candidates do
    local n = candidates[i]
    if n > 0 and n <= maximum and not seen[n] then
      seen[n] = true
      list[#list + 1] = n
    end
  end
  table.sort(list)
  return list
end

-- Build one action table for a node.
--   commands: InteractionCommands (may be nil in a bare provider test)
--   target:   the object the action acts on (exposed to the router as
--             interactionTarget)
--   spec:     id, label, item, count, cost, dangerous, moduleType, equipment,
--             range, confirmLabel, unavailable
function NodeActions.make (commands, target, spec)
  local action = {
    id = spec.id, label = spec.label,
    item = spec.item, count = spec.count,
    cost = spec.cost, dangerous = spec.dangerous,
    moduleType = spec.moduleType, equipment = spec.equipment,
    range = spec.range, confirmLabel = spec.confirmLabel,
  }
  local ok, why
  if spec.unavailable then
    ok, why = false, spec.unavailable
  elseif commands and commands.validate then
    ok, why = commands:validate(action, { interactionTarget = target })
  else
    ok = true
  end
  action.enabled = ok
  action.reason = why

  if commands and commands.needsConfirm and commands:needsConfirm(action) then
    local confirm = {}
    for key, value in pairs(action) do confirm[key] = value end
    confirm.confirmed = true
    confirm.enabled = true
    confirm.reason = nil
    local cost = tonumber(action.cost)
    confirm.label = 'Confirm ' .. tostring(action.confirmLabel or action.label or action.id)
      .. (cost and cost > 0 and (' (' .. money(cost) .. ' cr)') or '')
    action.submenu = { title = 'Confirm Transaction', actions = { confirm } }
  end
  return action
end

return NodeActions
