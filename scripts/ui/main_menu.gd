## Menú principal.
extends Control

const TITLE_BOB_SCALE := 1.04  # el logo "respira" suavemente
const TITLE_BOB_TIME := 1.4
const CHARACTER_SWAY_DEG := 3.0  # el Chavo se balancea un poco
const CHARACTER_SWAY_TIME := 0.9

@onready var _character: TextureRect = $Center/VBox/TitleRow/Character
@onready var _logo: TextureRect = $Center/VBox/TitleRow/Logo
@onready var _play_button: Button = $Center/VBox/PlayButton
@onready var _instructions_button: Button = $Center/VBox/InstructionsButton
@onready var _quit_button: Button = $Center/VBox/QuitButton


func _ready() -> void:
	_play_button.pressed.connect(GameManager.start_new_game)
	_instructions_button.pressed.connect(GameManager.go_to_instructions)
	_quit_button.pressed.connect(get_tree().quit)
	if OS.has_feature("web"):
		_quit_button.hide()  # en navegador no se puede cerrar la app
	_play_button.grab_focus()  # navegable con teclado / mando
	GameAudio.wire_buttons(self, [_quit_button])
	GameAudio.play_menu_music()
	_animate_title()


func _animate_title() -> void:
	await get_tree().process_frame  # que el contenedor ya les haya dado tamaño
	_logo.pivot_offset = _logo.size / 2.0
	var tw := create_tween().set_loops().set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	tw.tween_property(_logo, "scale", Vector2.ONE * TITLE_BOB_SCALE, TITLE_BOB_TIME)
	tw.tween_property(_logo, "scale", Vector2.ONE, TITLE_BOB_TIME)

	_character.pivot_offset = Vector2(_character.size.x / 2.0, _character.size.y)  # gira desde los pies
	var sway := create_tween().set_loops().set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	sway.tween_property(_character, "rotation", deg_to_rad(CHARACTER_SWAY_DEG), CHARACTER_SWAY_TIME)
	sway.tween_property(_character, "rotation", deg_to_rad(-CHARACTER_SWAY_DEG), CHARACTER_SWAY_TIME)
