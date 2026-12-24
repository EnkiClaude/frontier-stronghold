class_name SaveGame
extends RefCounted
## Versioned save/load of the whole simulation (ADR-010).
##
## [method to_dict] snapshots a [GameSim] into plain JSON-safe data;
## [method from_dict] builds a new GameSim from it. Everything is stored by id
## (buildings, items, enemy types), never by array index, so adding data
## entries keeps old saves loadable. Derived state (occupancy, path layers,
## belt lines, factory/power registrations) is rebuilt by re-running the
## normal activation code.

## Save format version. Bump it and add a migration in [method from_dict]
## when the layout changes.
const FORMAT := 1
const AUTOSAVE_PATH := "user://saves/autosave.json.zst"

## Building fields copied as-is (ints, floats, bools).
const _BUILDING_SCALARS := ["rotation", "timer", "invested", "placed_tick", "progress", "crafting",
	"output_cursor", "last_in_tick", "last_out_tick", "last_out_tile", "variant", "recipe_index",
	"fuel_left", "burning", "power_satisfaction", "ammo", "kills", "rounds_fired", "cooldown",
	"target_uid", "aim_angle"]
## Enemy arrays (EnemyStore fields) copied as-is.
const _ENEMY_FLOATS := ["x", "y", "prev_x", "prev_y", "off_x", "off_y", "hp", "max_hp",
	"slow", "slow_t", "burn_dps", "burn_t", "stun_t", "since_hit"]
const _ENEMY_INTS := ["uid", "cell", "next"]
const _SPAWNER_FIELDS := ["waves_start", "next_assault_at", "next_wave_at", "lull_until",
	"_wave_number", "_wave_remaining", "_wave_timer", "_assault_number", "_assault_remaining", "_assault_timer",
	"bosses_spawned"]

## Warnings from the last [method from_dict] (unknown ids that were skipped).
static var warnings: PackedStringArray = []


# --- Snapshot ----------------------------------------------------------------

static func to_dict(sim: GameSim, seed_value: int = 0, view: Dictionary = {}) -> Dictionary:
	var reg := sim.reg
	var g := sim.grid
	var bld: Array = []
	var ids: Array = sim.buildings.keys()
	ids.sort()
	for id: int in ids:
		var b: Building = sim.buildings[id]
		var e := {
			"id": b.id, "def": String(b.def.id), "x": b.origin.x, "y": b.origin.y, "state": int(b.state),
			"inv_in": _items_out(reg, b.inv_in), "inv_out": _items_out(reg, b.inv_out),
			"held": _item_id(reg, b.held), "materials": b.invested_materials.duplicate(),
		}
		for f in _BUILDING_SCALARS:
			e[f] = b.get(f)
		bld.append(e)
	sim.belts.ensure_built()
	var belt_items: Array = []
	for line in sim.belts.lines:
		var n := line.tiles.size()
		for k in line.items.size():
			var ti := clampi(int(line.pos[k]), 0, n - 1)
			belt_items.append([line.tiles[ti], snappedf(line.pos[k] - ti, 0.0001), _item_id(reg, line.items[k])])
	var e := sim.enemies
	var enemy := {"count": e.count, "next_uid": e._next_uid, "type": []}
	for i in e.count:
		enemy["type"].append(String(reg.enemies[e.type[i]].id))
	for f in _ENEMY_FLOATS + _ENEMY_INTS:
		enemy[f] = Array(e.get(f)).slice(0, e.count)
	var sp := {}
	for f in _SPAWNER_FIELDS:
		sp[f] = sim.spawner.get(f)
	sp["rng"] = str(sim.spawner.rng.get_state())
	var drones: Array = []
	for d in sim.supply.drones:
		drones.append({"tower": d.tower_id, "item": _item_id(reg, d.item), "count": d.count,
			"pos": [d.pos.x, d.pos.y], "target": [d.target.x, d.target.y]})
	var produced := {}
	for i in reg.items.size():
		if sim.factory.produced[i] > 0:
			produced[String(reg.items[i].id)] = sim.factory.produced[i]
	var excavations := {}
	for tile: int in sim.excavations:
		excavations[str(tile)] = sim.excavations[tile]
	return {
		"format": FORMAT,
		"game_version": str(ProjectSettings.get_setting("application/config/version", "dev")),
		"saved_at": int(Time.get_unix_time_from_system()),
		"seed": seed_value,
		"grid": {"width": g.width, "height": g.height, "nest_column": g.nest_column,
			"terrain": Marshalls.raw_to_base64(g.terrain)},
		"sim": {
			"tick_count": sim.tick_count, "time": sim.time, "credits": sim.credits, "core_hp": sim.core_hp,
			"game_over": sim.game_over, "kills": sim.kills, "rounds_fired": sim.rounds_fired, "leaked": sim.leaked,
			"credits_earned": sim.credits_earned, "infinite_ammo": sim.infinite_ammo,
			"next_building_id": sim._next_building_id, "difficulty": String(sim.difficulty.id),
			"rng": str(sim.rng.get_state()), "spawn_rng": str(sim._spawn_rng.get_state()),
			"excavations": excavations,
		},
		"buildings": bld,
		"belt_items": belt_items,
		"enemies": enemy,
		"spawner": sp,
		"supply": {"drones": drones, "timer": sim.supply._timer, "deliveries": sim.supply.deliveries},
		"factory": {"produced": produced, "recycled_total": sim.factory.recycled_total,
			"recycled_credits": sim.factory.recycled_credits},
		"view": view,
	}


# --- Restore -----------------------------------------------------------------

## Builds a GameSim from [param d]. Returns null (and sets [member warnings])
## if the save can't be used.
static func from_dict(d: Dictionary, reg: DataRegistry) -> GameSim:
	warnings = []
	var fmt := int(d.get("format", 0))
	if fmt < 1 or fmt > FORMAT:
		warnings.append("Save format %d is not supported by this version (%d)." % [fmt, FORMAT])
		return null
	var gd: Dictionary = d["grid"]
	var grid := WorldGrid.new(int(gd["width"]), int(gd["height"]))
	grid.nest_column = int(gd["nest_column"])
	var terrain := Marshalls.base64_to_raw(gd["terrain"])
	if terrain.size() != grid.size():
		warnings.append("Save terrain size mismatch.")
		return null
	grid.terrain = terrain
	var s: Dictionary = d["sim"]
	var sim := GameSim.new(reg, grid, int(d.get("seed", 0)), StringName(s.get("difficulty", "normal")))
	# Constructor state that the save replaces.
	sim.core.inv_out.clear()

	sim.tick_count = int(s["tick_count"])
	sim.time = float(s["time"])
	sim.credits = int(s["credits"])
	sim.core_hp = int(s["core_hp"])
	sim.game_over = bool(s["game_over"])
	sim.kills = int(s["kills"])
	sim.rounds_fired = int(s["rounds_fired"])
	sim.leaked = int(s["leaked"])
	sim.credits_earned = int(s["credits_earned"])
	sim.infinite_ammo = bool(s["infinite_ammo"])
	sim.rng.set_state(str(s["rng"]).to_int())
	sim._spawn_rng.set_state(str(s["spawn_rng"]).to_int())
	for key: String in s["excavations"]:
		sim.excavations[int(key)] = int(s["excavations"][key])

	# Buildings: the Core already exists (id 1); everything else is re-created
	# with its saved id and activated through the normal code path.
	for e: Dictionary in d["buildings"]:
		var def: BuildingDef = reg.buildings_by_id.get(StringName(e["def"]))
		if def == null:
			warnings.append("Unknown building '%s' skipped." % e["def"])
			continue
		var b: Building
		if def.id == &"core":
			b = sim.core
		else:
			b = Building.new()
			b.id = int(e["id"])
			b.def = def
			b.origin = Vector2i(int(e["x"]), int(e["y"]))
			b.rotation = int(e["rotation"])
			b.cells = Building.footprint_cells(grid, def, b.origin, b.rotation)
			if b.cells.has(-1):
				warnings.append("Building '%s' outside the map skipped." % e["def"])
				continue
			for c in b.cells:
				sim.occupancy[c] = b.id
			sim.buildings[b.id] = b
			if def.tower != null:
				sim._towers.append(b)
		for f in _BUILDING_SCALARS:
			if e.has(f):
				var v: Variant = e[f]
				var current: Variant = b.get(f)
				b.set(f, int(v) if current is int else (float(v) if current is float else bool(v)))
		b.state = int(e["state"]) as Building.State
		b.inv_in = _items_in(reg, e["inv_in"])
		b.inv_out = _items_in(reg, e["inv_out"])
		b.held = reg.item_index(StringName(e["held"])) if e["held"] != "" else -1
		b.invested_materials = {}
		for m: String in e["materials"]:
			b.invested_materials[m] = int(e["materials"][m])
		if b == sim.core:
			continue
		if b.is_active():
			if def.blocks_path:
				for c in b.cells:
					sim.path.set_blocked(c, true)
			sim._activate(b)
		else:
			if def.blocks_path:
				for c in b.cells:
					sim.path.set_reserved(c, true)
			sim._pending.append(b)
	sim._next_building_id = maxi(int(s["next_building_id"]), sim._next_building_id)

	# Belt items.
	sim.belts.ensure_built()
	for it: Array in d["belt_items"]:
		var tile := int(it[0])
		var item := reg.item_index(StringName(it[2]))
		if item < 0 or tile < 0 or tile >= grid.size() or sim.belts.line_at[tile] < 0:
			continue
		sim.belts._insert(sim.belts.lines[sim.belts.line_at[tile]], sim.belts.index_at[tile] + float(it[1]), item, true)

	# Enemies.
	var en: Dictionary = d["enemies"]
	var store := sim.enemies
	var keep := PackedInt32Array()
	var types := PackedInt32Array()
	for i in int(en["count"]):
		var def: EnemyDef = reg.enemies_by_id.get(StringName(en["type"][i]))
		if def == null:
			warnings.append("Unknown enemy '%s' skipped." % en["type"][i])
			continue
		keep.append(i)
		types.append(reg.enemies.find(def))
	store.count = keep.size()
	store.type = types
	for f in _ENEMY_FLOATS:
		var src: Array = en.get(f, [])  # Older saves lack newer fields.
		var arr := PackedFloat32Array()
		for i in keep:
			arr.append(float(src[i]) if i < src.size() else 0.0)
		store.set(f, arr)
	for f in _ENEMY_INTS:
		var src: Array = en[f]
		var arr := PackedInt32Array()
		for i in keep:
			arr.append(int(src[i]))
		store.set(f, arr)
	store._next_uid = int(en["next_uid"])

	# Waves.
	var sp: Dictionary = d["spawner"]
	for f in _SPAWNER_FIELDS:
		var current: Variant = sim.spawner.get(f)
		var v: Variant = sp.get(f, current)
		sim.spawner.set(f, int(v) if current is int else float(v))
	sim.spawner.rng.set_state(str(sp["rng"]).to_int())

	# Supply drones.
	var sup: Dictionary = d["supply"]
	for dd: Dictionary in sup["drones"]:
		var item := reg.item_index(StringName(dd["item"]))
		if item < 0:
			continue
		var drone := SupplySystem.Drone.new()
		drone.tower_id = int(dd["tower"])
		drone.item = item
		drone.count = int(dd["count"])
		drone.pos = Vector2(float(dd["pos"][0]), float(dd["pos"][1]))
		drone.target = Vector2(float(dd["target"][0]), float(dd["target"][1]))
		sim.supply.drones.append(drone)
		sim.supply._in_flight[drone.tower_id] = true
	sim.supply._timer = float(sup["timer"])
	sim.supply.deliveries = int(sup["deliveries"])

	# Factory statistics.
	var fac: Dictionary = d["factory"]
	for id: String in fac["produced"]:
		var item := reg.item_index(StringName(id))
		if item >= 0:
			sim.factory.produced[item] = int(fac["produced"][id])
	sim.factory.recycled_total = int(fac["recycled_total"])
	sim.factory.recycled_credits = int(fac["recycled_credits"])

	sim.path.rebuild_now()
	sim.spatial.rebuild(sim.enemies)
	sim.structures_version += 1
	for w in warnings:
		push_warning("Save: " + w)
	return sim


# --- Files -------------------------------------------------------------------

## Writes [param data] to [param path] (zstd-compressed JSON). Returns OK or an error.
static func write(data: Dictionary, path: String = AUTOSAVE_PATH) -> Error:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var tmp := path + ".tmp"
	var f := FileAccess.open_compressed(tmp, FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(JSON.stringify(data, "", false, true))
	f.close()
	# Replace atomically so a crash mid-write never destroys the previous save.
	return DirAccess.rename_absolute(tmp, path)


## Reads a save written by [method write]; returns {} if missing or unreadable.
static func read(path: String = AUTOSAVE_PATH) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var f := FileAccess.open_compressed(path, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		return {}
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	return parsed if parsed is Dictionary else {}


static func exists(path: String = AUTOSAVE_PATH) -> bool:
	return FileAccess.file_exists(path)


static func delete(path: String = AUTOSAVE_PATH) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)


# --- Helpers -----------------------------------------------------------------

static func _item_id(reg: DataRegistry, item: int) -> String:
	return String(reg.items[item].id) if item >= 0 and item < reg.items.size() else ""


## {item index: count} -> {item id: count}.
static func _items_out(reg: DataRegistry, inv: Dictionary) -> Dictionary:
	var out := {}
	for item: int in inv:
		if inv[item] > 0:
			out[_item_id(reg, item)] = inv[item]
	return out


static func _items_in(reg: DataRegistry, inv: Dictionary) -> Dictionary:
	var out := {}
	for id: String in inv:
		var item := reg.item_index(StringName(id))
		if item < 0:
			warnings.append("Unknown item '%s' dropped." % id)
			continue
		out[item] = int(inv[id])
	return out
