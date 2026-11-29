## Luchador base (jugador y CPU) sobre CharacterBody2D.
##
## Arquitectura:
## - El luchador NO decide qué hacer: lee un objeto `commands` cada frame.
##   * Si is_player = true, `commands` se llena desde el teclado/mando.
##   * Si no, lo llena un AIController hijo. Así jugador y CPU comparten 100% la lógica.
## - Máquina de estados simple (enum State) que corre en _physics_process.
## - Hitbox (Area2D, capa 3) golpea a Hurtbox (Area2D, capa 4) del rival.
## - El origen del nodo está en los PIES del personaje.
class_name Fighter
extends CharacterBody2D

signal health_changed(current: int, maximum: int)
signal knocked_out(fighter: Fighter)
signal hit_landed(target: Fighter, blocked: bool, damage: int)
signal state_changed(new_state: State)
signal power_changed(current: int, maximum: int)
## Se emite al iniciar un súper (el árbitro congela la pelea un instante).
signal super_started(fighter: Fighter)

enum State { IDLE, WALK, CROUCH, JUMP, ATTACK, BLOCK, HITSTUN, BLOCKSTUN, KO, VICTORY, KNOCKDOWN, THROWN }
## Fases del derribo: volando, tirado en el piso y levantándose.
enum Knockdown { AIR, DOWN, GETUP }


## Comandos de un frame. "Hold" = mantener; "one-shot" = recién presionado.
class Commands:
	var move_x: float = 0.0  # hold: -1 izquierda .. 1 derecha
	var crouch: bool = false  # hold
	var block: bool = false  # hold (además, mantener "atrás" también bloquea)
	var jump: bool = false  # one-shot
	var light: bool = false  # one-shot
	var heavy: bool = false  # one-shot
	var special_button: bool = false  # one-shot: botón de especial (atajo sin comando)
	## one-shot: índice en data.specials que se ejecuta sin teclear el comando
	## (lo usa la IA). -1 = ninguno. special_heavy elige la variante pesada.
	var special: int = -1
	var special_heavy: bool = false

	func clear() -> void:
		move_x = 0.0
		crouch = false
		block = false
		jump = false
		light = false
		heavy = false
		special_button = false
		special = -1
		special_heavy = false


const GRAVITY := 1900.0
const MAX_FALL_SPEED := 1500.0
const GROUND_FRICTION := 2400.0
const BACKWALK_FACTOR := 0.75  # caminar hacia atrás es más lento
const INPUT_BUFFER_FRAMES := 6  # golpes presionados poco antes de poder actuar se guardan
const CROUCH_HURTBOX_RATIO := 0.62
const ATTACK_FRAME_RATE := 60.0  # los frames de AttackData están definidos a 60 fps
const GROUNDED_STATES: Array[State] = [State.IDLE, State.WALK, State.CROUCH, State.BLOCK]
## Barra de poder: cada súper cuesta una o más barras. Se conserva entre rounds.
const POWER_PER_BAR := 100
const MAX_POWER_BARS := 3
## Poder ganado por punto de daño: al pegar, al pegar contra guardia y al recibir.
const POWER_GAIN_HIT := 1.5
const POWER_GAIN_BLOCKED := 0.6
const POWER_GAIN_RECEIVED := 0.8
## Los golpes intermedios de un ataque de varios golpes empujan solo esta fracción.
const MULTIHIT_PUSH_FACTOR := 0.25
## Derribo: impulso hacia arriba si el ataque no trae uno, frames tirado y levantándose.
const KNOCKDOWN_LAUNCH := -320.0
const KNOCKDOWN_DOWN_FRAMES := 36
const KNOCKDOWN_GETUP_FRAMES := 30
## Seguridad: un agarrado se suelta solo si pasa esto sin que lo lancen.
const THROWN_MAX_FRAMES := 180
## Poder que cuesta Cancelar Guardia (Especial mientras bloquea).
const GUARD_CANCEL_COST := 100
## Animaciones opcionales y la que se usa si el personaje no la tiene dibujada.
## Si tampoco existe la de respaldo, se usa "idle".
const ANIM_FALLBACKS := {
	&"walk_back": &"walk",
	&"fall": &"jump",
	&"crouch_block": &"block",
	&"hit_hard": &"hit",
	&"hit_low": &"hit",
	&"hit_air": &"hit",
	&"crouch_hit": &"hit",
	&"knockdown": &"ko",
	&"get_up": &"crouch",
}
## Ataques cuya animación no está dibujada: se usa la más parecida (en cadena).
## Si no queda ninguna, se usa ATTACK_ANIM_LAST_RESORT.
const ATTACK_ANIM_FALLBACKS := {
	&"crouch_heavy": &"crouch_light",
	&"crouch_light": &"crouch",
	&"air_kick": &"fall",
	&"fall": &"jump",
}
const ATTACK_ANIM_LAST_RESORT := &"heavy_punch"
## Golpes con este hitstun o más usan la animación de golpe fuerte.
const HARD_HIT_STUN_FRAMES := 20
## Altura para la que están diseñadas las formas de fighter.tscn (cuerpo y hurtbox).
const BASE_BODY_HEIGHT := 140.0

## Voces y efectos de sonido.
const VOICE_ATTACK_CHANCE := 0.45  # no grita en cada golpe normal
const VOICE_SPECIAL_CHANCE := 0.6  # los súpers siempre gritan
const VOICE_ATTACK_COOLDOWN := 0.6  # segundos mínimos entre gritos de ataque
const IDLE_VOICE_AFTER := 5.0  # segundos quieto antes de decir una frase
const IDLE_VOICE_COOLDOWN := 12.0
const WIN_VOICE_DELAY := 0.7  # que no se encime con la campana y el grito del K.O.
const SWING_VOLUME_DB := -10.0

## Importancia de una frase. Una voz que está sonando solo la interrumpe otra
## de prioridad MAYOR (K.O. y victoria); las demás esperan a que termine.
enum Voice { IDLE, ACTION, FINAL }

@export var data: FighterData
@export var is_player: bool = true
## Prefijo de las acciones del InputMap (p1_left, p1_light...). Permite un futuro P2 local.
@export var input_prefix: String = "p1_"
## Muestra el rectángulo de la hitbox aunque el luchador tenga sprites (para ajustar balance).
@export var show_hitboxes: bool = false

var state: State = State.IDLE
var health: int = 100
var power: int = 0
## Altura del piso (los pies del luchador al pisar). La usan los proyectiles en arco.
var ground_y: float = INF
## Frames que el luchador queda congelado (pantalla de súper).
var freeze_frames: int = 0
var facing: int = 1  # 1 = mira a la derecha, -1 = a la izquierda
var opponent: Fighter
## El árbitro (FightArena) lo activa solo durante el round.
var controls_enabled: bool = false
var commands := Commands.new()

var _idle_commands := Commands.new()  # se usa cuando los controles están bloqueados
var _current_attack: AttackData
var _attack_frame: int = 0
var _attack_in_air: bool = false
var _attack_crouching: bool = false
var _air_attack_used: bool = false
var _hit_targets: Array[Fighter] = []
var _stun_frames: int = 0
var _buffered_attack: StringName = &""
var _buffer_frames: int = 0
var _flash_time: float = 0.0
var _stand_hurt_size: Vector2
var _stand_hurt_pos: Vector2
var _hit_animation: StringName = &"hit"
var _motion := MotionInput.new()
## Especiales cuyo comando se completó al presionar el golpe (en orden de prioridad).
## El contexto (suelo/aire) se decide al ejecutarlos.
var _buffered_specials: Array[SpecialMoveData] = []
var _buffered_special_heavy: bool = false
## Especial o súper en curso (null si es un golpe normal).
var _current_special: SpecialMoveData
var _hits_done: int = 0
var _last_hit_frame: int = 0
var _invulnerable_frames: int = 0
var _projectile: Projectile  # solo un proyectil propio en pantalla a la vez
var _buffered_from_button: bool = false
var _knockdown_phase: Knockdown = Knockdown.AIR
var _knockdown_frames: int = 0
## Quien me tiene agarrado (estado THROWN) y a quién tengo agarrado yo.
var _thrower: Fighter
var _throw_target: Fighter
## Frames que sigue valiendo un Especial presionado para Cancelar Guardia.
var _guard_cancel_buffer: int = 0
## Sprite que reemplaza al luchador mientras está transformado (Bruja del 71).
var _disguise: AnimatedSprite2D
var _voice: AudioStreamPlayer  # una sola voz por luchador
var _voice_priority: Voice = Voice.IDLE  # la de la frase que está sonando
var _voice_cooldown: float = 0.0
var _idle_time: float = 0.0
var _idle_voice_cooldown: float = 0.0
var _starting_special: bool = false  # el especial elige su propio grito

@onready var _body: Node2D = $Body
@onready var _placeholder: ColorRect = $Body/Placeholder
@onready var _sprite: AnimatedSprite2D = $Body/Sprite
@onready var _attack_visual: ColorRect = $AttackVisual
@onready var _hurtbox_shape: CollisionShape2D = $Hurtbox/CollisionShape2D
@onready var _hitbox: Area2D = $Hitbox
@onready var _hitbox_shape: CollisionShape2D = $Hitbox/CollisionShape2D
@onready var _body_shape: CollisionShape2D = $CollisionShape2D


func _ready() -> void:
	# Los sub-recursos de una escena se COMPARTEN entre instancias: duplicamos las
	# formas para que agacharse o atacar no modifique también al rival.
	_hurtbox_shape.shape = _hurtbox_shape.shape.duplicate()
	_hitbox_shape.shape = _hitbox_shape.shape.duplicate()
	_body_shape.shape = _body_shape.shape.duplicate()
	_hitbox.area_entered.connect(_on_hitbox_area_entered)
	_sprite.frame_changed.connect(_anchor_sprite_to_feet)
	_sprite.animation_changed.connect(_anchor_sprite_to_feet)
	_voice = AudioStreamPlayer.new()
	_voice.name = "Voice"
	add_child(_voice)

	if data == null:
		push_warning("%s no tiene FighterData; usando valores por defecto." % name)
		data = FighterData.new()
	_apply_body_size()
	_stand_hurt_size = (_hurtbox_shape.shape as RectangleShape2D).size
	_stand_hurt_pos = _hurtbox_shape.position
	_apply_data()


func _physics_process(delta: float) -> void:
	if freeze_frames > 0:
		freeze_frames -= 1
		if freeze_frames == 0:
			_sprite.play()  # reanuda la animación donde quedó
		return
	if is_player and controls_enabled:
		_read_player_input()
	var cmd: Commands = commands if controls_enabled else _idle_commands

	if _invulnerable_frames > 0:
		_invulnerable_frames -= 1
	if is_on_floor():
		ground_y = global_position.y
	_update_input_buffer(cmd)
	_update_facing()

	match state:
		State.IDLE, State.WALK, State.CROUCH, State.BLOCK:
			_process_grounded(cmd, delta)
		State.JUMP:
			_process_air()
		State.ATTACK:
			_process_attack(delta)
		State.HITSTUN, State.BLOCKSTUN:
			_process_stun(cmd, delta)
		State.KNOCKDOWN:
			_process_knockdown(delta)
		State.THROWN:
			_process_thrown()
		State.KO, State.VICTORY:
			if is_on_floor():
				_apply_friction(delta)

	_apply_gravity(delta)
	move_and_slide()
	_consume_one_shots()
	_update_visuals(delta)
	_update_idle_voice(delta)


# --- API pública (la usan FightArena y AIController) --------------------------

## Coloca al luchador para un nuevo round con la vida llena.
func reset_for_round(spawn_position: Vector2) -> void:
	global_position = spawn_position
	velocity = Vector2.ZERO
	health = data.max_health
	_cancel_attack()
	_stun_frames = 0
	_buffered_attack = &""
	_buffered_specials.clear()
	_motion.clear()
	_invulnerable_frames = 0
	_thrower = null
	_throw_target = null
	_guard_cancel_buffer = 0
	clear_disguise()
	freeze_frames = 0
	ground_y = spawn_position.y
	_air_attack_used = false
	_idle_time = 0.0
	commands.clear()
	_change_state(State.IDLE)
	_update_facing(true)
	health_changed.emit(health, data.max_health)
	power_changed.emit(power, max_power())


## Recibe un golpe. Devuelve true si fue bloqueado.
## source_x: de dónde viene el golpe (un proyectil); por defecto, la posición del atacante.
## final_hit: false en los golpes intermedios de un ataque de varios golpes (empujan poco).
func receive_hit(attack: AttackData, attacker: Fighter, damage: int, source_x: float = NAN, final_hit: bool = true) -> bool:
	if state == State.KO or state == State.VICTORY:
		return false

	var from_x := attacker.global_position.x if is_nan(source_x) else source_x
	var push_dir := signf(global_position.x - from_x)
	if push_dir == 0.0:
		push_dir = -float(facing)
	var push := attack.knockback if final_hit else Vector2(attack.knockback.x * MULTIHIT_PUSH_FACTOR, 0.0)

	if _is_blocking(attack):
		GameAudio.play(GameAudio.HIT_LIGHT, -12.0, 0.05, 1.5)
		_take_damage(attack.chip_damage)
		_flash(Color(0.55, 0.75, 1.0))
		if health <= 0:
			_knock_out(push_dir)
		else:
			_stun_frames = attack.blockstun_frames
			velocity.x = push_dir * push.x * 0.6
			_change_state(State.BLOCKSTUN)
		return true

	_cancel_attack()  # un golpe interrumpe tu ataque
	GameAudio.play(GameAudio.HIT_LIGHT, -6.0, 0.08)
	_take_damage(damage)
	gain_power(roundi(damage * POWER_GAIN_RECEIVED))
	_flash(Color(1.0, 0.35, 0.35))
	_hit_animation = _pick_hit_animation(attack)
	_play_animation(_hit_animation, true)  # reinicia aunque ya estuviera aturdido
	if health <= 0:
		_knock_out(push_dir)
		return false
	say(data.voice_hurt)

	_thrower = null
	if final_hit and attack.knockdown:
		_enter_knockdown(push_dir, push)
		return false

	_stun_frames = attack.hitstun_frames
	velocity.x = push_dir * push.x
	if push.y != 0.0:
		velocity.y = push.y
	elif not is_on_floor():
		velocity.y = -220.0  # golpe en el aire: pequeño rebote
	_change_state(State.HITSTUN)
	return false


## Lo llaman el propio luchador y sus proyectiles al conectar un golpe.
func notify_hit(target: Fighter, blocked: bool, damage: int) -> void:
	# Los súpers no recargan la barra que acaban de gastar.
	if _current_special == null or not _current_special.is_super():
		gain_power(roundi(damage * (POWER_GAIN_BLOCKED if blocked else POWER_GAIN_HIT)))
	hit_landed.emit(target, blocked, damage)


func gain_power(amount: int) -> void:
	if amount <= 0 or state == State.KO:
		return
	var before := power
	power = mini(power + amount, max_power())
	if power != before:
		power_changed.emit(power, max_power())
		if is_player and power / POWER_PER_BAR > before / POWER_PER_BAR:
			GameAudio.play(GameAudio.POWER_BAR, -6.0)  # se llenó una barra más


func max_power() -> int:
	return POWER_PER_BAR * MAX_POWER_BARS


func can_afford(special: SpecialMoveData) -> bool:
	return power >= special.power_cost


## Congela al luchador `frames` frames (pantalla de súper).
func freeze(frames: int) -> void:
	freeze_frames = maxi(freeze_frames, frames)
	_sprite.pause()


## Durante el arranque de algunos especiales y súpers no se le puede golpear.
func is_invulnerable() -> bool:
	return _invulnerable_frames > 0 or state == State.KNOCKDOWN or state == State.THROWN


func is_knocked_down() -> bool:
	return state == State.KNOCKDOWN


## Me deja inmóvil `frames` frames sin que nadie me agarre (efectos como la Bruja).
func hold(frames: int) -> void:
	if state == State.KO or state == State.VICTORY:
		return
	_cancel_attack()
	_thrower = null
	_stun_frames = frames
	velocity.x = 0.0
	_change_state(State.THROWN)


## Me muestra como otro dibujo (mula, Rubia Margot...) hasta clear_disguise().
func set_disguise(frames: SpriteFrames, anim: StringName) -> void:
	clear_disguise()
	_disguise = AnimatedSprite2D.new()
	_disguise.sprite_frames = frames
	_disguise.play(anim)
	var tex := frames.get_frame_texture(anim, 0)
	_disguise.offset = Vector2(0.0, -tex.get_height() / 2.0)  # pies en el origen
	_disguise.scale = Vector2.ONE * data.sprite_scale
	_body.add_child(_disguise)
	_sprite.visible = false
	_placeholder.visible = false


func clear_disguise() -> void:
	if _disguise:
		_disguise.queue_free()
		_disguise = null
		_sprite.visible = data.sprite_frames != null
		_placeholder.visible = data.sprite_frames == null


## Termina ya el ataque en curso (p. ej. si el hechizo de la Bruja fue bloqueado).
func cut_attack_short() -> void:
	if state == State.ATTACK:
		_end_attack()


## Lo llama quien agarra: quedo sujeto hasta que me lance (receive_hit).
func grab(by: Fighter) -> void:
	_cancel_attack()
	_thrower = by
	_stun_frames = THROWN_MAX_FRAMES
	velocity = Vector2.ZERO
	_change_state(State.THROWN)
	_play_animation(&"hit_hard", true)


func set_victory() -> void:
	if state != State.KO:
		_cancel_attack()
		_change_state(State.VICTORY)
		get_tree().create_timer(WIN_VOICE_DELAY, false).timeout.connect(say.bind(data.voice_win, Voice.FINAL))


## Dice una frase al azar de `lines`. Si ya está hablando, la frase actual termina
## y esta se descarta, salvo que `priority` sea mayor (entonces la corta).
func say(lines: Array[AudioStream], priority: Voice = Voice.ACTION) -> void:
	if lines.is_empty() or _voice == null:
		return
	if _voice.playing and priority <= _voice_priority:
		return
	_voice_priority = priority
	_voice.stream = lines.pick_random()
	_voice.play()
	_voice_cooldown = VOICE_ATTACK_COOLDOWN


## Frase de presentación al empezar la pelea.
func say_intro() -> void:
	_idle_voice_cooldown = IDLE_VOICE_COOLDOWN
	say(data.voice_idle, Voice.IDLE)


## Puede iniciar una acción nueva (no está atacando, aturdido ni en el aire).
func can_act() -> bool:
	return state in GROUNDED_STATES and is_on_floor()


## True durante startup/activos de un ataque (lo usa la IA para reaccionar).
func is_attacking() -> bool:
	return (
		state == State.ATTACK
		and _current_attack != null
		and _attack_frame <= _current_attack.startup_frames + _current_attack.active_frames
	)


func get_current_attack() -> AttackData:
	return _current_attack if state == State.ATTACK else null


func is_stunned() -> bool:
	return state in [State.HITSTUN, State.BLOCKSTUN, State.KO, State.KNOCKDOWN, State.THROWN]


func is_crouching() -> bool:
	return state == State.CROUCH or (state == State.ATTACK and _attack_crouching)


# --- Entrada -----------------------------------------------------------------

func _read_player_input() -> void:
	var p := input_prefix
	commands.move_x = Input.get_axis(p + "left", p + "right")
	commands.crouch = Input.is_action_pressed(p + "down")
	commands.block = Input.is_action_pressed(p + "block")
	commands.jump = Input.is_action_just_pressed(p + "up")
	commands.light = Input.is_action_just_pressed(p + "light")
	commands.heavy = Input.is_action_just_pressed(p + "heavy")
	commands.special_button = Input.is_action_just_pressed(p + "special")


## Guarda el último golpe presionado unos frames para que no se "pierda"
## si se presionó justo antes de terminar una recuperación.
## Al presionar golpe también se revisa si se completó el comando de algún especial.
func _update_input_buffer(cmd: Commands) -> void:
	var forward := 0
	if absf(cmd.move_x) > 0.1:
		forward = int(signf(cmd.move_x)) * facing
	_motion.push(forward, cmd.crouch)

	if cmd.special >= 0 and cmd.special < data.specials.size():
		_buffered_specials.assign([data.specials[cmd.special]])
		_buffered_special_heavy = cmd.special_heavy
		_buffered_from_button = true  # la IA elige el especial directamente
		_buffered_attack = &"heavy" if cmd.special_heavy else &"light"
		_buffer_frames = INPUT_BUFFER_FRAMES
	elif cmd.special_button:
		# Atajo: la dirección elige el especial; nunca hace un golpe normal.
		_buffered_attack = &""
		_buffer_frames = INPUT_BUFFER_FRAMES
		_buffered_special_heavy = false
		_buffered_from_button = true
		_buffered_specials.assign(_button_specials(forward, cmd.crouch))
	elif cmd.light or cmd.heavy:
		_buffered_attack = &"heavy" if cmd.heavy else &"light"
		_buffer_frames = INPUT_BUFFER_FRAMES
		_buffered_special_heavy = cmd.heavy
		_buffered_from_button = false
		_buffered_specials.clear()
		for sp in data.specials:
			if sp and _motion.matches(sp.motion):
				_buffered_specials.append(sp)
	elif _buffer_frames > 0:
		_buffer_frames -= 1
	else:
		_buffered_attack = &""
		_buffered_specials.clear()


func _take_buffered_attack() -> StringName:
	var kind := _buffered_attack
	_buffered_attack = &""
	_buffer_frames = 0
	_buffered_specials.clear()
	return kind


## Especiales del botón de especial según la dirección, en orden de preferencia:
## la dirección exacta, luego ↓ (si era diagonal) y por último los NEUTRAL.
## Ej.: ↘+especial sin 2 barras hace el súper de 1 barra, y sin barra la resortera.
## El contexto (suelo/aire) y el poder se revisan al ejecutarlos.
func _button_specials(forward: int, down: bool) -> Array[SpecialMoveData]:
	var B := SpecialMoveData.ButtonInput
	var chain: Array = []
	if down:
		if forward > 0:
			chain.append(B.DOWN_FORWARD)
		elif forward < 0:
			chain.append(B.DOWN_BACK)
		chain.append(B.DOWN)
	elif forward > 0:
		chain.append(B.FORWARD)
	elif forward < 0:
		chain.append(B.BACK)
	chain.append(B.NEUTRAL)
	var result: Array[SpecialMoveData] = []
	for wanted in chain:
		for sp in data.specials:
			if sp and sp.button_input == wanted:
				result.append(sp)
	return result


## Primer especial del buffer que se puede hacer aquí (suelo/aire) y con el poder actual.
func _peek_buffered_special(in_air: bool) -> SpecialMoveData:
	var projectile_out := is_instance_valid(_projectile)
	for sp in _buffered_specials:
		var attack := sp.attack_for(_buffered_special_heavy)
		if attack == null or not sp.fits_context(in_air) or not can_afford(sp):
			continue
		if sp.require_heavy and not _buffered_special_heavy and not _buffered_from_button:
			continue
		if projectile_out and attack.is_projectile():
			continue
		return sp
	return null


func _consume_one_shots() -> void:
	commands.jump = false
	commands.light = false
	commands.heavy = false
	commands.special_button = false
	commands.special = -1
	commands.special_heavy = false


# --- Estados -----------------------------------------------------------------

func _process_grounded(cmd: Commands, delta: float) -> void:
	if not is_on_floor():
		_change_state(State.JUMP)
		return

	var special := _peek_buffered_special(false)
	if special:
		_start_special(special)
		return
	var kind := _take_buffered_attack()
	if kind == &"heavy" and not cmd.crouch and absf(cmd.move_x) > 0.1:
		var throw := data.throw_attack if cmd.move_x * facing > 0.0 else data.back_throw_attack
		if _can_throw(opponent, throw):
			_start_throw(throw)
			return
	if kind != &"":
		_start_attack(_pick_attack(kind, cmd.crouch, false), cmd.crouch)
		return

	if cmd.jump:
		velocity.y = data.jump_velocity
		velocity.x = signf(cmd.move_x) * data.walk_speed  # salto neutro / adelante / atrás
		_air_attack_used = false
		_change_state(State.JUMP)
		return

	if cmd.crouch:
		_apply_friction(delta)
		_change_state(State.CROUCH)
	elif cmd.block:
		_apply_friction(delta)
		_change_state(State.BLOCK)
	elif absf(cmd.move_x) > 0.1:
		var dir := signf(cmd.move_x)
		var speed_factor := BACKWALK_FACTOR if int(dir) != facing else 1.0
		velocity.x = dir * data.walk_speed * speed_factor
		_change_state(State.WALK)
	else:
		_apply_friction(delta)
		_change_state(State.IDLE)


func _process_air() -> void:
	if is_on_floor() and velocity.y >= 0.0:
		_change_state(State.IDLE)
		return
	if _air_attack_used:
		return
	var special := _peek_buffered_special(true)
	if special:
		_air_attack_used = true
		_start_special(special)
		return
	var kind := _take_buffered_attack()
	if kind != &"":
		_air_attack_used = true
		_start_attack(data.air_attack, false)


func _process_attack(delta: float) -> void:
	var attack := _current_attack
	_attack_frame += 1
	var active_start := attack.startup_frames + 1
	var active_end := attack.startup_frames + attack.active_frames  # último frame activo

	if _attack_in_air:
		# Aterrizar cancela el ataque aéreo.
		if _attack_frame > 1 and is_on_floor() and velocity.y >= 0.0:
			_end_attack()
			return
	elif is_on_floor() and (attack.self_velocity == Vector2.ZERO or _attack_frame > active_end):
		_apply_friction(delta)  # los deslices (y saltos) conservan su impulso hasta el final del golpe

	# Cancelar un normal que conectó en un especial (o súper) presionado a tiempo.
	if _current_special == null and _hits_done > 0 and not _attack_in_air and not attack.is_throw:
		var special := _peek_buffered_special(false)
		if special:
			_start_special(special)
			return

	var uses_hitbox := not (attack.is_throw or attack.harmless or attack.is_projectile() or attack.summon)
	if attack.is_throw:
		# Un golpe al empezar los activos y luego cada rehit_frames hasta max_hits.
		var due := _attack_frame == active_start or (
			_hits_done > 0 and _attack_frame - _last_hit_frame >= attack.rehit_frames
		)
		if due and _attack_frame <= active_end and _hits_done < attack.max_hits:
			_throw_hit(attack)
	elif _attack_frame == active_start:
		if attack.is_projectile():
			_spawn_projectile(attack)
		elif attack.summon:
			_spawn_summon(attack)
		elif uses_hitbox:
			_set_hitbox_active(true)
	elif _attack_frame == active_end + 1 and uses_hitbox:
		_set_hitbox_active(false)
	# Además de la señal area_entered, se revisa la superposición cada frame activo:
	# así un ataque de varios golpes vuelve a pegar aunque el rival no salga de la hitbox.
	if uses_hitbox and _attack_frame > active_start and _attack_frame <= active_end:
		for area in _hitbox.get_overlapping_areas():
			_try_hit(area)

	if _attack_frame >= attack.total_frames():
		_end_attack()


func _process_stun(cmd: Commands, delta: float) -> void:
	if cmd.special_button:
		_guard_cancel_buffer = INPUT_BUFFER_FRAMES
	elif _guard_cancel_buffer > 0:
		_guard_cancel_buffer -= 1
	if state == State.BLOCKSTUN and _guard_cancel_buffer > 0 and _can_guard_cancel():
		_guard_cancel()
		return
	if is_on_floor():
		_apply_friction(delta)
	_stun_frames -= 1
	if _stun_frames <= 0 and is_on_floor():
		_change_state(State.IDLE)


func _enter_knockdown(push_dir: float, push: Vector2) -> void:
	velocity.x = push_dir * push.x
	velocity.y = push.y if push.y < 0.0 else KNOCKDOWN_LAUNCH
	_knockdown_phase = Knockdown.AIR
	_knockdown_frames = 0
	_change_state(State.KNOCKDOWN)
	GameAudio.play(GameAudio.KNOCKDOWN, -8.0)
	_play_animation(&"knockdown", true)


func _process_knockdown(delta: float) -> void:
	_knockdown_frames += 1
	match _knockdown_phase:
		Knockdown.AIR:
			# Los primeros frames todavía toca el piso (aún no se movió hacia arriba).
			if _knockdown_frames > 2 and is_on_floor() and velocity.y >= 0.0:
				_knockdown_phase = Knockdown.DOWN
				_knockdown_frames = 0
		Knockdown.DOWN:
			_apply_friction(delta)
			if _knockdown_frames >= KNOCKDOWN_DOWN_FRAMES:
				_knockdown_phase = Knockdown.GETUP
				_knockdown_frames = 0
				_play_animation(&"get_up", true)
		Knockdown.GETUP:
			_apply_friction(delta)
			if _knockdown_frames >= KNOCKDOWN_GETUP_FRAMES:
				_change_state(State.IDLE)


func _process_thrown() -> void:
	velocity = Vector2.ZERO
	_stun_frames -= 1
	if _thrower == null:  # inmovilizado por un efecto (hold)
		if _stun_frames <= 0:
			_change_state(State.IDLE)
		return
	var holding := (
		is_instance_valid(_thrower) and _thrower.state == State.ATTACK
		and _thrower._throw_target == self and _stun_frames > 0
	)
	if not holding:
		_thrower = null
		_change_state(State.IDLE)
		return
	var attack := _thrower.get_current_attack()
	global_position.x = _thrower.global_position.x + _thrower.facing * attack.hitbox_offset.x * 0.6


func _change_state(new_state: State) -> void:
	if state == new_state:
		return
	state = new_state
	state_changed.emit(new_state)


# --- Ataques -----------------------------------------------------------------

func _pick_attack(kind: StringName, crouching: bool, in_air: bool) -> AttackData:
	if in_air:
		return data.air_attack
	if crouching:
		return data.crouch_light_attack if kind == &"light" else data.crouch_heavy_attack
	return data.light_attack if kind == &"light" else data.heavy_attack


func _start_special(special: SpecialMoveData) -> void:
	var attack := special.attack_for(_buffered_special_heavy)
	_take_buffered_attack()
	_cancel_attack()  # por si cancela un normal
	_starting_special = true
	if special.power_cost > 0:
		power -= special.power_cost
		power_changed.emit(power, max_power())
	if attack.is_throw:
		# Agarre de comando: si no alcanza, hace el intento fallido (whiff_attack).
		if _can_throw(opponent, attack):
			_start_throw(attack)
		else:
			_start_attack(attack.whiff_attack, false)
	else:
		_start_attack(attack, false)
	_starting_special = false
	_current_special = special
	var lines := data.voice_special if not data.voice_special.is_empty() else data.voice_attack
	if special.is_super() or randf() < VOICE_SPECIAL_CHANCE:
		say(lines)
	if special.is_super():
		GameAudio.play(GameAudio.SUPER_START)
		super_started.emit(self)


func _start_attack(attack: AttackData, crouching: bool) -> void:
	if attack == null:
		return
	_current_attack = attack
	_current_special = null
	_attack_frame = 0
	_attack_in_air = not is_on_floor()
	_attack_crouching = crouching
	_hit_targets.clear()
	_hits_done = 0
	_last_hit_frame = 0
	_invulnerable_frames = attack.invulnerable_frames
	if attack.self_velocity.x != 0.0:
		velocity.x = attack.self_velocity.x * facing
	if attack.self_velocity.y != 0.0:
		velocity.y = attack.self_velocity.y

	# La hitbox se orienta según hacia dónde mira el luchador.
	var shape := _hitbox_shape.shape as RectangleShape2D
	shape.size = attack.hitbox_size
	_hitbox_shape.position = Vector2(attack.hitbox_offset.x * facing, attack.hitbox_offset.y)
	_change_state(State.ATTACK)
	_play_attack_animation(attack)
	GameAudio.play_random(GameAudio.SWINGS, SWING_VOLUME_DB, 0.1)
	if not _starting_special and _voice_cooldown <= 0.0 and randf() < VOICE_ATTACK_CHANCE:
		say(data.voice_attack)


## Se puede agarrar a un rival de pie (no en el aire, aturdido ni invulnerable) y cerca.
func _can_throw(target: Fighter, attack: AttackData) -> bool:
	if attack == null or target == null or not is_on_floor() or not target.is_on_floor():
		return false
	if not target.state in GROUNDED_STATES or target.is_invulnerable():
		return false
	var reach := attack.hitbox_offset.x + attack.hitbox_size.x / 2.0
	var dx := (target.global_position.x - global_position.x) * facing
	return dx > 0.0 and dx <= reach and absf(target.global_position.y - global_position.y) < 40.0


func _start_throw(attack: AttackData) -> void:
	_start_attack(attack, false)
	_throw_target = opponent
	opponent.grab(self)


## Un golpe del agarre. Los intermedios lo vuelven a sujetar; el último lo suelta.
func _throw_hit(attack: AttackData) -> void:
	var target := _throw_target
	if not is_instance_valid(target) or target.state != State.THROWN:
		return
	_hits_done += 1
	_last_hit_frame = _attack_frame
	var final_hit := _hits_done >= attack.max_hits
	var damage := roundi(attack.damage * data.damage_multiplier)
	var blocked := target.receive_hit(attack, self, damage, NAN, final_hit)
	notify_hit(target, blocked, damage)
	if final_hit or target.health <= 0:
		_throw_target = null
	else:
		target.grab(self)


func _can_guard_cancel() -> bool:
	return data.guard_cancel_attack != null and power >= GUARD_CANCEL_COST


## Cancelar Guardia: gasta poder y sale de la guardia con una rodada invulnerable.
func _guard_cancel() -> void:
	_guard_cancel_buffer = 0
	_take_buffered_attack()  # que el Especial no salga además al terminar
	power -= GUARD_CANCEL_COST
	power_changed.emit(power, max_power())
	_stun_frames = 0
	_start_attack(data.guard_cancel_attack, false)


func _spawn_summon(attack: AttackData) -> void:
	var fx := attack.summon.instantiate()
	fx.add_to_group(&"round_fx")
	get_parent().add_child(fx)
	get_parent().move_child(fx, 0)  # detrás de los luchadores
	fx.setup(self, attack)


func _spawn_projectile(attack: AttackData) -> void:
	GameAudio.play(GameAudio.PROJECTILE_LAUNCH, -4.0, 0.08)
	var p := Projectile.new()
	p.setup(attack, self, facing)
	p.position = global_position + Vector2(attack.hitbox_offset.x * facing, attack.hitbox_offset.y)
	# Hermano de los luchadores: no se mueve con quien lo lanzó.
	get_parent().add_child(p)
	_projectile = p


func _end_attack() -> void:
	var was_crouching := _attack_crouching
	_cancel_attack()
	if not is_on_floor():
		_change_state(State.JUMP)
	else:
		_change_state(State.CROUCH if was_crouching else State.IDLE)


func _cancel_attack() -> void:
	_set_hitbox_active(false)
	_current_attack = null
	_current_special = null
	_throw_target = null
	_attack_frame = 0
	_attack_crouching = false


func _set_hitbox_active(active: bool) -> void:
	# set_deferred: no se pueden cambiar formas de colisión en medio de un paso de física.
	_hitbox_shape.set_deferred("disabled", not active)
	# El rectángulo solo se ve en luchadores sin sprites (placeholder) o en debug.
	_attack_visual.visible = active and (show_hitboxes or not _sprite.visible)
	if active:
		var size := _current_attack.hitbox_size
		_attack_visual.size = size
		_attack_visual.position = _hitbox_shape.position - size / 2.0


func _on_hitbox_area_entered(area: Area2D) -> void:
	_try_hit(area)


## Golpea al dueño de la hurtbox `area` si el ataque actual todavía puede pegarle:
## una vez por ataque, o hasta max_hits veces separadas por rehit_frames.
func _try_hit(area: Area2D) -> void:
	var attack := _current_attack
	if state != State.ATTACK or attack == null or attack.is_projectile() or attack.is_throw:
		return
	var target := area.get_parent() as Fighter
	if target == null or target == self or target.is_invulnerable():
		return
	if _hits_done >= attack.max_hits:
		return
	if target in _hit_targets and _attack_frame - _last_hit_frame < attack.rehit_frames:
		return
	_hit_targets.append(target)
	_hits_done += 1
	_last_hit_frame = _attack_frame
	var damage := roundi(attack.damage * data.damage_multiplier)
	var final_hit := _hits_done >= attack.max_hits
	var blocked := target.receive_hit(attack, self, damage, NAN, final_hit)
	notify_hit(target, blocked, damage)


# --- Daño / bloqueo ----------------------------------------------------------

func _is_blocking(attack: AttackData) -> bool:
	if not is_on_floor():
		return false
	if not (state in GROUNDED_STATES or state == State.BLOCKSTUN):
		return false
	var cmd: Commands = commands if controls_enabled else _idle_commands
	var holding_back := cmd.move_x * facing < -0.1  # "atrás" = alejarse del rival
	if not (cmd.block or holding_back):
		return false
	var crouching := cmd.crouch or state == State.CROUCH
	match attack.height:
		AttackData.Height.LOW:
			return crouching
		AttackData.Height.OVERHEAD:
			return not crouching
		_:
			return true


func _take_damage(amount: int) -> void:
	if amount <= 0:
		return
	health = maxi(health - amount, 0)
	health_changed.emit(health, data.max_health)


func _knock_out(push_dir: float) -> void:
	_cancel_attack()
	velocity = Vector2(push_dir * 260.0, -420.0)
	_change_state(State.KO)
	say(data.voice_ko if not data.voice_ko.is_empty() else data.voice_hurt, Voice.FINAL)
	knocked_out.emit(self)


## Si se queda quieto un rato, dice una de sus frases.
func _update_idle_voice(delta: float) -> void:
	_voice_cooldown = maxf(_voice_cooldown - delta, 0.0)
	_idle_voice_cooldown = maxf(_idle_voice_cooldown - delta, 0.0)
	if state != State.IDLE or not controls_enabled:
		_idle_time = 0.0
		return
	_idle_time += delta
	if _idle_time >= IDLE_VOICE_AFTER and _idle_voice_cooldown <= 0.0 and not _voice.playing:
		_idle_time = 0.0
		_idle_voice_cooldown = IDLE_VOICE_COOLDOWN
		say(data.voice_idle, Voice.IDLE)


# --- Física ------------------------------------------------------------------

func _apply_gravity(delta: float) -> void:
	if not is_on_floor():
		velocity.y = minf(velocity.y + GRAVITY * delta, MAX_FALL_SPEED)


func _apply_friction(delta: float) -> void:
	velocity.x = move_toward(velocity.x, 0.0, GROUND_FRICTION * delta)


## Mira siempre hacia el rival, pero solo cuando está en el suelo y libre.
func _update_facing(force: bool = false) -> void:
	if opponent == null:
		return
	if not force and not (state in GROUNDED_STATES and is_on_floor()):
		return
	var dx := opponent.global_position.x - global_position.x
	if absf(dx) > 4.0:
		facing = 1 if dx > 0.0 else -1


# --- Visuales ----------------------------------------------------------------

## Ajusta cuerpo, hurtbox y placeholder a la estatura del personaje (pies en el origen).
func _apply_body_size() -> void:
	var k := data.body_height / BASE_BODY_HEIGHT
	for cs: CollisionShape2D in [_body_shape, _hurtbox_shape]:
		var rect := cs.shape as RectangleShape2D
		rect.size *= k
		cs.position.y = -rect.size.y / 2.0
	_placeholder.offset_top = -data.body_height


func _apply_data() -> void:
	health = data.max_health
	_placeholder.color = data.placeholder_color
	var has_sprites := data.sprite_frames != null
	_sprite.visible = has_sprites
	_placeholder.visible = not has_sprites
	if has_sprites:
		_sprite.sprite_frames = data.sprite_frames
		_sprite.scale = Vector2.ONE * data.sprite_scale
		_sprite.flip_h = data.sprite_faces_left
		_sprite.play(&"idle" if data.sprite_frames.has_animation(&"idle") else data.sprite_frames.get_animation_names()[0])
	health_changed.emit(health, data.max_health)


func _update_visuals(delta: float) -> void:
	_body.scale.x = facing
	var crouched := is_crouching() or (state == State.BLOCKSTUN and commands.crouch)
	_set_crouch_hurtbox(crouched)

	if _placeholder.visible:
		# Placeholder: aplastar para agacharse, inclinar en KO.
		_body.scale.y = CROUCH_HURTBOX_RATIO if crouched else 1.0
		_body.rotation = deg_to_rad(-80.0 * facing) if state == State.KO else 0.0
	else:
		if state != State.ATTACK:  # los ataques se inician en _play_attack_animation
			_play_animation(_animation_for_state())
		# Sin animación "ko": inclinar el sprite para que se note la derrota.
		var tilt_ko := state == State.KO and not _sprite.sprite_frames.has_animation(&"ko")
		_body.rotation = deg_to_rad(-80.0 * facing) if tilt_ko else 0.0

	if _flash_time > 0.0:
		_flash_time -= delta
		if _flash_time <= 0.0:
			_body.modulate = Color.WHITE


func _set_crouch_hurtbox(crouched: bool) -> void:
	var shape := _hurtbox_shape.shape as RectangleShape2D
	var target_h := _stand_hurt_size.y * (CROUCH_HURTBOX_RATIO if crouched else 1.0)
	if is_equal_approx(shape.size.y, target_h):
		return
	shape.size.y = target_h
	# Mantener la base de la hurtbox en los pies.
	_hurtbox_shape.position.y = _stand_hurt_pos.y + (_stand_hurt_size.y - target_h) / 2.0


func _flash(color: Color) -> void:
	_body.modulate = color
	_flash_time = 0.12


func _animation_for_state() -> StringName:
	var cmd: Commands = commands if controls_enabled else _idle_commands
	match state:
		State.WALK:
			return &"walk_back" if velocity.x * facing < 0.0 else &"walk"
		State.CROUCH:
			# Agachado manteniendo bloqueo o "atrás" = guardia baja.
			var guarding := cmd.block or cmd.move_x * facing < -0.1
			return &"crouch_block" if guarding else &"crouch"
		State.JUMP:
			return &"fall" if velocity.y >= 0.0 else &"jump"
		State.ATTACK:
			return _current_attack.animation if _current_attack else &"idle"
		State.BLOCK:
			return &"block"
		State.BLOCKSTUN:
			return &"crouch_block" if cmd.crouch else &"block"
		State.HITSTUN:
			return _hit_animation
		State.KO:
			return &"ko"
		State.KNOCKDOWN:
			return &"get_up" if _knockdown_phase == Knockdown.GETUP else &"knockdown"
		State.THROWN:
			return &"hit_hard"
		State.VICTORY:
			return &"victory"
		_:
			return &"idle"


## Elige la reacción según cómo y dónde recibe el golpe.
func _pick_hit_animation(attack: AttackData) -> StringName:
	if not is_on_floor():
		return &"hit_air"
	if is_crouching():
		return &"crouch_hit"
	if attack.height == AttackData.Height.LOW:
		return &"hit_low"
	if attack.hitstun_frames >= HARD_HIT_STUN_FRAMES:
		return &"hit_hard"
	return &"hit"


## El origen del luchador está en los pies: se sube el sprite media altura del frame
## actual para que su borde inferior quede siempre en el suelo.
func _anchor_sprite_to_feet() -> void:
	if _sprite.sprite_frames == null or not _sprite.sprite_frames.has_animation(_sprite.animation):
		return
	var tex := _sprite.sprite_frames.get_frame_texture(_sprite.animation, _sprite.frame)
	if tex:
		_sprite.offset = Vector2(0.0, -tex.get_height() / 2.0)


## Reproduce una animación de estado (idle, walk, hit...). `restart` la fuerza desde el frame 0.
func _play_animation(anim: StringName, restart: bool = false) -> void:
	if not _sprite.visible or _sprite.sprite_frames == null:
		return
	var frames := _sprite.sprite_frames
	if not frames.has_animation(anim):
		anim = ANIM_FALLBACKS.get(anim, &"idle")  # aún no dibujada: usar la de respaldo
		if not frames.has_animation(anim):
			anim = &"idle"
			if not frames.has_animation(anim):
				return
	# Las animaciones sin loop (crouch, block, ko...) se quedan en su último frame:
	# no reiniciarlas solo porque terminaron.
	if _sprite.animation == anim and not restart:
		return
	var previous := String(_sprite.animation)
	_sprite.speed_scale = 1.0
	_sprite.stop()
	_sprite.play(anim)
	# Volver a "crouch" desde otra animación agachada (crouch_light, crouch_block...):
	# saltar la transición de agacharse, ya estaba abajo.
	if anim == &"crouch" and previous.begins_with("crouch"):
		_sprite.frame = frames.get_frame_count(anim) - 1


## Reproduce la animación del ataque ajustando su velocidad para que dure exactamente
## lo mismo que el ataque (startup + activos + recuperación). Así el artista dibuja
## los frames que quiera y la lógica de combate (AttackData) sigue mandando.
func _play_attack_animation(attack: AttackData) -> void:
	if not _sprite.visible or _sprite.sprite_frames == null:
		return
	var frames := _sprite.sprite_frames
	var anim := _resolve_attack_animation(attack.animation)
	if anim == &"":
		return
	var fps := frames.get_animation_speed(anim)
	var anim_seconds := 0.0
	for i in frames.get_frame_count(anim):
		anim_seconds += frames.get_frame_duration(anim, i) / fps
	var attack_seconds := attack.total_frames() / ATTACK_FRAME_RATE
	_sprite.stop()
	_sprite.play(anim)
	_sprite.speed_scale = anim_seconds / attack_seconds if attack_seconds > 0.0 else 1.0


## La animación del ataque, o la más parecida que sí esté dibujada ("" si ninguna).
func _resolve_attack_animation(anim: StringName) -> StringName:
	var frames := _sprite.sprite_frames
	var seen := {}
	while anim != &"" and not seen.has(anim):
		if frames.has_animation(anim):
			return anim
		seen[anim] = true
		anim = ATTACK_ANIM_FALLBACKS.get(anim, &"")
	return ATTACK_ANIM_LAST_RESORT if frames.has_animation(ATTACK_ANIM_LAST_RESORT) else &""
