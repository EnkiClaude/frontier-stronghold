extends Node2D
## Game entry point. Builds the world and wires simulation, views and input.
##
## The simulation ([GameSim]) is plain data advanced by [SimClock]. Every Node
## created here is a view or an input controller (ADR-001).

const WORLDGEN_CONFIG := "res://data/world/default_worldgen.tres"
const SPEEDS: Array[float] = [1.0, 2.0, 3.0]
## Game seconds between autosaves (ADR-010).
const AUTOSAVE_INTERVAL := 60.0

## Save data to start the next scene load from ({} = new game).
static var _pending_load: Dictionary = {}
## False until the first scene of this run; the Continue screen shows once.
static var _booted := false
## Difficulty for the next new game (start screen choice, ADR-011).
static var _pending_difficulty: StringName = &"normal"

## World seed; 0 picks a random seed each run.
@export var world_seed: int = 0

var registry: DataRegistry
var sim: GameSim
var clock: SimClock

var camera: CameraController
var terrain_view: TerrainRenderer
var building_view: BuildingRenderer
var enemy_view: EnemyRenderer
var effects_view: EffectsRenderer
var controller: BuildController
var hud: Hud
var debug_overlay: DebugOverlay

var seed_used: int
var _speed_index := 0
var _tick_usec_avg := 0.0
var _worldgen_ms := 0.0
## Game time of the next autosave; INF while saving is off (Continue screen, game over).
var _next_autosave := INF
var _last_save_unix := 0
## Browser page-hide listeners (web only); kept so they aren't freed.
var _web_callbacks: Array = []


## Game version from project settings (application/config/version).
static func version() -> String:
	return str(ProjectSettings.get_setting("application/config/version", "dev"))


func _ready() -> void:
	get_window().title = "Frontier Stronghold v%s" % version()
	if OS.get_cmdline_args().has("--no-art") or OS.get_cmdline_user_args().has("--no-art"):
		DataRegistry.art_enabled = false  # Fallback colours only (debugging, comparisons).
	registry = DataRegistry.load_default()
	for err in registry.errors:
		push_error("Data: " + err)

	var save := _pending_load
	_pending_load = {}
	var t0 := Time.get_ticks_usec()
	if not save.is_empty():
		sim = SaveGame.from_dict(save, registry)
		seed_used = int(save.get("seed", 0))
		_last_save_unix = int(save.get("saved_at", 0))
	if sim == null:
		save = {}
		seed_used = world_seed if world_seed != 0 else int(Time.get_unix_time_from_system()) % 1000000
		var cfg := load(WORLDGEN_CONFIG) as WorldGenConfig
		sim = GameSim.new(registry, WorldGenerator.generate(cfg, registry, seed_used), seed_used, _pending_difficulty)
	var grid := sim.grid
	_worldgen_ms = (Time.get_ticks_usec() - t0) / 1000.0
	clock = SimClock.new(registry.rules.tick_rate)
	clock.tick_count = sim.tick_count

	terrain_view = TerrainRenderer.new()
	terrain_view.name = "Terrain"
	add_child(terrain_view)
	terrain_view.setup(grid, registry)

	# Everything simulation-related is drawn in tile units under this node.
	var tile_space := Node2D.new()
	tile_space.name = "TileSpace"
	tile_space.scale = Vector2.ONE * WorldGrid.TILE_PX
	tile_space.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	add_child(tile_space)

	building_view = BuildingRenderer.new()
	building_view.sim = sim
	tile_space.add_child(building_view)

	var item_view := ItemRenderer.new()
	item_view.sim = sim
	tile_space.add_child(item_view)

	var route_view := RouteRenderer.new()
	tile_space.add_child(route_view)

	enemy_view = EnemyRenderer.new()
	enemy_view.sim = sim
	enemy_view.clock = clock
	tile_space.add_child(enemy_view)

	effects_view = EffectsRenderer.new()
	effects_view.sim = sim
	tile_space.add_child(effects_view)

	controller = BuildController.new()
	controller.sim = sim
	controller.building_view = building_view
	tile_space.add_child(controller)
	route_view.controller = controller

	var world_size := Vector2(grid.width, grid.height) * WorldGrid.TILE_PX
	camera = CameraController.new()
	camera.name = "Camera"
	camera.world_rect = Rect2(Vector2.ZERO, world_size)
	# Desktop: Core near the left of the view. Phones: Core in the centre.
	var offset := Vector2.ZERO if GameSettings.touch_ui() else Vector2(14, 0)
	camera.position = (sim.core.center() + offset) * WorldGrid.TILE_PX
	camera.zoom = Vector2(0.75, 0.75)
	add_child(camera)
	camera.make_current()
	camera.clamp_to_world()
	if not GameSettings.touch_ui():
		# Desktop: no empty space left of the map at the start.
		camera.position.x = maxf(camera.position.x, camera.view_half_size().x - camera.edge_margin)
	var view: Dictionary = save.get("view", {})
	if view.has("camera"):
		camera.zoom = Vector2.ONE * float(view.get("zoom", 0.75))
		camera.position = Vector2(float(view["camera"][0]), float(view["camera"][1]))
		camera.clamp_to_world()
	camera.middle_clicked.connect(controller.pipette)
	camera.multi_touch_started.connect(controller.abort_gesture)
	camera.one_finger_pan = func() -> bool: return controller.mode == BuildController.Mode.SELECT

	hud = Hud.new()
	add_child(hud)
	hud.setup(sim, clock, controller, camera)
	hud.new_game_requested.connect(func(difficulty_id: StringName) -> void:
		_pending_difficulty = difficulty_id
		if save.is_empty() and sim.tick_count == 0 and sim.difficulty.id == difficulty_id:
			hud.hide_start()  # The untouched world behind the start screen already fits.
		else:
			_restart({}))
	hud.save_requested.connect(func() -> void:
		var err := save_game()
		hud.show_message("Game saved" if err == OK else "Could not save (error %d)" % err))
	hud.load_requested.connect(func() -> void:
		var d := SaveGame.read()
		if d.is_empty():
			hud.show_message("No saved game found")
		else:
			_restart(d))
	hud.continue_requested.connect(func() -> void: _restart(SaveGame.read()))
	hud.quit_requested.connect(func() -> void: get_tree().quit())
	hud.pause_toggled.connect(func() -> void:
		clock.paused = not clock.paused
		_speed_changed())
	hud.speed_cycled.connect(func() -> void: _set_speed_index((_speed_index + 1) % SPEEDS.size()))
	hud.speed_selected.connect(func(i: int) -> void:
		clock.paused = false
		_set_speed_index(i))
	GameSettings.get_instance().changed.connect(_apply_settings.bind(route_view))
	_apply_settings(route_view)

	debug_overlay = DebugOverlay.new()
	debug_overlay.name = "DebugOverlay"
	debug_overlay.stats_provider = _debug_stats
	debug_overlay.visible = false
	add_child(debug_overlay)

	Events.world_generated.emit(grid.width, grid.height)

	if not save.is_empty():
		_set_speed_index(int(view.get("speed", 0)))
		hud.show_message("Welcome back - game loaded")
	elif not _booted:
		var d := SaveGame.read() if SaveGame.exists() else {}
		hud.show_start(_save_summary(d) if not d.is_empty() else "")
	_booted = true
	_listen_for_page_hide()
	if not hud.is_continue_open():
		_next_autosave = sim.time + AUTOSAVE_INTERVAL
	_update_save_info()


func _process(delta: float) -> void:
	if not sim.game_over:
		clock.advance(delta, _sim_tick)
		if sim.game_over:
			# A lost game can't be continued.
			_next_autosave = INF
			SaveGame.delete()
			_update_save_info()
	if is_inf(_next_autosave) and not hud.is_continue_open() and not sim.game_over:
		_next_autosave = sim.time + AUTOSAVE_INTERVAL  # Player chose "New game".
	if sim.time >= _next_autosave:
		save_game()


func _notification(what: int) -> void:
	# Leaving the app (closing, switching tabs on the web, backgrounding on phones).
	if what == NOTIFICATION_WM_CLOSE_REQUEST or what == NOTIFICATION_APPLICATION_FOCUS_OUT \
			or what == NOTIFICATION_APPLICATION_PAUSED or what == NOTIFICATION_WM_GO_BACK_REQUEST:
		if sim != null and not is_inf(_next_autosave):
			save_game()


## Web: phones may discard a hidden tab without any engine notification, so
## save when the page becomes hidden (tab switch, app switch, lock screen).
func _listen_for_page_hide() -> void:
	if not OS.has_feature("web"):
		return
	var on_hide := JavaScriptBridge.create_callback(func(_args: Array) -> void:
		var hidden: Variant = JavaScriptBridge.eval("document.visibilityState === 'hidden'", true)
		if hidden and sim != null and not is_inf(_next_autosave):
			save_game())
	_web_callbacks.append(on_hide)
	var document := JavaScriptBridge.get_interface("document")
	var window := JavaScriptBridge.get_interface("window")
	document.addEventListener("visibilitychange", on_hide)
	window.addEventListener("pagehide", on_hide)


func _exit_tree() -> void:
	if not _web_callbacks.is_empty():
		var document := JavaScriptBridge.get_interface("document")
		var window := JavaScriptBridge.get_interface("window")
		document.removeEventListener("visibilitychange", _web_callbacks[0])
		window.removeEventListener("pagehide", _web_callbacks[0])


## Writes the autosave. Returns OK or the file error.
func save_game() -> Error:
	if sim == null or sim.game_over:
		return ERR_UNAVAILABLE
	var view := {"camera": [camera.position.x, camera.position.y], "zoom": camera.zoom.x, "speed": _speed_index}
	var err := SaveGame.write(SaveGame.to_dict(sim, seed_used, view))
	_next_autosave = sim.time + AUTOSAVE_INTERVAL
	if err == OK:
		_last_save_unix = int(Time.get_unix_time_from_system())
	else:
		push_warning("Autosave failed: %d" % err)
	_update_save_info()
	return err


## Reloads the scene, starting from [param save] ({} = new world).
func _restart(save: Dictionary) -> void:
	_pending_load = save
	_next_autosave = INF
	get_tree().reload_current_scene()


func _update_save_info() -> void:
	var exists := SaveGame.exists()
	var text := "The game also saves itself every minute."
	if exists and _last_save_unix > 0:
		var t := Time.get_datetime_dict_from_unix_time(_last_save_unix + _utc_offset())
		text = "Last saved at %02d:%02d. The game also saves itself every minute." % [t.hour, t.minute]
	hud.set_save_info(text, exists)


static func _utc_offset() -> int:
	return int(Time.get_time_zone_from_system().get("bias", 0)) * 60


## One-line description of a save for the Continue screen.
static func _save_summary(d: Dictionary) -> String:
	var s: Dictionary = d.get("sim", {})
	var secs := int(float(s.get("time", 0.0)))
	var ago := maxi(0, int(Time.get_unix_time_from_system()) - int(d.get("saved_at", 0)))
	var ago_text := "just now"
	if ago >= 86400:
		ago_text = "%d days ago" % (ago / 86400)
	elif ago >= 3600:
		ago_text = "%d h ago" % (ago / 3600)
	elif ago >= 60:
		ago_text = "%d min ago" % (ago / 60)
	var line := "Saved game: %d:%02d played  ·  %d kills  ·  saved %s" % [secs / 60, secs % 60, int(s.get("kills", 0)), ago_text]
	if str(d.get("game_version", "")) != version():
		line += "\n(made with v%s)" % d.get("game_version", "?")
	return line


func _sim_tick(tick: int) -> void:
	var t0 := Time.get_ticks_usec()
	sim.tick(tick)
	var spent := float(Time.get_ticks_usec() - t0)
	_tick_usec_avg = lerpf(_tick_usec_avg, spent, 0.05)


func _unhandled_input(event: InputEvent) -> void:
	if hud.is_menu_open():
		return  # The menu owns pausing while it is open.
	if event.is_action_pressed("pause"):
		clock.paused = not clock.paused
		_speed_changed()
	elif event.is_action_pressed("speed_up"):
		_set_speed_index(_speed_index + 1)
	elif event.is_action_pressed("speed_down"):
		_set_speed_index(_speed_index - 1)
	elif event.is_action_pressed("skip_preparation"):
		sim.skip_preparation()
	elif event.is_action_pressed("cam_home"):
		camera.center_on(sim.core.center() * WorldGrid.TILE_PX)
	elif event.is_action_pressed("toggle_debug"):
		debug_overlay.visible = not debug_overlay.visible


## Applies player options that affect views (never the simulation).
func _apply_settings(route_view: RouteRenderer) -> void:
	camera.pan_mult = GameSettings.get_instance().pan_speed
	camera.zoom_mult = GameSettings.get_instance().zoom_speed
	route_view.visible = GameSettings.get_instance().show_routes


func _set_speed_index(i: int) -> void:
	_speed_index = clampi(i, 0, SPEEDS.size() - 1)
	clock.speed = SPEEDS[_speed_index]
	_speed_changed()


func _speed_changed() -> void:
	Events.sim_speed_changed.emit(clock.speed, clock.paused)


func _debug_stats() -> Dictionary:
	var grid := sim.grid
	var cell := WorldGrid.world_to_cell(get_global_mouse_position())
	var tile := "-"
	if grid.in_bounds(cell.x, cell.y):
		var i := grid.idx(cell.x, cell.y)
		var def: TerrainDef = registry.terrain_by_code[grid.terrain[i]]
		tile = "%d,%d %s (path dist %d)" % [cell.x, cell.y, def.display_name if def else "?", sim.path.dist[i]]
	return {
		"FPS": Engine.get_frames_per_second(),
		"Tick": "%d @ %d Hz (%.2f ms avg)" % [clock.tick_count, clock.tick_rate, _tick_usec_avg / 1000.0],
		"Enemies": sim.enemies.count,
		"Flow field": "v%d%s" % [sim.path.version, " (updating)" if sim.path.is_updating() else ""],
		"World": "%d x %d, seed %d (gen %.0f ms)" % [grid.width, grid.height, seed_used, _worldgen_ms],
		"Zoom": "%.2f" % camera.zoom.x,
		"Tile": tile,
	}
