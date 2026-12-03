package main

import ecs "../../ecs"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:math/rand"
import rl "vendor:raylib"

// A tiny arena shooter. Move with WASD, aim with the mouse, hold the left button to shoot.
// Shields orbit the player, carriers drag minions around and take them along when they die.

WIDTH :: 960
HEIGHT :: 640

Vec2 :: [2]f32

// >---------------------------------------------------------------------- Kinds

Kind :: enum {
	// Parts
	Position,
	Velocity,
	Shape,
	Spin,
	Orbiter,
	Seek,
	Gun,
	Health,
	Lifetime,
	Flash,
	Points,
	Player,
	Enemy,
	Bullet,
	Shield,

	// Stashes
	Time,
	Input,
	Spawner,
	Score,
	Game,
	Hud,

	// Hierarchies
	Orbit,
}

// >---------------------------------------------------------------------- Parts

Position :: distinct Vec2
Velocity :: distinct Vec2

Shape :: struct {
	sides:  int,
	radius: f32,
	color:  rl.Color,
}

// Rotation of the drawn shape, in degrees.
Spin :: struct {
	angle, speed: f32,
}

// Circles the parent in the Orbit hierarchy, see system_orbit.
Orbiter :: struct {
	angle, radius, speed: f32,
}

Seek :: struct {
	speed: f32,
}

Gun :: struct {
	cooldown: f32,
}

Health :: struct {
	value: int,
}

Lifetime :: struct {
	left: f32,
}

// Set for a moment after a hit. Also makes the thing immune to shields while it lasts.
Flash :: struct {
	left: f32,
}

Points :: struct {
	value: int,
}

Player :: struct {}
Enemy :: struct {}
Bullet :: struct {}
Shield :: struct {}

// >-------------------------------------------------------------------- Stashes

Time :: struct {
	delta, elapsed: f32,
}

Input :: struct {
	move:  Vec2,
	aim:   Vec2,
	shoot: bool,
}

Spawner :: struct {
	timer: f32,
	count: int,
}

Score :: struct {
	value: int,
}

Game :: struct {
	over: bool,
}

// The score text, formatted only when the score changes.
Hud :: struct {
	text: [32]u8,
}

// >------------------------------------------------------------------- Typedefs

World :: ecs.World(Kind)
Stuff :: ecs.Stuff(Kind)

// >----------------------------------------------------------------------- Main

main :: proc() {
	rl.SetConfigFlags({.MSAA_4X_HINT, .VSYNC_HINT})
	rl.InitWindow(WIDTH, HEIGHT, "oecs: orbit")
	defer rl.CloseWindow()

	world: World
	ecs.world_init(&world, {capacity = 4096})
	defer ecs.world_destroy(&world)

	setup(&world)
	seed(&world)

	for !rl.WindowShouldClose() {
		over := ecs.get_stash(&world, .Game, Game).over

		// Reset keeps every registration and scheduled system, it only drops the things and
		// zeroes the stashes.
		if over && rl.IsKeyPressed(.R) {
			ecs.world_reset(&world)
			seed(&world)
			over = false
		}

		// Stashes are how the outside world talks to systems. A zero delta freezes the game.
		time := ecs.write_stash(&world, .Time, Time)
		time.delta = over ? 0 : min(rl.GetFrameTime(), 1.0 / 30)
		time.elapsed += time.delta
		ecs.write_stash(&world, .Input, Input)^ = over ? {} : read_input()

		rl.BeginDrawing()
		rl.ClearBackground({18, 18, 28, 255})
		ecs.world_run_sync(&world)
		rl.EndDrawing()

		free_all(context.temp_allocator)
	}
}

read_input :: proc() -> Input {
	move: Vec2
	if rl.IsKeyDown(.A) do move.x -= 1
	if rl.IsKeyDown(.D) do move.x += 1
	if rl.IsKeyDown(.W) do move.y -= 1
	if rl.IsKeyDown(.S) do move.y += 1

	return {
		move = linalg.normalize0(move),
		aim = rl.GetMousePosition(),
		shoot = rl.IsMouseButtonDown(.LEFT),
	}
}

// >---------------------------------------------------------------------- Setup

setup :: proc(w: ^World) {
	ecs.register_part(w, .Position, Position)
	ecs.register_part(w, .Velocity, Velocity)
	ecs.register_part(w, .Shape, Shape)
	ecs.register_part(w, .Spin, Spin)
	ecs.register_part(w, .Orbiter, Orbiter)
	ecs.register_part(w, .Seek, Seek)
	ecs.register_part(w, .Gun, Gun)
	ecs.register_part(w, .Health, Health)
	ecs.register_part(w, .Lifetime, Lifetime)
	ecs.register_part(w, .Flash, Flash)
	ecs.register_part(w, .Points, Points)
	ecs.register_part(w, .Player, Player)
	ecs.register_part(w, .Enemy, Enemy)
	ecs.register_part(w, .Bullet, Bullet)
	ecs.register_part(w, .Shield, Shield)

	ecs.register_stash(w, .Time, Time)
	ecs.register_stash(w, .Input, Input)
	ecs.register_stash(w, .Spawner, Spawner)
	ecs.register_stash(w, .Score, Score)
	ecs.register_stash(w, .Game, Game)
	ecs.register_stash(w, .Hud, Hud)

	ecs.register_hierarchy(w, .Orbit)

	// Hits are found by watching Health writes, and the HUD by watching the score.
	ecs.register_dirty(w, .Health)
	ecs.register_dirty(w, .Score)

	// Each system declares what it reads and writes. Conflicting systems run in schedule order,
	// and a system touching anything it didn't declare asserts.

	// Spawning. New things only get their parts at the apply below.
	ecs.world_schedule(w, system_spawn, "spawn", {.Time}, {.Spawner})
	ecs.world_schedule(
		w,
		system_player,
		"player",
		{.Time, .Input, .Player, .Position},
		{.Velocity, .Gun},
	)
	ecs.world_schedule_apply(w, "apply_spawns")
	ecs.world_schedule_exclusive(w, system_sync, "sync")

	// Movement.
	ecs.world_schedule(w, system_seek, "seek", {.Player, .Seek, .Position}, {.Velocity})
	ecs.world_schedule(w, system_move, "move", {.Time, .Velocity}, {.Position})
	ecs.world_schedule(w, system_confine, "confine", {.Player, .Shape}, {.Position})
	ecs.world_schedule(w, system_spin, "spin", {.Time}, {.Spin, .Orbiter})
	ecs.world_schedule(w, system_orbit, "orbit", {.Orbit, .Orbiter}, {.Position})


	// Fighting. Kills are recorded and land at the apply.
	ecs.world_schedule(
		w,
		system_collide,
		"collide",
		{.Position, .Shape, .Flash, .Player, .Enemy, .Bullet, .Shield},
		{.Health, .Game},
	)
	ecs.world_schedule(w, system_expire, "expire", {.Time}, {.Lifetime})
	ecs.world_schedule(w, system_reap, "reap", {.Health, .Points}, {.Score})
	ecs.world_schedule_apply(w, "apply_deaths")

	// Feedback and drawing.
	ecs.world_schedule(w, system_flash, "flash", {.Time, .Health}, {.Flash})
	ecs.world_schedule(w, system_draw, "draw", {.Position, .Shape, .Spin, .Flash}, {})
	ecs.world_schedule(w, system_hud, "hud", {.Score, .Game}, {.Hud})
}

seed :: proc(w: ^World) {
	player := ecs.spawn(w)
	ecs.set_now(w, player, .Position, Position{WIDTH / 2, HEIGHT / 2})
	ecs.set_now(w, player, .Velocity, Velocity{})
	ecs.set_now(w, player, .Shape, Shape{4, 18, rl.SKYBLUE})
	ecs.set_now(w, player, .Spin, Spin{45, 0})
	ecs.set_now(w, player, .Gun, Gun{})
	ecs.add_now(w, player, .Player)

	for i in 0 ..< 3 {
		shield := ecs.spawn(w)
		ecs.set_now(w, shield, .Position, Position{})
		ecs.set_now(w, shield, .Shape, Shape{3, 10, rl.GOLD})
		ecs.set_now(w, shield, .Spin, Spin{0, 360})
		ecs.set_now(w, shield, .Orbiter, Orbiter{f32(i) * math.TAU / 3, 52, 3})
		ecs.add_now(w, shield, .Shield)
		ecs.attach_now(w, .Orbit, shield, player)
	}
}

// >-------------------------------------------------------------------- Systems

// Spawns an enemy at the edge every so often, faster as time goes on. Every fourth is a carrier
// with minions orbiting it.
system_spawn :: proc(stuff: Stuff) {
	time := ecs.get_stash(stuff, .Time, Time)
	spawner := ecs.write_stash(stuff, .Spawner, Spawner)

	spawner.timer -= time.delta
	if spawner.timer > 0 do return
	spawner.timer = max(1.2 - time.elapsed * 0.01, 0.3)
	spawner.count += 1

	pos := random_edge()
	enemy := ecs.spawn(stuff)
	ecs.set_later(stuff, enemy, .Position, pos)
	ecs.set_later(stuff, enemy, .Velocity, Velocity{})
	ecs.set_later(stuff, enemy, .Spin, Spin{0, rand.float32_range(-180, 180)})
	ecs.add_later(stuff, enemy, .Enemy)

	if spawner.count % 4 != 0 {
		ecs.set_later(stuff, enemy, .Shape, Shape{3, 14, rl.RED})
		ecs.set_later(stuff, enemy, .Seek, Seek{110})
		ecs.set_later(stuff, enemy, .Health, Health{3})
		ecs.set_later(stuff, enemy, .Points, Points{10})
		return
	}

	ecs.set_later(stuff, enemy, .Shape, Shape{6, 24, rl.MAGENTA})
	ecs.set_later(stuff, enemy, .Seek, Seek{55})
	ecs.set_later(stuff, enemy, .Health, Health{10})
	ecs.set_later(stuff, enemy, .Points, Points{50})

	for i in 0 ..< 4 {
		minion := ecs.spawn(stuff)
		ecs.set_later(stuff, minion, .Position, pos)
		ecs.set_later(stuff, minion, .Shape, Shape{3, 9, rl.PINK})
		ecs.set_later(stuff, minion, .Spin, Spin{0, 240})
		ecs.set_later(stuff, minion, .Orbiter, Orbiter{f32(i) * math.TAU / 4, 46, -1.5})
		ecs.set_later(stuff, minion, .Health, Health{1})
		ecs.set_later(stuff, minion, .Points, Points{5})
		ecs.add_later(stuff, minion, .Enemy)
		ecs.attach_later(stuff, .Orbit, minion, enemy)
	}
}

// Steers the player and fires bullets towards the mouse.
system_player :: proc(stuff: Stuff) {
	time := ecs.get_stash(stuff, .Time, Time)
	input := ecs.get_stash(stuff, .Input, Input)

	query := ecs.query_make(stuff, {.Player, .Position, .Velocity, .Gun}, {})
	for _ in ecs.query_iter(&query) {
		ecs.write_part(&query, .Velocity, Velocity)^ = Velocity(input.move * 280)

		gun := ecs.write_part(&query, .Gun, Gun)
		gun.cooldown -= time.delta
		if !input.shoot || gun.cooldown > 0 do continue
		gun.cooldown = 0.12

		pos := ecs.get_part(&query, .Position, Position)
		dir := linalg.normalize0(input.aim - Vec2(pos))
		if dir == {} do continue

		bullet := ecs.spawn(stuff)
		ecs.set_later(stuff, bullet, .Position, pos)
		ecs.set_later(stuff, bullet, .Velocity, Velocity(dir * 640))
		ecs.set_later(stuff, bullet, .Shape, Shape{4, 4, rl.RAYWHITE})
		ecs.set_later(stuff, bullet, .Lifetime, Lifetime{1.5})
		ecs.add_later(stuff, bullet, .Bullet)
	}
}

// Exclusive, so it gets the whole world to itself. Brings the hierarchy order up to date with
// this frame's attaches and kills, and drops the dirty marks of the last frame. It runs right
// after the spawns land, so the Health they set doesn't count as a hit.
system_sync :: proc(stuff: Stuff) {
	ecs.world_rebuild_hierarchies(stuff.world)
	ecs.clear_dirties(stuff.world)
}

system_seek :: proc(stuff: Stuff) {
	players := ecs.query_make(stuff, {.Player, .Position}, {})
	if _, ok := ecs.query_iter(&players); !ok do return
	target := Vec2(ecs.get_part(&players, .Position, Position))

	query := ecs.query_make(stuff, {.Seek, .Position, .Velocity}, {})
	for _ in ecs.query_iter(&query) {
		pos := Vec2(ecs.get_part(&query, .Position, Position))
		speed := ecs.get_part(&query, .Seek, Seek).speed
		ecs.write_part(&query, .Velocity, Velocity)^ = Velocity(
			linalg.normalize0(target - pos) * speed,
		)
	}
}

system_move :: proc(stuff: Stuff) {
	dt := ecs.get_stash(stuff, .Time, Time).delta

	query := ecs.query_make(stuff, {.Position, .Velocity}, {})
	for _ in ecs.query_iter(&query) {
		vel := ecs.get_part(&query, .Velocity, Velocity)
		ecs.write_part(&query, .Position, Position)^ += Position(vel * dt)
	}
}

// Keeps the player on screen. Writes Position like move, so it always runs after it.
system_confine :: proc(stuff: Stuff) {
	query := ecs.query_make(stuff, {.Player, .Position, .Shape}, {})
	for _ in ecs.query_iter(&query) {
		r := ecs.get_part(&query, .Shape, Shape).radius
		pos := ecs.write_part(&query, .Position, Position)
		pos^ = {math.clamp(pos.x, r, WIDTH - r), math.clamp(pos.y, r, HEIGHT - r)}
	}
}

// Shares nothing with seek, move or confine, so the scheduler is free to run it alongside them.
system_spin :: proc(stuff: Stuff) {
	dt := ecs.get_stash(stuff, .Time, Time).delta

	spins := ecs.query_make(stuff, {.Spin}, {})
	for _ in ecs.query_iter(&spins) {
		spin := ecs.write_part(&spins, .Spin, Spin)
		spin.angle += spin.speed * dt
	}

	orbiters := ecs.query_make(stuff, {.Orbiter}, {})
	for _ in ecs.query_iter(&orbiters) {
		orbiter := ecs.write_part(&orbiters, .Orbiter, Orbiter)
		orbiter.angle += orbiter.speed * dt
	}
}

// Places every orbiter around its parent. The hierarchy query walks parents before children, so
// a parent's position is final by the time its children read it.
system_orbit :: proc(stuff: Stuff) {
	query := ecs.hierarchy_query_make(stuff, .Orbit, {.Position, .Orbiter}, {})
	for _ in ecs.hierarchy_query_iter(&query) {
		center := ecs.hierarchy_query_get_parent_part(&query, .Position, Position) or_continue
		orbiter := ecs.get_part(&query, .Orbiter, Orbiter)
		offset := Vec2{math.cos(orbiter.angle), math.sin(orbiter.angle)} * orbiter.radius
		ecs.write_part(&query, .Position, Position)^ = center + Position(offset)
	}
}

// Bullets and shields hurt enemies, enemies end the game. Writing Health marks it dirty, which is
// all system_flash needs to find the hits.
system_collide :: proc(stuff: Stuff) {
	enemies := ecs.query_make(stuff, {.Enemy, .Position, .Shape, .Health}, {})

	bullets := ecs.query_make(stuff, {.Bullet, .Position, .Shape}, {})
	for bullet in ecs.query_iter(&bullets) {
		ecs.query_refresh(&enemies)
		for _ in ecs.query_iter(&enemies) {
			if !touches(&bullets, &enemies) do continue

			ecs.write_part(&enemies, .Health, Health).value -= 1
			ecs.kill_later(stuff, bullet)
			break
		}
	}

	shields := ecs.query_make(stuff, {.Shield, .Position, .Shape}, {})
	for _ in ecs.query_iter(&shields) {
		ecs.query_refresh(&enemies)
		for _ in ecs.query_iter(&enemies) {
			if ecs.has(&enemies, .Flash) || !touches(&shields, &enemies) do continue
			ecs.write_part(&enemies, .Health, Health).value -= 1
		}
	}

	players := ecs.query_make(stuff, {.Player, .Position, .Shape}, {})
	for _ in ecs.query_iter(&players) {
		ecs.query_refresh(&enemies)
		for _ in ecs.query_iter(&enemies) {
			if touches(&players, &enemies) do ecs.write_stash(stuff, .Game, Game).over = true
		}
	}
}

touches :: proc(a, b: ^ecs.Query(Kind)) -> bool {
	a_pos := ecs.get_part(a, .Position, Position)
	b_pos := ecs.get_part(b, .Position, Position)
	reach := ecs.get_part(a, .Shape, Shape).radius + ecs.get_part(b, .Shape, Shape).radius
	return linalg.length(Vec2(a_pos - b_pos)) < reach * 0.8
}

system_expire :: proc(stuff: Stuff) {
	dt := ecs.get_stash(stuff, .Time, Time).delta

	query := ecs.query_make(stuff, {.Lifetime}, {})
	for thing in ecs.query_iter(&query) {
		lifetime := ecs.write_part(&query, .Lifetime, Lifetime)
		lifetime.left -= dt
		if lifetime.left <= 0 do ecs.kill_later(stuff, thing)
	}
}

// Kills whatever ran out of health, together with everything orbiting it.
system_reap :: proc(stuff: Stuff) {
	query := ecs.query_make(stuff, {.Health, .Points}, {})
	for thing in ecs.query_iter(&query) {
		if ecs.get_part(&query, .Health, Health).value > 0 do continue

		ecs.write_stash(stuff, .Score, Score).value += ecs.get_part(&query, .Points, Points).value
		ecs.kill_tree_later(stuff, .Orbit, thing)
	}
}

// Flashes everything whose Health was written this frame, then fades the flashes out.
system_flash :: proc(stuff: Stuff) {
	dt := ecs.get_stash(stuff, .Time, Time).delta

	query := ecs.query_make(stuff, {.Flash}, {})
	for thing in ecs.query_iter(&query) {
		flash := ecs.write_part(&query, .Flash, Flash)
		flash.left -= dt
		if flash.left <= 0 do ecs.remove_later(stuff, thing, .Flash)
	}

	// Things killed at the last apply are skipped, the iterator only yields live ones.
	hits := ecs.iter_dirty(stuff, .Health)
	for thing in ecs.dirty_iter(&hits) {
		ecs.set_later(stuff, thing, .Flash, Flash{0.15})
	}
}

system_draw :: proc(stuff: Stuff) {
	query := ecs.query_make(stuff, {.Position, .Shape}, {})
	for _ in ecs.query_iter(&query) {
		pos := ecs.get_part(&query, .Position, Position)
		shape := ecs.get_part(&query, .Shape, Shape)

		angle: f32
		if ecs.has(&query, .Spin) do angle = ecs.get_part(&query, .Spin, Spin).angle

		color := shape.color
		if ecs.has(&query, .Flash) do color = rl.WHITE

		rl.DrawPoly(rl.Vector2(pos), i32(shape.sides), shape.radius, angle, color)
	}
}

system_hud :: proc(stuff: Stuff) {
	hud := ecs.write_stash(stuff, .Hud, Hud)

	// The score changes now and then, so only format it when it was written. The text is empty
	// after a reset, which zeroes the stashes without writing them.
	if ecs.is_dirty(stuff, .Score) || hud.text[0] == 0 {
		hud.text = {}
		fmt.bprintf(
			hud.text[:len(hud.text) - 1],
			"Score %v",
			ecs.get_stash(stuff, .Score, Score).value,
		)
	}
	rl.DrawText(cstring(&hud.text[0]), 16, 16, 24, rl.RAYWHITE)

	// The thing count changes every frame, so there's nothing to cache.
	alive := fmt.ctprintf("%v things", ecs.count_alive(stuff))
	rl.DrawText(alive, 16, 44, 16, rl.GRAY)

	if ecs.get_stash(stuff, .Game, Game).over {
		text: cstring = "Game over, press R to restart"
		rl.DrawText(text, (WIDTH - rl.MeasureText(text, 32)) / 2, HEIGHT / 2 - 16, 32, rl.RAYWHITE)
	}
}

// >-------------------------------------------------------------------- Helpers

random_edge :: proc() -> Position {
	t := rand.float32()
	switch rand.int_max(4) {
	case 0:
		return {t * WIDTH, -30}
	case 1:
		return {t * WIDTH, HEIGHT + 30}
	case 2:
		return {-30, t * HEIGHT}
	case:
		return {WIDTH + 30, t * HEIGHT}
	}
}
