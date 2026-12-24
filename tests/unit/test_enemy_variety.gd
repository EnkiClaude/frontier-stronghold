extends TestCase
## New enemy types and difficulty levels (ADR-011).


func _sim(difficulty: StringName = &"normal") -> GameSim:
	var reg := DataRegistry.load_default()
	var g := WorldGrid.new(60, 24)
	var bedrock := reg.terrain_code(&"bedrock")
	for x in 60:
		g.terrain[g.idx(x, 0)] = bedrock
		g.terrain[g.idx(x, 23)] = bedrock
	return GameSim.new(reg, g, 1, difficulty)


func _index(sim: GameSim, uid: int) -> int:
	return sim.enemies.index_of(uid)


func test_new_enemy_types_load() -> void:
	var reg := DataRegistry.load_default()
	assert_eq(reg.errors.size(), 0, ", ".join(reg.errors))
	for id in [&"runner", &"mender", &"behemoth"]:
		assert_true(reg.enemies_by_id.has(id), "enemy %s" % id)
	assert_true(reg.enemies_by_id[&"behemoth"].boss)
	assert_true(reg.enemies_by_id[&"runner"].speed > reg.enemies_by_id[&"swarm"].speed * 1.5)


func test_mender_regenerates_after_delay() -> void:
	var sim := _sim()
	sim.core_hp = 1000
	var uid := SimHelpers.spawn_at(sim, &"mender", 40, 12)
	var i := _index(sim, uid)
	sim.enemies.hp[i] = sim.enemies.max_hp[i] * 0.5
	sim.enemies.since_hit[i] = 0.0
	SimHelpers.run(sim, 1.0)
	i = _index(sim, uid)
	assert_true(absf(sim.enemies.hp[i] - sim.enemies.max_hp[i] * 0.5) < 0.01, "no healing within the delay")
	SimHelpers.run(sim, 3.0)
	i = _index(sim, uid)
	assert_true(sim.enemies.hp[i] > sim.enemies.max_hp[i] * 0.6, "heals after 2 s without damage")


func test_burning_stops_regeneration() -> void:
	var sim := _sim()
	sim.core_hp = 1000
	var uid := SimHelpers.spawn_at(sim, &"mender", 40, 12)
	var i := _index(sim, uid)
	var half := sim.enemies.max_hp[i] * 0.5
	sim.enemies.hp[i] = half
	sim.enemies.since_hit[i] = 10.0
	sim.enemies.burn_dps[i] = 0.5
	sim.enemies.burn_t[i] = 5.0
	SimHelpers.run(sim, 3.0)
	i = _index(sim, uid)
	assert_true(sim.enemies.hp[i] < half, "burning mender keeps losing HP (%.1f)" % sim.enemies.hp[i])


func test_other_enemies_do_not_regenerate() -> void:
	var sim := _sim()
	sim.core_hp = 1000
	var uid := SimHelpers.spawn_at(sim, &"swarm", 40, 12)
	var i := _index(sim, uid)
	sim.enemies.hp[i] = 10.0
	SimHelpers.run(sim, 4.0)
	assert_eq(sim.enemies.hp[_index(sim, uid)], 10.0)


func _bosses(sim: GameSim) -> int:
	var boss := sim.spawner.boss_type()
	var n := 0
	for i in sim.enemies.count:
		if sim.enemies.type[i] == boss:
			n += 1
	return n


func test_boss_every_third_assault_never_random() -> void:
	var sim := _sim()
	sim.core_hp = 1000000
	sim.skip_preparation()
	var every := sim.reg.spawning.boss_every
	while sim.spawner.assault_number() < every - 1 or sim.spawner.is_assault_active():
		sim.tick()
	assert_eq(sim.spawner.bosses_spawned, 0, "no boss before assault %d" % every)
	assert_eq(_bosses(sim), 0)
	while sim.spawner.assault_number() < every:
		sim.tick()
	assert_eq(sim.spawner.bosses_spawned, 1)
	assert_true(_bosses(sim) >= 1, "the boss is on the map")
	# Random picks never choose the boss.
	var boss := sim.spawner.boss_type()
	for k in 2000:
		assert_true(sim.spawner.pick_type(10000.0) != boss)


func test_difficulty_multipliers() -> void:
	var easy := _sim(&"easy")
	var normal := _sim(&"normal")
	var hard := _sim(&"hard")
	assert_true(easy.credits > normal.credits and normal.credits > hard.credits,
		"start credits %d / %d / %d" % [easy.credits, normal.credits, hard.credits])
	assert_eq(normal.credits, normal.rules.start_credits)
	for sim: GameSim in [easy, normal, hard]:
		sim.core_hp = 1000000
		sim.skip_preparation()
		SimHelpers.run(sim, 3.0)
	assert_true(easy.enemies.count < normal.enemies.count and normal.enemies.count < hard.enemies.count,
		"first wave %d / %d / %d" % [easy.enemies.count, normal.enemies.count, hard.enemies.count])
	assert_true(easy.enemies.max_hp[0] < normal.enemies.max_hp[0] or easy.enemies.type[0] != normal.enemies.type[0])
	var t := normal.reg.enemies.find(normal.reg.enemies_by_id[&"swarm"])
	assert_true(absf(hard.difficulty.enemy_hp_mult * normal.reg.enemies[t].hp - normal.reg.enemies[t].hp * 1.35) < 0.01)


func test_unknown_difficulty_falls_back_to_normal() -> void:
	var sim := _sim(&"nightmare")
	assert_eq(sim.difficulty.id, &"normal")


func test_hard_kill_rewards_are_lower() -> void:
	var normal := _sim(&"normal")
	var hard := _sim(&"hard")
	for sim: GameSim in [normal, hard]:
		sim.core_hp = 1000
		var uid := SimHelpers.spawn_at(sim, &"armoured", 40, 12)
		sim.enemies.hp[_index(sim, uid)] = 0.0
		var before := sim.credits
		sim.tick()
		sim.set_meta("gain", sim.credits - before)
	assert_eq(normal.get_meta("gain"), normal.reg.enemies_by_id[&"armoured"].reward)
	assert_true(hard.get_meta("gain") < normal.get_meta("gain"))


func test_save_keeps_difficulty_and_bosses() -> void:
	var sim := _sim(&"hard")
	sim.spawner.bosses_spawned = 2
	var d: Dictionary = JSON.parse_string(JSON.stringify(SaveGame.to_dict(sim, 1)))
	var loaded := SaveGame.from_dict(d, DataRegistry.load_default())
	assert_eq(loaded.difficulty.id, &"hard")
	assert_eq(loaded.spawner.bosses_spawned, 2)
	assert_eq(loaded.spawner.count_mult, sim.difficulty.enemy_count_mult)
