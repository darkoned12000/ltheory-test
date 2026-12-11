-- Compatibility alias: the Holo command router is now InteractionCommands
-- (it serves the map, the Ship View and the Interaction View). Keep the old
-- module name so existing map code and tests keep loading the same object.
return require('Game.InteractionCommands')
