package main

import ecs "../ecs"
import "core:fmt"

// >---------------------------------------------------------------------- Kinds

Kind :: enum {
	// Parts
	Position,
	Velocity,
	Health,
	Poisoned,

	// Stashes
	Time,
	Gravity,
}

Kinds :: bit_set[Kind]

// >---------------------------------------------------------------------- Parts

Position :: struct {
	x, y: f32,
}

Velocity :: struct {
	x, y: f32,
}

Health :: struct {
	value: int,
}

Poisoned :: struct {}

// >-------------------------------------------------------------------- Stashes

Time :: struct {
	delta: f32,
	frame: int,
}

Gravity :: struct {
	y: f32,
}

// >------------------------------------------------------------------- Typedefs

World :: ecs.World(Kind)
Stuff :: ecs.Stuff(Kind)

// >----------------------------------------------------------------------- Main

main :: proc() {
	world: World
	ecs.world_init(&world)
	defer ecs.world_destroy(&world)

	setup(&world)
	seed(&world)

	for _ in 0 ..< 5 do ecs.world_run_sync(&world)
}

setup :: proc(w: ^World) {
	ecs.world_register_part(w, .Position, Position)
	ecs.world_register_part(w, .Velocity, Velocity)
	ecs.world_register_part(w, .Health, Health)
	ecs.world_register_part(w, .Poisoned, Poisoned)

	ecs.world_register_stash(w, .Time, Time)
	ecs.world_register_stash(w, .Gravity, Gravity)
	ecs.write_stash(w, .Time, Time).delta = 0.5
	ecs.write_stash(w, .Gravity, Gravity).y = -10

	ecs.world_schedule(w, system_tick, "system_tick", {}, {.Time})
	ecs.world_schedule_apply(w, "apply_tick")

	ecs.world_schedule(w, system_fall, "system_fall", {.Time, .Gravity}, {.Velocity})
	ecs.world_schedule(w, system_move, "system_move", {.Time, .Velocity}, {.Position})
	ecs.world_schedule(w, system_poison, "system_poison", {.Poisoned}, {.Health})
	ecs.world_schedule_apply(w, "apply_update")

	ecs.world_schedule(w, system_reap, "system_reap", {.Health}, {})
	ecs.world_schedule(w, system_report, "system_report", {.Time, .Position, .Health}, {})
	ecs.world_schedule_apply(w, "apply_frame")
}

seed :: proc(w: ^World) {
	ball := ecs.spawn(w)
	ecs.add_now(w, ball, .Position, Position{0, 100})
	ecs.add_now(w, ball, .Velocity, Velocity{2, 0})
	ecs.add_now(w, ball, .Health, Health{10})

	sick := ecs.spawn(w)
	ecs.add_now(w, sick, .Position, Position{5, 5})
	ecs.add_now(w, sick, .Health, Health{3})
	ecs.add_now(w, sick, .Poisoned)
}

// >-------------------------------------------------------------------- Systems

system_tick :: proc(stuff: Stuff) {
	ecs.write_stash(stuff, .Time, Time).frame += 1
}

system_fall :: proc(stuff: Stuff) {
	dt := ecs.get_stash(stuff, .Time, Time).delta
	gravity := ecs.get_stash(stuff, .Gravity, Gravity)

	query := ecs.query_make(stuff, {.Velocity}, {})
	for _ in ecs.iter(&query) {
		vel := ecs.write_part(&query, .Velocity, Velocity)
		vel.y += gravity.y * dt
	}
}

system_move :: proc(stuff: Stuff) {
	dt := ecs.get_stash(stuff, .Time, Time).delta

	query := ecs.query_make(stuff, {.Position, .Velocity}, {})
	for _ in ecs.iter(&query) {
		pos := ecs.write_part(&query, .Position, Position)
		vel := ecs.get_part(&query, .Velocity, Velocity)

		pos.x += vel.x * dt
		pos.y += vel.y * dt
	}
}

system_poison :: proc(stuff: Stuff) {
	query := ecs.query_make(stuff, {.Health, .Poisoned}, {})

	for _ in ecs.iter(&query) {
		ecs.write_part(&query, .Health, Health).value -= 1
	}
}

system_reap :: proc(stuff: Stuff) {
	query := ecs.query_make(stuff, {.Health}, {})
	for thing in ecs.iter(&query) {
		if ecs.get_part(&query, .Health, Health).value <= 0 {
			ecs.kill_later(stuff, thing)
		}
	}
}

system_report :: proc(stuff: Stuff) {
	frame := ecs.get_stash(stuff, .Time, Time).frame
	fmt.printfln("frame %v, %v alive", frame, ecs.count_alive(stuff))

	query := ecs.query_make(stuff, {.Position, .Health}, {})
	for thing in ecs.iter(&query) {
		pos := ecs.get_part(&query, .Position, Position)
		hp := ecs.get_part(&query, .Health, Health)
		fmt.printfln("  thing %v: pos (%.1f, %.1f), hp %v", thing.idx, pos.x, pos.y, hp.value)
	}
}
