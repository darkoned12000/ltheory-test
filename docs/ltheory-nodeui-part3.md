# Limit Theory Reboot: Node UI Part 3 — Ship View and Interaction View

**Status:** Phases 0–4 implemented on `nodeui3`; Phase 5 is the remaining proposal.
**Date:** 2026-12-10.
**Builds on:** `docs/ltheory-node-ui.md` (the node UI thesis) and
`docs/ltheory-nodeui-part2.md` (the demo, the live F10 map, the provider
contract, and the Holo renderer).
**Scope:** two new NodeGraph views that reuse the existing widget, renderer,
layout, info panel and command-router stack:

1. **Ship View** — the player's own ship, systems, cargo, character and
   holdings.
2. **Interaction View** — a transactional surface for whatever the player has
   targeted (ships, stations, factories, asteroids, wormholes, planets, gates).

The goal is a *family of views over one instrument*, not three separate UIs.

---

## 1. Thesis

The node UI is already a provider-driven graph widget, not a map widget. The
F10 map is one *profile* of it. The same machinery should be able to answer:

- "What is inside my ship, and how is it wired?"
- "What can I do to that thing, and what will it cost me?"

Both questions are graphs: nodes are things, edges are containment,
attachment, flow or consequence, and drilling is "show me inside this".
The map already proves the hard parts (camera, drill stack, layout cache,
separation, labels, field layer, previews, actions). Part 3 is therefore
mostly **provider and profile work**, plus a stricter transaction contract.

---

## 2. What exists today (verified inventory)

### 2.1 UI layer

| File | Role | Reuse for Part 3 |
|---|---|---|
| `script/UI/NodeGraph.lua` | Controller: seeding, camera, filters, selection, drill stack, edges, input | Keep; add view profile + provider-defined categories |
| `script/UI/GraphProvider.lua` | Provider seam (`classify`, `children`, `links`, `drillable`, optional `layout`) | Extend with `categories`, `palette`, `summary`, `field`, `revision` |
| `script/UI/HoloView.lua` | Live sector adapter to the Holo renderer | Generalize: sector-specific hooks become a profile |
| `script/UI/HoloLayout.lua` | Camera math, five layouts, robust spatial scale, separation | Reuse as-is; add a grid packing helper if needed |
| `script/UI/HoloRenderer.lua` | Batched Holo drawing, previews, field, priority labels | Reuse; add glyphs per category |
| `script/UI/HoloField.lua` | Batched minor-entity field + LOD | Reuse for cargo stacks / debris / asteroid dots |
| `script/UI/HoloInfoPanel.lua` | Selected-node card: title, stats, description, actions, preview | Reuse; extend preview kinds (item glyph, icon) |
| `script/UI/HoloPreview.lua` | CPU-projected mesh wireframe | Reuse for ship modules and hull |
| `script/Game/HoloCommands.lua` | App-level action router (Goto/Target/Scan/Mine/Dock/Travel/Trade/Factory/Hail) | Generalize into the Interaction command router |
| `script/UI/NodeGraphInspector.lua` | Raw widget/entity inspector | Keep as a debug tool |
| `script/UI/` widgets (`Window`, `ScrollView`, `Grid`, `Slider`, `TextInput`, …) | Retained-mode UI toolkit | Use for dense side tables inside a node view |

The renderer already supports `spatial`, `radial`, `cardinal`, `rectilinear`
and `spiral` layouts, a cached/eased layout, a priority label placer, a plain
dot field, mesh previews, hub/parent breadcrumbs and per-node info/actions.

### 2.2 Game data and mutation APIs

| Domain | Existing code | Notes |
|---|---|---|
| Player entity | `script/Game/Entities/Player.lua` | `organization`, `organizationStanding`, inventory, dispositions, assets, actions, `getControlling()`, `getPrimaryShip()` |
| Player relations | `Player:getOrganizationStanding/set/mod`, `Components/Dispositions.lua` | Organisation standing is the closest thing to race relations; dispositions are per-entity |
| Controlling ship | `script/Game/Entities/Ship.lua` | actions, capacitor, health, shield, inventory, sockets, target, scan/mine helpers |
| Ship modules | `Components/Sockets.lua`, `Game/ShipEquipment.lua` | socket `{ type, pos, child, typeIndex, moduleId }`; equipment Mk I–III with `ThrustFactors`, `WeaponDps`, `TierOf`, `Apply`, `Ensure` |
| Cargo | `Components/Inventory.lua`, `Game/Cargo.lua` | `addItem`, `removeItem`, `getInventory`, capacity/free mass, `Cargo.Lines` |
| Wallet | `Components/Credits.lua`, `Game/ProgressionWallet.lua` | Credits component or Credit item; unified `Balance`, `Pay`, `Receive`, `MoveBalance` |
| Status | `Components/Health.lua`, `Shield.lua`, `Capacitor.lua` | health/shield/capacitor getters and normalized values |
| Market | `Components/Market.lua` | `isOpen`, `quotes`, `buy`, `sell`, `depth`, `priceFor` |
| Factory | `Components/Factory.lua` | `getFactory().prods`, `prod.type.iterInputs(prod.type)`, `prod.type.iterOutputs(prod.type)`, `isBlocked`, `getUptime` |
| Docking / services | `Game/DockService.lua`, `Game/GUI/DockScreen.lua` | repair, refit, purchase ship, market tabs, ship services |
| Asteroids | `Entities/Asteroid.lua`, `Knowledge.lua`, `ScannerDB.lua` | yield, deposit fingerprint, durable scan knowledge |
| Wormholes | `Entities/Wormhole.lua` | `getPartnerSector`, `getPartnerName`, `getPartnerPos`, `warp`, `transfer`, dock/hasActions |
| Comms | `Game/Communication.lua` | message registry, `send`, `sendToOrganization`, `drain`; no conversation UI yet |
| NPC progression | `Game/NpcProgression.lua` | NPC ship/equipment economics, not player skills |
| Actions | `script/Game/Actions/` | `MoveTo`, `DockAt`, `TravelTo`, `Scan`, `MineAt`, `Repair`, `Refit`, `PurchaseShip`, `Undock`, `Stop`, … |
| Save data | `Game/SaveGame.lua` | player ship snapshot, credits, cargo, knowledge, scanner DB, NPC organisation standings |

### 2.3 Gaps (explicit extension points)

The following were searched for and are **not implemented in this checkout**.
The plan must define contracts for them rather than pretend they exist:

- **Player skills / perks.** No skill system; only NPC ship progression.
- **Missions / contracts / objectives.** No mission data model or journal.
- **Player-owned bases.** `Entity.assets` is a generic owned-object list;
  there is no base-building or base registry.
- **Crafting.** Factories produce, but there is no player crafting interface.
- **Conversations.** `Communication` carries messages; there is no dialogue UI.
- **Ship refitting UI beyond the dock screen.** `Refit`/`PurchaseShip` actions
  exist; the node UI can surface them.

Part 3 treats those as *slots* in the Ship View with a documented provider
contract, so they can appear when the gameplay systems land without redesigning
the view.

---

## 3. Shared architecture: one widget, many view profiles

### 3.1 View profile

A **view profile** is the small descriptor that turns the generic
`NodeGraph` + `HoloView` machinery into a concrete screen.

```lua
ViewProfile = {
  id             = 'ship',              -- 'map' | 'ship' | 'interaction'
  title          = 'Ship',
  root           = function(app) return app.player end,
  provider       = ShipProvider,        -- GraphProvider-style table
  adapter        = 'logical',           -- 'sector' | 'logical'
  categories     = { 'systems', 'cargo', 'character', 'relations', 'missions', 'assets' },
  palette        = { systems = CYAN, cargo = GREEN, character = GOLD, ... },
  filters        = { { id='systems', label='Systems', key=F1 }, ... },
  input          = 'node',              -- shared node input map
  hints          = '[Click] Inspect  [RMB drag] Tilt  [Tab] Layout',
  field          = nil,                 -- optional minor layer
  onAction       = function(app, action, node) ... end,
}
```

`NodeGraph` keeps owning camera, focus, stack and filters. The profile owns
*what the graph means*. The map profile is today's behaviour wrapped in this
descriptor; no visual change.

### 3.2 Provider contract v3

Part 2's contract (`classify`, `children`, `links`, `drillable`, `layout`)
stays valid. Add optional methods:

```lua
P.categories(ctx) -> { { id, label, color, shape, filterKey }, ... }
P.palette(ctx)    -> { [cat] = color }, { [cat] = 'ring'|'diamond'|'planet'|'dot' }
P.summary(node)   -> { title, subtitle, description, stats, preview, status }
P.actions(node)   -> { action, ... }         -- may be a function of live state
P.field(ctx, budget) -> { points, clusters } -- optional minor layer
P.revision(ctx)   -> number                  -- cheap change counter for caches
P.extent(ctx)     -> number                 -- layout extent override
P.origin(ctx)     -> Vec3-like              -- spatial origin override
```

Rules:

- Providers are **read-only**. They may cache, but they must not mutate game
  state. Mutations belong to the command router (§5.5).
- Every node has a stable `id`. Live entities use entity ids; virtual nodes use
  namespaced strings (`ship:player`, `cargo:iron`, `market:station:42:buy`).
- Records are plain Lua tables; unknown FFI values are opaque and read-only.
- A provider must tolerate deleted entities: check `deleted`/`isDestroyed` and
  return no node rather than erroring.

### 3.3 Instance strategy

Use a **separate `NodeGraph` instance per view screen** (`mapGraph`,
`shipGraph`, `interactionGraph`) rather than one widget whose provider mutates.

Reasons:

- camera, drill stack, filters, selection and layout cache are per-instance and
  must not leak between the sector map and a ship panel;
- each view can have its own input map and hints;
- only one is enabled at a time, so the cost is a few tables plus the shared
  renderer code, not duplicate draws;
- the existing map keeps working untouched while a new view is built.

Shared stateless code (`HoloLayout`, `HoloField`, `HoloPreview`,
`HoloRenderer` drawing helpers) stays shared.

### 3.4 Generalizing `HoloView`

`HoloView` currently performs generic work (major/minor split, layout caching,
easing, field projection, labels) and sector-specific work (`regionState`,
`galaxyLevel`, asteroid collection, hub label). Split it into:

- `HoloView` core: project/layout/ease/cache; accepts `extent`, `origin`,
  `include`, `decorate`, `fieldSource` from the profile.
- `MapProfile`: today's logic (sector origin, region extent, asteroid dots).
- `ShipProfile`: ship-local origin, hull extent, no asteroid field, socket and
  cargo decoration.
- `InteractionProfile`: target origin, target extent, no field unless the
  target has one.

If a view is purely logical (cargo grid, relations), it can use the existing
`layout` path directly with `layoutX/layoutY/layoutZ` and skip spatial mapping
entirely.

### 3.5 Identity, revisions and caching

- `revision(ctx)` should change when the visible structure changes (items,
  modules, equipment, missions), not on every frame. Layout caches key on
  `(profile, context, revision, viewport)`.
- Continuous values (health, shield, charge, distance, ship positions) are
  *stat getters* in the info panel, not layout inputs.
- This mirrors the map's current split: places define the layout; ships are a
  separate continuous layer.

---

## 4. View 1: Ship View

### 4.1 Goals

- One screen where the player can look over their ship without opening five
  dock tabs.
- Readable at a glance: hull, power, thrust, weapons, cargo, credits, standing.
- Drillable: overview → system → module → equipment tier → stats.
- Useful while flying and while docked; actions are gated by context and range.
- Extensible: skills, missions, relations and bases appear as new contexts
  without changing the widget.
- A compact, translucent instrument (72% of the screen by default), not a
  full-screen takeover: the world remains visible around and through it. **The
  world is not paused** while the view is open; player thrust, turrets and HUD
  actions are blocked so browsing is safe, but NPC ships and the simulation
  keep running. While a view owns input the HUD actively releases thrust and
  turret fire (rather than merely skipping the read) and latches the fire
  trigger until it is released, so the click that selects a node or closes
  the view can never become a shot.
- The camera is fitted once when a level is entered; selecting a node only
  selects it (and opens its info), so a dragged, tilted or panned view is never
  snapped back to centre under the player.

### 4.2 Context tree

```
Ship (root)
├── Systems
│   ├── Hull
│   ├── Reactor / Capacitor
│   ├── Thrusters
│   ├── Shield
│   ├── Weapons
│   ├── Sensors / Scanner
│   └── Cargo Hold
├── Cargo
│   ├── Item stack
│   └── Item detail
├── Character
│   ├── Credits
│   ├── Skills            (future)
│   └── Progression       (future)
├── Relations
│   ├── Organisation
│   └── Known factions / dispositions
├── Missions              (future)
│   ├── Active
│   └── Completed
└── Assets
    ├── Fleet ships
    ├── Stations / bases  (future bases)
    └── Known locations
```

Back from the root closes the view (same stack semantics as the map).

### 4.3 Node taxonomy

| Cat | Examples | Shape | Major | Drill | Source |
|---|---|---|---|---|---|
| `hull` | Player ship | planet/ring | yes | ship → systems | `player:getControlling()` |
| `system` | Reactor, Shield, Capacitor | ring | yes | yes | components |
| `module` | Turret Mk II, Thruster Mk I | diamond | yes | optional | sockets + `ShipEquipment` |
| `socket` | Empty hardpoint | small ring | no | no | `getSockets()` |
| `cargo` | 42 × Iron | dot/stack | yes | item detail | `Cargo.Lines` |
| `item` | Iron, Energy Cell | dot | no | no | `Inventory` |
| `stat` | Health, Shield, Charge, DPS, Top speed | ring | yes | no | component getters |
| `credit` | 12,400 cr | ring | yes | ledger | `ProgressionWallet` |
| `org` | Player organisation, faction | ring | yes | standing | `Player` |
| `skill` | (future) | ring | yes | detail | `player.skills` if present |
| `mission` | (future) | diamond | yes | detail | `player.missions` if present |
| `asset` | Fleet ship, station, base | ring | yes | location | `Player:iterAssets()` |

Colors come from the profile palette, not hard-coded map colors. Shape is a
renderer hint (`ring`, `diamond`, `planet`, `dot`), so the same node type reads
the same way in every view.

### 4.4 Layout policy by context

| Context | Layout | Why |
|---|---|---|
| Ship root | `radial` or `cardinal` | few top-level domains; clear hub |
| Systems | `spatial` over socket positions | the actual hull schematic: hardpoints where they are |
| Cargo | `rectilinear` grid | stacks are a list, not a place |
| Character / Relations | `radial` | categories around a self hub |
| Missions | `cardinal` / columns | status groups |
| Assets | `spatial` with sector bearings | where the holdings are |

The map's robust scale + separation applies unchanged. For ship systems the
extent is the ship's own radius (from `getRadius`/`getScale`), so the hull fills
the view.

### 4.5 Previews

- Hull and modules: `HoloPreview` mesh wireframe from the real entity.
- Cargo: item glyph (color + short label) until items have icons. Extend the
  `HoloInfoPanel` preview rendering with a `kind = 'item'` preview that draws
  a deterministic crate/gem glyph from the item name.
- Character/relations: no mesh; use the existing schematic with a kind and a
  stat block.
- Future bases: station mesh if the asset has one.

### 4.6 Info card

Reuse `HoloInfoPanel` with provider-supplied `info`:

```lua
info = {
  title = 'Pulse Turret Mk II',
  subtitle = 'Weapon / Hardpoint 2',
  description = '...',
  preview = { kind = 'mesh', entity = turret },
  stats = {
    { label = 'Damage', value = '60' },
    { label = 'Range',  value = '1200 u' },
    { label = 'Rate',   getValue = function () return ... end },
    { label = 'Tier',   value = 'II' },
  },
}
```

Live stats use `getValue` so the card updates without rebuilding the node.
Health/shield/charge use the same normalized getters as the HUD.

### 4.7 Filters

The current map filter is hard-coded (`ships/rocks/places/routes`). Generalize
to a per-profile list:

```lua
filters = {
  { id = 'systems',   label = 'Systems',   key = F1, default = true },
  { id = 'cargo',     label = 'Cargo',     key = F2, default = true },
  { id = 'character', label = 'Character', key = F3, default = true },
  { id = 'relations', label = 'Relations', key = F4, default = true },
}
```

`isHidden(node)` consults `node.cat` through the profile's category map. The map
profile reproduces today's four filters exactly.

### 4.8 Actions

Phase 1 is read-only: `Inspect`, `Focus`, `Set Course`, `Open Market`,
`Open Dock Screen`. Later, with explicit setters:

| Action | Backing API | Gate |
|---|---|---|
| Repair | `Actions/Repair.lua`, `DockService` | docked, credits |
| Refit / upgrade | `Actions/Refit.lua`, `ShipEquipment.Apply` | docked, yard, credits |
| Equip / unequip | `plug` / future `unplug` (currently `assert(false,'NYI')`) | docked |
| Use / consume | item semantics (future) | |
| Jettison | `removeItem` + space drop (future) | confirmation |
| Transfer to station | `addItem`/`removeItem` | docked |
| Set course to asset | `HoloCommands goto` | target valid |
| Track mission | future mission API | |

All actions go through the router; the panel only shows `enabled` and
`reason` as *advisory* hints.

### 4.9 `ShipProvider` sketch

```lua
function ShipProvider.children(ctx, isRoot)
  if ctx == player then
    return { systems, cargo, character, relations, missions, assets }
  elseif ctx.kind == 'systems' then
    return hullAndSystems(player:getControlling())
  elseif ctx == player:getControlling() then
    return modulesAndStats(ctx)
  elseif ctx.kind == 'cargo' then
    return cargoStacks(player:getControlling())
  ...
  end
end
```

Entity-backed nodes carry `entity`; virtual nodes carry `contextId` and
`info/actions` so the same drill machinery works for both (as the galaxy level
already does).

### 4.10 Live updates

- `revision(ctx)` for structure (modules/items/equipment).
- stat getters for continuous values.
- `NodeGraph` already re-seeds every frame; the provider must be cheap:
  pre-sort cargo lines, cache socket lists, and only rebuild on revision change.
- Deleted ships/items must disappear without a crash.

### 4.11 Future-data contracts

```lua
-- player.skills (when it exists)
{ id='gunnery', name='Gunnery', level=3, xp=120, xpNext=300, mods={ damage=0.12 } }

-- player.missions
{ id='m1', title='...', state='active', steps={...}, rewards={...}, giver=entity }

-- player.bases
{ id='b1', name='...', sector=..., pos=..., entity=station, modules={...}, storage={...} }
```

The Ship View reads these if present and hides the context otherwise. No
placeholder lies like "0 credits" for a system that does not exist.

---

## 5. View 2: Interaction View

### 5.1 Goals

One transactional grammar for every targetable thing:

- see what it is, what it has, what it is doing;
- see what you can do, what it costs, and whether it is legal right now;
- execute it safely, with confirmation for irreversible changes;
- never let the UI mutate state directly.

This view is the natural home for Target Info's data (health, shield,
disposition, distance, surface gap) plus the map's action menu.

### 5.2 Entry points

- HUD target lock → `Interact`.
- Map node → `Interact` / double-click into a target.
- Docking with a station.
- A ship/station context in the Ship View ("interact with this asset").
- Future comms/hail.

Each entry sets the interaction root and opens the same view.

### 5.3 Object capability matrix

| Target | Children / drill | Links | Existing actions | Notes |
|---|---|---|---|---|
| Ship (NPC/player) | modules, cargo, faction, mission | fleets, org, docking | Target, Goto, Hail (NYI), Dock (if dockable) | authority: owner/faction |
| Station | market, factory, services, ships docked | routes, ownership | Goto, Dock, Trade, Factory | needs dock for market |
| Factory | inputs, outputs, production lines | storage, market | Goto, Manage, Inspect | production is automatic today |
| Asteroid | composition, deposit, knowledge | field region | Goto, Scan, Mine | scan knowledge is durable |
| Wormhole | destination, partner gate, route | sector graph | Goto, Align, Jump | `TravelTo` handles jump approach |
| Planet | moons, region, surface POIs | region, moons | Goto, Scan, Orbit | moons are children in the entity tree |
| Sector / region | places, gates | warp lanes | Open, Route | map-level context |
| Item / cargo | attributes, compatible slots | container | Use, Equip, Drop | no item actions yet |

The provider decides which capabilities exist; the router verifies them against
the live API.

### 5.4 Node model

The interaction root is the target. Its children are *capability groups*:

```
Target (root)
├── Identity      (name, class, owner, disposition)
├── Status        (health, shield, charge, distance)
├── Systems       (drill into modules for ships)
├── Trade         (market quotes; station/factory)
├── Services      (repair, refit, missions)
├── Social        (hail, relations, bribe; future)
└── Navigation    (route, ETA, jump)
```

Each capability group is a context; its children are concrete action nodes
(`buy:Iron`, `repair:hull`, `jump:partner`). That keeps the graph shallow and
lets filters hide whole capabilities.

### 5.5 Action descriptor and transaction pipeline

Extend the current `HoloCommands` action shape:

```lua
{
  id = 'buy:Iron',
  label = 'Buy Iron',
  group = 'trade',
  kind = 'economy',           -- navigate|combat|economy|social|physical|system
  cost = function () return market:priceFor(item) end,
  enabled = true,             -- advisory only
  reason = 'Dock to trade.',   -- advisory only
  dangerous = false,
  confirm = false,            -- or function () return ... end
  item = item, count = 1,
  submenu = { ... },
}
```

Pipeline in the app:

```
UI intent
  -> Router:validate(action, node)   -- target exists, range, authority, cost, state
  -> optional Confirmation           -- dangerous/irreversible or above threshold
  -> Router:execute(action, node)    -- calls the real game API
  -> receipt { ok, message, changed } -> toast + panel refresh + revision bump
```

Rules:

- Draw code never calls a mutator. `enabled/reason` are cached hints; the router
  re-checks everything.
- Range and authority live in one place (`Targeting.SurfaceGap`,
  `TargetValidity.Usable`, ownership/faction checks), not in each provider.
- Mutations use the owning APIs: `Market:buy/sell`, inventory
  `addItem/removeItem`, `ShipEquipment.Apply`, `ProgressionWallet.Pay/Receive`,
  action pushes for movement. Never raw FFI writes or `setPos` teleports.
- Every transaction returns an authoritative receipt; the UI refreshes from the
  game state, not from optimistic guesses.
- Destructive actions (jettison, scuttle, abandon, attack) require a two-step
  confirm, and the confirm node names the exact target and quantity.
- Failed actions keep the panel open and show the reason.

### 5.6 Existing action mapping

`script/Game/HoloCommands.lua` already routes:

| ID | Real call |
|---|---|
| `goto` | `MoveTo(target, range)` |
| `target` | `ship:setTarget(target)` |
| `scan` | `ship:scanTarget` or `Actions/Scan` |
| `mine` | `ship:mineTarget` or `MineAt + Stop` |
| `dock` | `DockAt(target)` |
| `travel` | `TravelTo(gate)` |
| `trade`, `buy:*`, `sell:*` | market screen or `Market:buy/sell` |
| `view_inputs/outputs` | `Factory` production types |
| `hail` | explicitly unavailable |

Part 3 renames/generalizes this to `InteractionCommands`, keeps the IDs for
compatibility, and adds:

- `repair`, `refit`, `upgrade` (dock services);
- `transfer:*`, `jettison:*` (cargo);
- `jump:*` (wormhole approach);
- `mission:*` (future);
- `hail` / `comm:*` (when comms UI exists).

### 5.6.1 Range and validity display

The info panel already shows Distance and Surface gap. Add a per-action badge:
`IN RANGE` / `OUT OF RANGE (1200 u)` / `DOCK REQUIRED` / `NO AUTHORITY` /
`INSUFFICIENT CREDITS`. The router owns the final answer; the badge is a mirror.

### 5.7 Layout

- Root: target at the hub, capability groups in a ring.
- Capability context: radial or rectilinear list.
- Trade: market depth as a two-sided vertical graph (bids below, asks above) or
  a grid; prices from `Market:quotes`.
- Factory: production flow, inputs left, outputs right, storage around.
- Ship systems: spatial over the hull (same as Ship View).
- Navigation: route arc plus destination node.

`Tab` cycles layouts as it does today; the profile may pin a default per
context.

### 5.8 `InteractionProvider` sketch

```lua
function InteractionProvider.children(ctx, isRoot)
  if ctx == target then
    return { identity, status, systems, trade, services, social, navigation }
  elseif ctx.kind == 'trade' then
    return marketNodes(ctx.target)      -- buy/sell quote nodes
  elseif ctx.kind == 'services' then
    return serviceNodes(ctx.target)     -- repair, refit, missions
  elseif ctx.kind == 'systems' then
    return moduleNodes(ctx.target)
  ...
  end
end

function InteractionProvider.links(ctx, nodes)
  -- containment, market bid/ask, production, docking, power/heat
end
```

## 6. Shared interaction grammar

| Input | Map | Ship | Interaction |
|---|---|---|---|
| LMB click | select node / drag | select / drag | select / drag |
| LMB double | drill | drill | drill / execute default |
| RMB click | Back | Back | Back / cancel |
| RMB drag | tilt/yaw | tilt/yaw | tilt/yaw |
| MMB drag | pan | pan | pan |
| Wheel | zoom | zoom | zoom |
| Arrows | pan | pan | pan |
| Tab | cycle layout | cycle layout | cycle layout |
| F1–F4 | map filters | view filters | capability filters |
| Enter | drill | drill | default action |
| Esc | close / back | close / back | close / back |

Gamepad: A drill/activate, B back, left stick focus, right stick tilt, triggers
zoom. The demo already has a gamepad selection model in `HoloGraph.lua` to
port.

Accessibility: category is encoded by shape + label, not color alone; 0° tilt
and reduced motion are supported; minimum hit radius stays 12 px.

## 7. Rendering, LOD and performance budgets

- **Node budget per context:** ≤ 120 major nodes at overview, ≤ 400 when
  zoomed. Beyond that, aggregate into category clusters (like region nodes on
  the map) rather than drawing everything.
- **Field budget:** cargo stacks and minor debris use `HoloField` plain mode,
  1k / 2k / 4k by zoom.
- **Labels:** priority by profile (player > selected > actionable > major >
  minor), max 48, measured text widths, below/above/right/left with ship-only
  vertical slots.
- **Per-frame target:** provider seeding + layout lookup < 0.5 ms for a 200
  node ship view; provider calls return a fresh list each time (no shared
  scratch table, so a nested call cannot clobber an outer iteration) and the
  hot loop is bounded by the node budget.
- **Caching:** layout per `(profile, context, revision, viewport)`; previews
  per entity+mesh; text widths per text+size.
- **Draw batching:** reuse the existing widget batches; per-node shader starts
  only for active/hover accents.

## 8. Testing and validation plan

Pure Lua validators, mirroring the existing Holo suite:

| New validator | Contracts |
|---|---|
| `validate_view_profile.lua` | profile selection, filter mapping, palette, stable ids |
| `validate_ship_provider.lua` | systems/cargo/character records; deleted entities pruned; no mutation |
| `validate_interaction_provider.lua` | capability matrix per target type; actions gated by range/dock/authority |
| `validate_interaction_commands.lua` | router validates and mutates through real APIs; receipts; confirmations |
| `validate_node_budget.lua` | aggregation under 1k/10k synthetic children; label caps |

Integration smoke tests (headless, same pattern as `PHX_HOLOTEST` /
`PHX_HOLOLIVE`):

- `PHX_SHIPVIEW_TEST=1`: open Ship View, verify systems/cargo counts against
  the live ship, select a module, verify the info card and preview, verify a
  read-only action, close.
- `PHX_INTERACT_TEST=1`: target a station, open Interaction, verify market and
  services nodes, execute a harmless action (e.g. open market), verify a
  blocked action's reason, cancel a confirmation.

Invariants enforced in tests:

- providers never mutate entities;
- every router action either succeeds with a receipt or fails with a reason;
- inventory free mass is consistent after every transaction
  (`refreshInventory`);
- no raw cdata writes from UI/provider code;
- deleting a node's entity mid-view does not crash.

## 9. Phased implementation plan

### Phase 0 — profile refactor (enabling)

Deliver: `ViewProfile` descriptor, provider categories/palette, generalized
filters, `HoloView` hooks, separate instances for map and new views.
Acceptance: the F10 map looks and behaves exactly as today; all existing Holo
and NodeGraph validators pass.

**Implemented on `nodeui3`:** `script/UI/ViewProfile.lua` (profile descriptor,
map + logical profiles, category/palette helpers), the NodeGraph filter schema
and provider category/palette hooks, `HoloView` profile hooks, and the map
instance created through its profile. `tools/validate_view_profile.lua` covers
the contracts; all Holo and NodeGraph validators plus the live F10 integration
test pass. The Ship and Interaction graph instances are created together with
their providers in Phases 1 and 3.

### Phase 1 — Ship View, read-only systems

Deliver: `ShipProvider` with Systems and Status contexts; spatial layout over
sockets; module info cards and mesh previews; filter for systems.
Acceptance: module count, tiers, DPS and thrust match `ShipEquipment`; no
mutations; under the node budget.

**Implemented on `nodeui3`:** `script/UI/ShipProvider.lua` (virtual ship root,
Systems, Status and Inventory contexts, hull/module/empty-hardpoint nodes at
their real socket positions, cargo grouped by commodity type, live status
stats), `UI.ViewProfile.Ship()`, the `I`-toggled second NodeGraph instance
(mutually exclusive with F10), a compact translucent presentation, damage
coloring that rolls hull/shield/module health into the Status node,
authoritative provider info in `HoloInfoPanel`, and
`tools/validate_ship_provider.lua` plus the headless `PHX_SHIPVIEW_TEST`
integration. Module counts, equipment tiers, DPS and thrust are read from the
live ship and `ShipEquipment`; the view is strictly read-only.

### Phase 2 — Ship View, cargo and character

Deliver: cargo stacks, capacity, item detail; credits; organisation standing;
dispositions summary; assets list.
Acceptance: cargo totals match `Cargo.Summary`; removing/adding cargo updates
the view; relations read real `Player` fields.

**Implemented on `nodeui3`:** the Ship root now carries Systems, Status,
Inventory, Character, Relations and Assets. Cargo stacks drill into a per-item
detail sheet (count, unit/total mass, energy density, anchor price and stack
value, classification); Character reads the unified wallet
(`ProgressionWallet.Balance/Destination`) for the balance, holder and storage
kind; Relations lists every organisation standing on the `Player` with a
signed value and attitude colour plus a dispositions summary that drills into
the per-contact list; Assets enumerates `Player:iterAssets()` with type, live
status, distance and relative bearing. All contexts read live data, so cargo,
standing and disposition changes appear on the next frame. `tools/validate_ship_provider.lua`
(39 checks) covers the contracts, including `Cargo.Summary` parity and live
cargo mutation, and the Ship View integration drills every new context.

### Phase 3 — Interaction View, read-only + existing actions

Deliver: `InteractionProvider`, target root with identity/status/systems/trade/
services/navigation; move `HoloCommands` behind `InteractionCommands`; keep
Goto/Target/Scan/Mine/Dock/Travel/Trade/Factory.
Acceptance: every existing map action still works from both entry points; range
and validity reasons match the router.

**Implemented on `nodeui3`:** `script/UI/InteractionProvider.lua` roots on the
current target (a locked target, a map node chosen with Interact, or the docked
station) and exposes Identity, Status, Systems, Trade, Services, Social and
Navigation groups according to what the target actually has. Action nodes carry
badges from `InteractionCommands:validate`, the same function `execute` runs
first, so the UI cannot promise what the router will refuse. `HoloCommands` is
now an alias of `InteractionCommands` (all historical IDs kept, plus
`interact`); the map gained an Interact action and `O` toggles the view, with all
node views mutually exclusive. Back at the root closes the view. Covered by
`tools/validate_interaction_provider.lua`, extended command-router checks, and
the headless `PHX_INTERACT_TEST` integration (station capabilities, trade
drill-down, live refusal reason).

### Phase 4 — Transactions

Deliver: confirmations, repair/refit/upgrade, cargo transfer/jettison, detailed
buy/sell quantities, receipts and panel refresh.
Acceptance: wallet and inventory invariants hold; every destructive action is
confirmed; a failed action changes nothing.

**Implemented on `nodeui3`:** `InteractionCommands:needsConfirm` decides what
must be shown twice (destructive actions always, spends at or above
`Config.game.confirmCost`, default 1000), and `UI.NodeActions` attaches a
Confirm/Cancel submenu that names the action, target and quantity. The router
checks the rule again before running, so the submenu is a promise it keeps.
Dock services are real actions now: Repair pushes `Actions.Repair`, and Refit
pushes `Actions.Refit` for the next turret/thruster tier, both gated on being
docked, the shipyard, and credits. Trade item contexts offer 1/10/half/all buy
and sell lots priced from the live book; cargo stacks offer transfer to a docked
station (rolled back if the station hold is full) and confirmed jettison (a
recoverable space drop is still future work). `Commands.receipt` records the
authoritative result, the info panel shows it and re-reads the selected node via
`InfoPanel:refreshSubject`, and every failure path leaves wallet, hold and
action stack untouched. Covered by `tools/validate_transactions.lua` (15
invariant checks), the extended Interaction provider and command validators, and
the interaction integration's quantity drill-down.

### Phase 5 — Future data and polish

Deliver: skills/missions/bases contexts when their systems exist; item icons;
gamepad; audio/HDR Holo layer if desired.
Acceptance: absent systems hide their context; present systems populate it
without view changes.

## 10. File-by-file impact

| File | Change |
|---|---|
| `script/UI/NodeGraph.lua` | view profile support; generalized filter schema; input map per profile |
| `script/UI/HoloView.lua` | split generic adapter from `MapProfile`; hooks for origin/extent/include/field |
| `script/UI/GraphProvider.lua` | keep map provider; add provider v3 helpers and category tables |
| `script/UI/HoloRenderer.lua` | shape/glyph dispatch from provider palette; keep label placer |
| `script/UI/HoloInfoPanel.lua` | item/icon preview kinds; action badges |
| `script/UI/HoloPreview.lua` | keep mesh preview; add item-glyph fallback |
| `script/UI/HoloLayout.lua` | optional grid packing helper for large logical contexts |
| `script/Game/HoloCommands.lua` | generalize/rename to interaction router; keep IDs |
| `script/App/LTheory.lua` | create and toggle the new view instances; key bindings; input blocking |
| `script/Game/SaveGame.lua` | future: persist player skills/missions/base registry (not in Phase 1) |
| `docs/ltheory-nodeui-part3.md` | this plan |
| **New** `script/UI/ShipProvider.lua` | ship view data provider |
| **New** `script/UI/InteractionProvider.lua` | target interaction data provider |
| **New** `script/UI/ViewProfile.lua` | profile registry/helpers (or keep in NodeGraph) |
| **New** `tools/validate_*.lua` | contracts (see §8) |

## 11. Risks and open questions

1. **Key bindings.** Ship View needs a key that does not collide with flight,
   map, dock screen or debug panels. Candidates: `I` (inventory), `F9`, or a
   ship-systems tab inside the dock screen. Decide before Phase 1.
2. **In-flight vs docked.** Some actions (refit, transfer) require docking.
   Should the view open in both contexts with disabled reasons, or only at the
   dock? Recommendation: open anywhere, gate actions.
3. **Player entity vs controlling ship.** Cargo/credits can live on the ship,
   the player owner, or both (`ProgressionWallet` resolves this). The provider
   must use the wallet resolver, not assume one.
   `Player:addInventory(0)` is deliberately empty; the ship holds the hold.
4. **Inventory scale.** A large cargo hold can be hundreds of stacks. Use the
   field or a grid with aggregation; do not make every unit a node.
5. **Item previews.** Items have no meshes. Decide between a glyph system,
   generated icons, or reusing existing item icon assets.
6. **Authority.** Which actions are legal in friendly/hostile space, and who
   owns the check? The router must, not the provider.
7. **Multi-ship ownership.** `Player:iterAssets()` can own many ships. Is Ship
   View about the controlling ship only, or a fleet overview? Recommendation:
   controlling ship first, fleet as an Assets context.
8. **Persistence of view state.** Remember the last context/filter per view, or
   always open at the root? Recommendation: root, like F10 opens the sector.
9. **Ship view while the map is open.** Only one view should own input at a
   time. Enforce a single active screen in the app.
10. **Future systems.** Skills/missions/bases have no canonical data model yet;
    the contracts in §4.11 are proposals, not existing APIs.

## 12. Polish and next-wave roadmap (2026-12-11 review)

A full pass over the NodeUI stack (`NodeGraph`, `HoloView`, `HoloRenderer`,
`HoloLayout`, `HoloField`, `HoloPreview`, `HoloInfoPanel`, the providers and
profiles, the UI shaders and the validators) found these opportunities. They
are grouped into three waves so each can land and be reviewed on its own.

### 12.1 Defects and rough edges found

| Issue | Where | Effect |
|---|---|---|
| Live hover is never wired | `holoHoveredId` is read by `HoloView` but assigned nowhere | Hover beams, hover labels and the modifier tooltip never fire outside the demo |
| Backtick drills twice | Two identical `Input.GetPressed(Backtick)` blocks in `NodeGraph:onInput` | One press pops two contexts (or closes a view after popping one) |
| Info card is cramped | `HoloInfoPanel`: 2 stats, 4 actions, 3 description lines, fixed 320×430 | Rich providers already have more data than the card can show |
| Shared scratch table | `ShipProvider` / `InteractionProvider` return the same `_units` table per call | A nested provider call invalidates an outer iteration (hit during the Phase 4 integration) |
| Holo lacks classic's aids | Edge-hover readout, breadcrumb, symbol key, region markers and off-screen indicators exist only in `drawClassic` | The new views are richer but functionally poorer than the old map |
| No gamepad in live Holo | Only the demo `HoloGraph` has `gamepadSelection` | The plan already calls for porting it |
| `NodeGraph.lua` is a monolith | ~1900 lines mixing camera, input, seeding, classic draw and test hooks | Most visual work has to touch one large file |
| Fixed-pixel chrome | `fontScale` scales text but panel sizes, stat rows and grid rings do not | Small screens clip; a huge sector has an invisible grid |
| Unbounded label cache | `textWidths` in `HoloRenderer` never prunes | Slow growth over long sessions |
| Mirrored shader enums | `WidgetShader_Ring = 3`, `FieldPoint = 4` duplicated from C++ | Silent breakage if the enum moves |

**Wave 1 status (landed):** live hover is wired, Backtick pops one level,
the info card lays itself out around its content (two-column stats, six
actions, overflow reported), providers no longer share a scratch table, the
grid scales with the constellation, major nodes get off-screen chevrons that
are also hit-testable, and Holo edges have a hover readout. The label-width
cache is capped.

**Follow-up (landed):** bodyless targets no longer reach rigid-body accessors
(`Targeting.SurfaceGap` / `Targeting.Radius`, and the HUD target loops skip
objects without a readable position), and a drill that seeds nothing -- or
only its own context ring -- steps back out with a "Nothing to explore there"
message instead of showing a blank level. The live Holo integration now
selects every seeded node and asserts a real station preview, so both the
crash and the missing-vector-image regressions are covered.

**Still open from this table:** clickable breadcrumb, region markers in Holo,
gamepad, the `NodeGraph` split, UI scale and the mirrored shader constants.

### 12.2 Wave 1 — quick wins (low risk, high payoff)

1. **Wire hover.** Set `holoHoveredId` from `holoView:nodeAt` on the mouse each
   frame. This alone activates the hot edge beams, hover label priority and the
   existing modifier tooltip.
2. **Remove the duplicate Backtick handler.**
3. **Let the info card breathe.** Dynamic layout: description wraps to the
   available space, stats render in two columns for as many rows as fit, more
   actions are shown, overflow is reported instead of silently dropped.
4. **Scale the grid** from the layout extent instead of fixed 160/320/480.
5. **Off-screen chevrons.** Clamp major nodes that are outside the view to the
   frame edge with a direction marker, as the classic map already does for
   hit-testing.
6. **Fit/zoom easing** and a zoom percentage readout.
7. **Legend from the profile** (`profile.categories` shape/colour chips).
8. **Per-view accent colour**, so Ship, Interaction and Map read as siblings
   with distinct identities.

**Wave 1 landed:** all eight items above are implemented on `nodeui3` --
hover is wired, Backtick pops once, the info card lays itself out from its
content, the grid follows the constellation, off-screen chevrons are drawn and
hit-testable, Holo level entry eases into the fit (cancelled by camera input),
and the renderer draws a category legend plus the profile's accent colour.

### 12.3 Wave 2 — the "wow" features

**Map (F10)**

- Economy, ownership, danger or faction overlays as toggleable filters.
- Multi-leg route planning across sectors with per-leg ETA.
- Discovery state from the scanner DB (dim unexplored sectors and places).
- Region boundaries in Holo (classic draws them today).
- Minimap inset while zoomed, and `/` search that highlights matching nodes.

**Ship View (I)**

- Power/heat/mass budgets: reactor output vs draw, over-budget modules tinted.
- Damage arcs around the hull, not only the aggregate status colour.
- Group hardpoints by socket type as sub-contexts.
- Cargo capacity bar and current-station price comparison on item cards.
- Item glyph previews (see §12.5).
- Assets: "Set course to asset" through the existing `goto` router.
- Equipment comparison: current tier vs next, with the stat deltas.

**Interaction View (O)**

- A real market ladder: asks above, bids below, size bars, spread, your
  position highlighted.
- Production flow diagram for factories with live rates.
- Repair/refit quotes showing before → after inside the confirm node.
- Receipt strip / recent transaction history (the router already records
  receipts).

**Across all views**

- Animated context transitions (port the demo's `enterContext`: children
  emanate from the clicked node and scale in).
- Clickable breadcrumb instead of the informational text path.
- Saved view state per profile, with an explicit reset to root.
- Command palette, hover cards for every node, and UI sounds/haptics.
- Themes and a UI-scale setting.

### 12.4 Wave 3 — platform and architecture

- **Split `NodeGraph`** into camera, input, seeding, classic renderer and test
  hooks.
- **Provider contract + testkit**: a shared `tools/provider_testkit.lua` and a
  documented interface so a new view does not rebuild the same stubs.
- **Snapshot provider output** instead of sharing `_units` across calls.
- **Standardise the call convention** (providers are dot-called tables,
  contexts colon-called objects) and enforce it in a validator.
- **Context-id registry** rather than ad-hoc `ship:` / `interact:` strings.
- **Spatial hash for `HoloLayout.separate`** (currently O(n²) per iteration).
- **Cache market quotes per frame**, cap the label cache, and add an
  allocation-budget test for the hot seeding loop.
- **Golden screenshot tests** using the captures the integration tests
  already produce.
- **Accessibility**: UI scale, reduced motion, and gamepad parity from the
  demo.

### 12.5 Item previews and other "not done yet" systems

Items have no meshes. The cheapest good-looking option is a deterministic
glyph: hash the item name into a small crate/gem outline, tint it by commodity
kind, and draw it through the existing `HoloInfoPanel` schematic path as
`preview = { kind = 'item', item = item }`. The same slot can later show icons
or generated art without touching the providers.

Skills, missions, bases, crafting and conversations have no data models in this
checkout. The Ship and Interaction providers already hide absent contexts; when
those systems land they should arrive as new contexts and info cards, not as
new widgets (§4.11).

### 12.6 Suggested order

1. Wave 1 in one pass (hover, Backtick, info card, grid, off-screen markers).
2. Drill transition + depth/parallax + legend/accent (the visual identity pass).
3. Market ladder, production flow and item glyphs (the "useful" pass).
4. Platform work (split `NodeGraph`, provider testkit, gamepad, UI scale).

## Appendix A — Provider record examples

```lua
-- module node
{ id = 'module:turret:2', entity = turret, cat = 'module', major = true,
  label = 'Pulse Turret Mk II',
  x = 12, y = -40, layoutX = 12, layoutY = -40,
  drillable = false,
  info = { title = '...', preview = { kind = 'mesh', entity = turret }, stats = {...} },
  actions = { { id = 'inspect', label = 'Inspect' } } }

-- cargo stack
{ id = 'cargo:Iron', cat = 'cargo', major = true,
  label = 'Iron x42', item = iron, count = 42,
  info = { title = 'Iron', subtitle = 'Raw mineral', stats = {...} },
  actions = { { id = 'jettison:Iron', label = 'Jettison 42', dangerous = true } } }

-- market quote
{ id = 'trade:Iron:buy', cat = 'trade', major = true,
  label = 'Buy Iron', item = iron, count = 1,
  info = { title = 'Buy Iron', stats = { { label = 'Price', value = '6 cr' } } },
  actions = { { id = 'buy:Iron', label = 'Buy 1', kind = 'economy' } } }
```

## Appendix B — Action ownership

| Layer | Responsibility |
|---|---|
| Provider | Describe capability, static cost/range hints, submenu structure |
| Info panel | Show enabled/reason, dispatch intent, display receipt |
| Router (`InteractionCommands`) | Validate against live state, confirm, execute, return receipt |
| Game API | Mutate the world (market, inventory, equipment, actions, wallet) |
| NodeGraph | Selection, focus, drill, filters, camera; never mutate the world |

## Appendix C — Glossary

- **Profile:** the descriptor that binds a NodeGraph instance to a provider,
  categories, filters, palette and input hints.
- **Provider:** read-only data source producing node records and links.
- **Context:** the thing currently drilled into (sector, ship, market, item).
- **Capability group:** a context on an interaction root (Trade, Services,
  Systems, …).
- **Transaction:** an action that mutates state, validated and executed by the
  router with a receipt.
- **Receipt:** `{ ok, message, changed }` returned by the router and shown to the
  player.
- **Field:** the batched minor layer (asteroid dots, cargo stacks, debris).
- **Revision:** a cheap number that changes when a context's structure changes,
  used to invalidate layout/preview caches.
