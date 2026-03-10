extends CharacterBody3D

@export_group("Movement")
## Character maximum run speed on the ground in meters per second.
@export var move_speed := 8.0
## Ground movement acceleration in meters per second squared.
@export var acceleration := 20.0
## When the player is on the ground and presses the jump button, the vertical
## velocity is set to this value.
@export var jump_impulse := 12.0
## Player model rotation speed in arbitrary units. Controls how fast the
## character skin orients to the movement or camera direction.
@export var rotation_speed := 12.0
## Minimum horizontal speed on the ground. This controls when the character skin's
## animation tree changes between the idle and running states.
@export var stopping_speed := 1.0

@export_group("Wall Sticking")
## How directly away from the wall the player must move to unstick (0.0 = any direction, 1.0 = perfectly perpendicular)
@export_range(0.0, 1.0) var wall_unstick_threshold := 0.7
## How much the wall affects movement when stuck to it
@export_range(0.0, 1.0) var wall_friction := 0.3

@export_group("Camera")
@export_range(0.0, 1.0) var mouse_sensitivity := 0.25
@export var tilt_upper_limit := PI / 3.0
@export var tilt_lower_limit := -PI / 8.0

## Each frame, we find the height of the ground below the player and store it here.
## The camera uses this to keep a fixed height while the player jumps, for example.
var ground_height := 0.0

var _gravity := -30.0
var _was_on_floor_last_frame := true
var _camera_input_direction := Vector2.ZERO
var _is_stuck_to_wall := false

## The last movement or aim direction input by the player. We use this to orient
## the character model.
@onready var _last_input_direction := global_basis.z
# We store the initial position of the player to reset to it when the player falls off the map.
@onready var _start_position := global_position

@onready var _camera_pivot: Node3D = %CameraPivot
@onready var _camera: Camera3D = %Camera3D
@onready var _skin: SophiaSkin = %SophiaSkin
@onready var _landing_sound: AudioStreamPlayer3D = %LandingSound
@onready var _jump_sound: AudioStreamPlayer3D = %JumpSound
@onready var _dust_particles: GPUParticles3D = %DustParticles


func _ready() -> void:
	Events.kill_plane_touched.connect(func on_kill_plane_touched() -> void:
		global_position = _start_position
		velocity = Vector3.ZERO
		_skin.idle()
		_is_stuck_to_wall = false
		set_physics_process(true)
	)
	Events.flag_reached.connect(func on_flag_reached() -> void:
		set_physics_process(false)
		_skin.idle()
		_dust_particles.emitting = false
	)


func _input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	elif event.is_action_pressed("left_click"):
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _unhandled_input(event: InputEvent) -> void:
	var player_is_using_mouse := (
		event is InputEventMouseMotion and Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED
	)
	if player_is_using_mouse:
		_camera_input_direction.x = -event.relative.x * mouse_sensitivity
		_camera_input_direction.y = -event.relative.y * mouse_sensitivity


func _physics_process(delta: float) -> void:
	_camera_pivot.rotation.x -= _camera_input_direction.y * delta
	_camera_pivot.rotation.x = clamp(_camera_pivot.rotation.x, tilt_lower_limit, tilt_upper_limit)
	_camera_pivot.rotation.y += _camera_input_direction.x * delta

	_camera_input_direction = Vector2.ZERO

	# Calculate movement input and align it to the camera's direction.
	var raw_input := Input.get_vector("move_left", "move_right", "move_up", "move_down", 0.4)
	# Should be projected onto the ground plane.
	var forward := _camera.global_basis.z
	var right := _camera.global_basis.x
	var move_direction := forward * raw_input.y + right * raw_input.x
	move_direction.y = 0.0
	move_direction = move_direction.normalized()

	# To not orient the character too abruptly, we filter movement inputs we
	# consider when turning the skin. This also ensures we have a normalized
	# direction for the rotation basis.
	if move_direction.length() > 0.2:
		_last_input_direction = move_direction.normalized()
	
	# Only update skin rotation if not stuck to wall (wall sticking handles its own rotation)
	if not _is_stuck_to_wall:
		var target_angle := Vector3.BACK.signed_angle_to(_last_input_direction, Vector3.UP)
		_skin.global_rotation.y = lerp_angle(_skin.rotation.y, target_angle, rotation_speed * delta)

	# We separate out the y velocity to only interpolate the velocity in the
	# ground plane, and not affect the gravity.
	var y_velocity := velocity.y
	velocity.y = 0.0
	
	# Wall sticking logic
	if is_on_wall():
		var wall_normal = get_wall_normal()
		var horizontal_normal = Vector3(wall_normal.x, 0, wall_normal.z).normalized()
		
		# Check if player is trying to move away from the wall
		var can_unstick := false
		if move_direction.length() > 0.1:
			# Calculate how directly the player is moving away from the wall
			# dot product: 1.0 = moving directly away, 0.0 = moving parallel, -1.0 = moving into wall
			var move_away_amount := move_direction.dot(horizontal_normal)
			
			# Only unstick if moving sufficiently away from the wall
			can_unstick = move_away_amount > wall_unstick_threshold
		
		if can_unstick:
			# Player is moving directly away - allow normal movement
			_is_stuck_to_wall = false
			velocity = velocity.move_toward(move_direction * move_speed, acceleration * delta)
		else:
			# Player is stuck to wall - reduce movement and slide along wall
			_is_stuck_to_wall = true
			
			# Project movement onto the wall (slide along it)
			var wall_slide_direction = move_direction - horizontal_normal * move_direction.dot(horizontal_normal)
			wall_slide_direction = wall_slide_direction.normalized()
			
			# Apply friction to movement along the wall
			var target_velocity = wall_slide_direction * move_speed * wall_friction
			velocity = velocity.move_toward(target_velocity, acceleration * delta * 0.5)
			
			# Smoothly push visual away from wall
			var target_offset = horizontal_normal * 0.25
			_skin.position = _skin.position.lerp(target_offset, delta * 10.0)
			
			# Face INTO the wall (character pressed against it)
			var target_position = global_position + horizontal_normal
			_skin.look_at(target_position, Vector3.UP)
		
		# Reduce falling speed when on wall
		velocity.y = max(velocity.y, -5.0)
	else:
		# Not on wall - normal movement
		_is_stuck_to_wall = false
		velocity = velocity.move_toward(move_direction * move_speed, acceleration * delta)
		
		# Smoothly return skin to center
		_skin.position = _skin.position.lerp(Vector3.ZERO, delta * 10.0)
	
	if is_equal_approx(move_direction.length_squared(), 0.0) and velocity.length_squared() < stopping_speed:
		velocity = Vector3.ZERO
	
	velocity.y = y_velocity + _gravity * delta
	if _is_stuck_to_wall :
		velocity.y = max(velocity.y, -5.0)

	# Character animations and visual effects.
	var ground_speed := Vector2(velocity.x, velocity.z).length()
	var is_just_jumping := Input.is_action_just_pressed("jump") and is_on_floor()
	if is_just_jumping:
		velocity.y += jump_impulse
		_skin.jump()
		_jump_sound.play()
		_is_stuck_to_wall = false
	elif not is_on_floor() and velocity.y < 0:
		if is_on_wall():
			_skin.wall_slide()
		else:
			_skin.fall()
	elif is_on_floor():
		if ground_speed > 0.0:
			_skin.move()
		else:
			_skin.idle()

	_dust_particles.emitting = is_on_floor() && ground_speed > 0.0

	if is_on_floor() and not _was_on_floor_last_frame:
		_landing_sound.play()

	_was_on_floor_last_frame = is_on_floor()
	move_and_slide()
