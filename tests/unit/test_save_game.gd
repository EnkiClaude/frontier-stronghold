extends TestCase
## Save games (ADR-010): a running base survives save -> load with the same
## state, and keeps playing deterministically afterwards.

const TEST_PATH := "user://test_saves/save_test.json.zst"


## A busy base: mining line into a smelter, towers with ammo, walls, a
## building still under construction, an excavation and enemies on the map.
func _busy_sim() -> GameSim:
	var sim := SimHelpers.open_sim(160, 40, 7)
	sim.credits = 100000
	var ore := sim.reg.terrain_code(&"ore_iron")
	for dx in 2:
		for dy in 2:
			sim.grid.set_terrain(20 + dx, 4 + dy, ore)
	sim.place(&"mining_drill", Vector2i(20, 4), 0)
	for x in range(22, 25):
		sim.place(&"conveyor_belt", Vector2i(x, 4), 0)
	sim.place(&"inserter", Vector2i(25, 4), 0)
	sim.place(&"smelter", Vector2i(26, 4))
	sim.place(&"chain_gun", Vector2i(60, 18))
	sim.place(&"chain_gun", Vector2i(60, 22))
	for y in range(10, 30):
		sim.place(&"wall", Vector2i(70, y))
	SimHelpers.finish_construction(sim)
	sim.skip_preparation()
	SimHelpers.run(sim, 25.0)
	SimHelpers.spawn_at(sim, &"swarm", 90, 20)
	SimHelpers.spawn_at(sim, &"armoured", 95, 21)
	sim.place(&"storage", Vector2i(40, 30))  # Still constructing when saved.
	sim.excavate(Vector2i(30, 0))
	SimHelpers.run(sim, 0.5)
	return sim


func _strip(d: Dictionary) -> Dictionary:
	var c := d.duplicate(true)
	c.erase("saved_at")
	return c


func _reload(d: Dictionary) -> GameSim:
	# Through JSON, like a real file.
	var parsed: Dictionary = JSON.parse_string(JSON.stringify(d, "", false, true))
	return SaveGame.from_dict(parsed, DataRegistry.load_default())


func test_round_trip_keeps_state() -> void:
	var sim := _busy_sim()
	assert_true(sim.belts.item_count() > 0, "belt has items")
	assert_true(sim.enemies.count > 0, "enemies alive")
	var d := SaveGame.to_dict(sim, 7)
	var loaded := _reload(d)
	assert_true(loaded != null, "loads: %s" % ", ".join(SaveGame.warnings))
	assert_eq(SaveGame.warnings.size(), 0, ", ".join(SaveGame.warnings))
	assert_eq(loaded.credits, sim.credits)
	assert_eq(loaded.buildings.size(), sim.buildings.size())
	assert_eq(loaded.belts.item_count(), sim.belts.item_count())
	assert_eq(loaded.enemies.count, sim.enemies.count)
	assert_eq(loaded.tick_count, sim.tick_count)
	assert_eq(loaded.spawner.next_assault_at, sim.spawner.next_assault_at)
	assert_eq(loaded._pending.size(), sim._pending.size(), "construction in progress")
	assert_eq(loaded.excavations, sim.excavations)
	for s in sim.path.spawn_cells:
		assert_eq(loaded.path.dist[s], sim.path.dist[s], "same route")
	assert_eq(_strip(SaveGame.to_dict(loaded, 7)), _strip(d), "save -> load -> save is identical")


func test_loaded_game_plays_on_like_the_original() -> void:
	var sim := _busy_sim()
	var loaded := _reload(SaveGame.to_dict(sim, 7))
	SimHelpers.run(sim, 20.0)
	SimHelpers.run(loaded, 20.0)
	assert_eq(loaded.kills, sim.kills)
	assert_eq(loaded.credits, sim.credits)
	assert_eq(loaded.enemies.count, sim.enemies.count)
	assert_eq(_strip(SaveGame.to_dict(loaded, 7)), _strip(SaveGame.to_dict(sim, 7)), "deterministic after load")


func test_future_format_is_refused() -> void:
	var d := SaveGame.to_dict(SimHelpers.open_sim(), 1)
	d["format"] = SaveGame.FORMAT + 1
	assert_eq(SaveGame.from_dict(d, DataRegistry.load_default()), null)
	assert_eq(SaveGame.warnings.size(), 1)


func test_unknown_buildings_are_skipped() -> void:
	var sim := SimHelpers.open_sim()
	sim.credits = 100000
	sim.place(&"wall", Vector2i(20, 5))
	var d := SaveGame.to_dict(sim, 1)
	d["buildings"].append({"id": 99, "def": "laser_of_doom", "x": 5, "y": 5})
	var loaded := _reload(d)
	assert_true(loaded != null)
	assert_eq(loaded.buildings.size(), sim.buildings.size())
	assert_eq(SaveGame.warnings.size(), 1)


func test_file_write_and_read() -> void:
	var sim := _busy_sim()
	var d := SaveGame.to_dict(sim, 7, {"camera": [100.0, 200.0], "zoom": 0.5})
	assert_eq(SaveGame.write(d, TEST_PATH), OK)
	assert_true(SaveGame.exists(TEST_PATH))
	var back := SaveGame.read(TEST_PATH)
	assert_eq(_strip(back), _strip(JSON.parse_string(JSON.stringify(d, "", false, true))))
	assert_eq(int(back["view"]["zoom"] * 10), 5)
	SaveGame.delete(TEST_PATH)
	assert_false(SaveGame.exists(TEST_PATH))
	assert_eq(SaveGame.read(TEST_PATH), {})
