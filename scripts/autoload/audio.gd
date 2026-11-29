## Autoload global "Audio" (registrado en project.godot).
## Música de fondo y efectos de sonido que no pertenecen a un luchador en particular
## (UI, campana del round, golpes, la Bruja...). Las voces de cada personaje
## las reproduce el propio Fighter con su AudioStreamPlayer.
##
## Toda la API es estática (GameAudio.play(...), GameAudio.HIT_LIGHT): así se puede usar
## desde scripts que se compilan sin autoloads (las pruebas con `godot -s`). Si el
## autoload no existe, simplemente no suena nada.
class_name GameAudio
extends Node

const AUTOLOAD_PATH := ^"/root/Audio"

const MENU_MUSIC := preload("res://assets/audio/music/menu.ogg")
const FIGHT_MUSIC := preload("res://assets/audio/music/R7D.ogg")
const GAME_WON_MUSIC := preload("res://assets/audio/music/juego_ganado.ogg")

## Efectos reutilizables. Se usan como GameAudio.play(GameAudio.HIT_LIGHT).
const UI_MOVE := preload("res://assets/audio/sfx/button_general.wav")
const UI_ACCEPT := preload("res://assets/audio/sfx/button_positive.wav")
const UI_BACK := preload("res://assets/audio/sfx/button_negative.wav")
const ROUND_START := preload("res://assets/audio/sfx/box_inicial.mp3")
const ROUND_END := preload("res://assets/audio/sfx/box_final.mp3")
const LEVEL_CLEAR := preload("res://assets/audio/sfx/achievement_2.mp3")
const HIT_LIGHT := preload("res://assets/audio/sfx/golpe1.mp3")
const SWINGS: Array[AudioStream] = [
	preload("res://assets/audio/sfx/whoosh.mp3"),
	preload("res://assets/audio/sfx/woosh.mp3"),
]
const KNOCKDOWN := preload("res://assets/audio/sfx/falta_equilibrio.mp3")
const SUPER_START := preload("res://assets/audio/sfx/crecimiento.mp3")
const POWER_BAR := preload("res://assets/audio/sfx/dweep.mp3")
const PROJECTILE_LAUNCH := preload("res://assets/audio/sfx/elastico.mp3")
const PROJECTILE_BOUNCE := preload("res://assets/audio/sfx/impresion(boing).mp3")
const BRUJA_MAGIC := preload("res://assets/audio/sfx/magia.mp3")
const BRUJA_LAUGH := preload("res://assets/audio/sfx/bruja_risa.mp3")
const BRUJA_TRANSFORM := preload("res://assets/audio/sfx/frio.mp3")

const MUSIC_VOLUME_DB := -8.0
## La de la pelea va más baja (35 %) para no tapar golpes y voces.
const FIGHT_MUSIC_VOLUME := 0.35
const UI_VOLUME_DB := -6.0
const POOL_SIZE := 16  # efectos simultáneos
## Copias máximas del MISMO efecto sonando a la vez. Si ya hay tantas, la nueva
## no suena (en vez de cortar otra): así los combos no se amontonan ni se interrumpen.
const MAX_SAME_STREAM := 2

var _music: AudioStreamPlayer
var _pool: Array[AudioStreamPlayer] = []
var _next_player: int = 0
var _music_tween: Tween


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS  # la UI suena aunque el juego esté en pausa
	_music = AudioStreamPlayer.new()
	_music.name = "Music"
	add_child(_music)
	for i in POOL_SIZE:
		var p := AudioStreamPlayer.new()
		p.name = "Sfx%d" % i
		add_child(p)
		_pool.append(p)


# --- Música ------------------------------------------------------------------

## Reproduce `stream` (en bucle salvo loop = false). Si ya está sonando, no la
## reinicia: la del menú sigue al pasar a Instrucciones y la de la pelea entre rounds y niveles.
static func play_music(stream: AudioStream, volume_db: float = MUSIC_VOLUME_DB, loop: bool = true) -> void:
	var a := _instance()
	if a and stream:
		a._play_music(stream, volume_db, loop)


static func play_menu_music() -> void:
	play_music(MENU_MUSIC)


static func play_fight_music() -> void:
	play_music(FIGHT_MUSIC, linear_to_db(FIGHT_MUSIC_VOLUME))


## Una sola vez, al ganar el juego completo.
static func play_game_won_music() -> void:
	play_music(GAME_WON_MUSIC, MUSIC_VOLUME_DB, false)


## Baja el volumen y detiene la música.
static func stop_music(fade: float = 0.4) -> void:
	var a := _instance()
	if a:
		a._stop_music(fade)


# --- Efectos -----------------------------------------------------------------

## Reproduce un efecto. pitch_jitter varía el tono al azar (±) para que no suene repetitivo.
static func play(stream: AudioStream, volume_db: float = 0.0, pitch_jitter: float = 0.0, pitch: float = 1.0) -> void:
	var a := _instance()
	if a and stream:
		a._play(stream, volume_db, pitch + randf_range(-pitch_jitter, pitch_jitter))


static func play_random(streams: Array[AudioStream], volume_db: float = 0.0, pitch_jitter: float = 0.0) -> void:
	if not streams.is_empty():
		play(streams.pick_random(), volume_db, pitch_jitter)


## Conecta los sonidos de UI a todos los botones bajo `root`: moverse entre ellos
## y aceptar. Los de `back_buttons` suenan a "regresar". Llamar DESPUÉS de grab_focus()
## para que el foco inicial no suene al abrir la pantalla.
static func wire_buttons(root: Node, back_buttons: Array[Button] = []) -> void:
	for node in root.find_children("*", "Button", true, false):
		var button := node as Button
		button.focus_entered.connect(play.bind(UI_MOVE, UI_VOLUME_DB))
		var sound := UI_BACK if button in back_buttons else UI_ACCEPT
		button.pressed.connect(play.bind(sound, UI_VOLUME_DB))


static func play_ui_back() -> void:
	play(UI_BACK, UI_VOLUME_DB)


static func _instance() -> GameAudio:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or tree.root == null:
		return null
	return tree.root.get_node_or_null(AUTOLOAD_PATH) as GameAudio


# --- Implementación (instancia del autoload) ---------------------------------

func _play_music(stream: AudioStream, volume_db: float, loop: bool) -> void:
	if _music_tween:
		_music_tween.kill()
	_music.volume_db = volume_db
	if _music.stream == stream and _music.playing:
		return
	if "loop" in stream:
		stream.set("loop", loop)
	_music.stream = stream
	_music.play()


func _stop_music(fade: float) -> void:
	if not _music.playing:
		return
	if _music_tween:
		_music_tween.kill()
	_music_tween = create_tween()
	_music_tween.tween_property(_music, "volume_db", -40.0, fade)
	_music_tween.tween_callback(_music.stop)


func _play(stream: AudioStream, volume_db: float, pitch: float) -> void:
	var same := 0
	for player in _pool:
		if player.playing and player.stream == stream:
			same += 1
	if same >= MAX_SAME_STREAM:
		return
	var p := _free_player()
	if p == null:
		return  # todos ocupados: no se corta ninguno
	p.stream = stream
	p.volume_db = volume_db
	p.pitch_scale = pitch
	p.play()


## Un reproductor libre, o null si todos están sonando.
func _free_player() -> AudioStreamPlayer:
	for i in POOL_SIZE:
		var p := _pool[(_next_player + i) % POOL_SIZE]
		if not p.playing:
			_next_player = (_next_player + i + 1) % POOL_SIZE
			return p
	return null
