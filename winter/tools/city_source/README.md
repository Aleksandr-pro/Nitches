# Imported map data

The map source files in this folder originate from the user-supplied
`forza-style-city-map-design.zip`. They generate landscape, roads, cities and
nature; the archive's car, HUD, controls, flying, scoring and game modes are not
used by the Godot game.

Run `npm ci && npm run export` here to regenerate `winter/assets/city/`.
Run `npx tsx export_road_mask.ts` after export to create `road_dirt.bin` without rewriting textures. It verifies the height grid matches before exporting the source road-weight threshold.

`heights.bin` is a 1281×1281 little-endian float32 grid; `map.json` contains
road geometry, city layouts and scenery transforms; the `.rgba` files contain
procedurally generated source textures. Run `python3
winter/tools/validate_city_data.py` after regenerating.

`winter/scripts/city_world.gd` loads those data and builds Godot visuals and
collision. `city_game.gd` connects the existing WRS-2 car, camera and controls.
The Godot representation uses simpler terrain, roofs, trees, water and facade
rendering than the original Three.js shader pipeline; mobile performance and
appearance still need checking on an actual device.
