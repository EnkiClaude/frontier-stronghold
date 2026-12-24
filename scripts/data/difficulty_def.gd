class_name DifficultyDef
extends Resource
## A difficulty level (res://data/difficulty/*.tres, ADR-011). Only multipliers.

@export var id: StringName
@export var display_name: String = ""
@export_multiline var description: String = ""
## Sort order on the start screen.
@export var order: int = 0
@export var enemy_hp_mult: float = 1.0
## Multiplies the number of enemies per wave and assault.
@export var enemy_count_mult: float = 1.0
@export var reward_mult: float = 1.0
@export var start_credits_mult: float = 1.0
