package bench

import ecs "../../ecs"

// Flat cases, see README.md.

// >------------------------------------------------------------------ Lifecycle

spawn_case :: proc(s: ^Sampler, n: int, $parts: bit_set[Kind]) -> f64 {
	w: World
	make_world(&w, n)
	defer ecs.world_destroy(&w)

	for timed(s, n) do spawn(&w, n, parts)

	return parts == {} ? count_alive(&w) : sum_x(&w, .A)
}

kill :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)

	for timed(s, n) {
		for t in things do ecs.kill(&w, t)
	}

	return count_alive(&w)
}

kill_later :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)

	cmds: ecs.Commands(Kind)
	ecs.commands_init(&cmds)
	defer ecs.commands_destroy(&cmds)

	for timed(s, n) {
		for t in things do ecs.kill(&cmds, t)
		ecs.apply(&w, &cmds)
		ecs.commands_reset(&cmds)
	}

	return count_alive(&w)
}

// >------------------------------------------------------------------ Structure

add_tag :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)

	for timed(s, n) {
		for t in things do ecs.set_part(&w, t, .Tag)
	}

	return f64(ecs.count_parts(&w, .Tag))
}

add_tag_later :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)

	cmds: ecs.Commands(Kind)
	ecs.commands_init(&cmds)
	defer ecs.commands_destroy(&cmds)

	for timed(s, n) {
		for t in things do ecs.set_part(&cmds, t, .Tag)
		ecs.apply(&w, &cmds)
		ecs.commands_reset(&cmds)
	}

	return f64(ecs.count_parts(&w, .Tag))
}

remove_tag :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)
	for t in things do ecs.set_part(&w, t, .Tag)

	for timed(s, n) {
		for t in things do ecs.remove_part(&w, t, .Tag)
	}

	return f64(ecs.count_parts(&w, .Tag))
}

add_d :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_world(&w, n)
	defer ecs.world_destroy(&w)
	spawn(&w, n, {.A, .B, .C})

	for timed(s, n) {
		for t in things do ecs.set_part(&w, t, .D, PART)
	}

	return sum_x(&w, .D)
}

remove_d :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)

	for timed(s, n) {
		for t in things do ecs.remove_part(&w, t, .D)
	}

	return f64(ecs.count_parts(&w, .D))
}

// >-------------------------------------------------------------------- Queries

query :: proc(handle: $H, $include: bit_set[Kind], exclude: bit_set[Kind] = {}) {
	q := ecs.query_make(handle, include, exclude)
	for _ in ecs.iter(&q) {
		a := ecs.write_part(&q, .A, Part)
		x: f32 = 1
		when .B in include do x += ecs.get_part(&q, .B, Part).x
		when .C in include do x += ecs.get_part(&q, .C, Part).x
		when .D in include do x += ecs.get_part(&q, .D, Part).x
		a.x += x
	}
}

uniform :: proc(s: ^Sampler, n: int, $include: bit_set[Kind]) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)

	for repeated(s, n) do query(&w, include)

	return sum_x(&w, .A)
}

exclude :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)
	for i := 0; i < n; i += 2 do ecs.set_part(&w, things[i], .Tag)

	for repeated(s, n) do query(&w, {.A, .B}, {.Tag})

	return sum_x(&w, .A)
}

sparse :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_sparse(&w, n, 100)
	defer ecs.world_destroy(&w)

	for repeated(s, n) do query(&w, {.A, .B})

	return sum_x(&w, .A)
}

fragmented :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_fragmented(&w, n)
	defer ecs.world_destroy(&w)

	for repeated(s, n) do query(&w, {.A, .B})

	return sum_x(&w, .A)
}

system :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)
	update :: proc(stuff: Stuff) {query(stuff, {.A, .B})}
	ecs.world_schedule(&w, update, "update", {.B}, {.A})

	for repeated(s, n) do ecs.world_run_sync(&w)

	return sum_x(&w, .A)
}

baseline :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)

	for repeated(s, n) {
		for &a in ecs.write_parts(&w, .A, Part) do a.x += 1
	}

	return sum_x(&w, .A)
}

// >--------------------------------------------------------------------- Access

get_1 :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)

	sum: f64
	for repeated(s, n) {
		for j in 0 ..< n {
			a, _ := ecs.get_part(&w, things[perm[j]], .A, Part)
			sum += f64(a.x)
		}
	}

	return sum
}

get_4 :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)

	sum: f64
	for repeated(s, n) {
		for j in 0 ..< n {
			t := things[perm[j]]
			a, _ := ecs.get_part(&w, t, .A, Part)
			b, _ := ecs.get_part(&w, t, .B, Part)
			c, _ := ecs.get_part(&w, t, .C, Part)
			d, _ := ecs.get_part(&w, t, .D, Part)
			sum += f64(a.x + b.x + c.x + d.x)
		}
	}

	return sum
}

write_1 :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)

	for repeated(s, n) {
		for j in 0 ..< n do ecs.write_part(&w, things[perm[j]], .A, Part).x += 1
	}

	return sum_x(&w, .A)
}

has :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_sparse(&w, n, 500)
	defer ecs.world_destroy(&w)

	count: f64
	for repeated(s, n) {
		for j in 0 ..< n do if ecs.has_part(&w, things[perm[j]], .B) do count += 1
	}

	return count
}

alive :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)
	for i := 0; i < n; i += 2 do ecs.kill(&w, things[i])

	count: f64
	for repeated(s, n) {
		for j in 0 ..< n do if ecs.is_alive(&w, things[perm[j]]) do count += 1
	}

	return count
}

// >---------------------------------------------------------------------- Churn

FRAMES :: 100

// Kills 1% of the entities, respawns them with A–D, runs the A,B query.
churn_frame :: proc(w: ^World, n, frame: int) {
	per := n / FRAMES
	first := frame * per

	for j in first ..< first + per do ecs.kill(w, things[perm[j]])

	for j in first ..< first + per {
		t := ecs.spawn(w)
		ecs.set_part(w, t, .A, PART)
		ecs.set_part(w, t, .B, PART)
		ecs.set_part(w, t, .C, PART)
		ecs.set_part(w, t, .D, PART)
		things[perm[j]] = t
	}

	query(w, {.A, .B})
}

churn :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)

	for timed(s, FRAMES) {
		for frame in 0 ..< FRAMES do churn_frame(&w, n, frame)
	}

	return sum_x(&w, .A)
}

churn_after :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)
	for frame in 0 ..< FRAMES do churn_frame(&w, n, frame)

	for repeated(s, n) do query(&w, {.A, .B, .C, .D})

	return sum_x(&w, .A)
}

// Each frame tags a window of 10% of the entities and untags the previous window, then runs the
// A,B query without Tag.
churn_tag :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_full(&w, n)
	defer ecs.world_destroy(&w)
	per := n / 10

	for timed(s, FRAMES) {
		for frame in 0 ..< FRAMES {
			first := frame % 10 * per
			last := (frame + 9) % 10 * per
			if frame > 0 {
				for j in last ..< last + per do ecs.remove_part(&w, things[perm[j]], .Tag)
			}
			for j in first ..< first + per do ecs.set_part(&w, things[perm[j]], .Tag)

			query(&w, {.A, .B}, {.Tag})
		}
	}

	return sum_x(&w, .A)
}

// >---------------------------------------------------------------------- Cases

flat_cases := []Case {
	{"lifecycle", "spawn.0", proc(s: ^Sampler, n: int) -> f64 {return spawn_case(s, n, {})}},
	{
		"lifecycle",
		"spawn.4",
		proc(s: ^Sampler, n: int) -> f64 {return spawn_case(s, n, {.A, .B, .C, .D})},
	},
	{"lifecycle", "kill", kill},
	{"lifecycle", "kill.later", kill_later},
	{"structure", "add.tag", add_tag},
	{"structure", "add.tag.later", add_tag_later},
	{"structure", "remove.tag", remove_tag},
	{"structure", "add.D", add_d},
	{"structure", "remove.D", remove_d},
	{"query", "uniform.1", proc(s: ^Sampler, n: int) -> f64 {return uniform(s, n, {.A})}},
	{"query", "uniform.2", proc(s: ^Sampler, n: int) -> f64 {return uniform(s, n, {.A, .B})}},
	{
		"query",
		"uniform.4",
		proc(s: ^Sampler, n: int) -> f64 {return uniform(s, n, {.A, .B, .C, .D})},
	},
	{"query", "exclude", exclude},
	{"query", "sparse", sparse},
	{"query", "fragmented", fragmented},
	{"query", "system", system},
	{"query", "baseline", baseline},
	{"access", "get.1", get_1},
	{"access", "get.4", get_4},
	{"access", "write.1", write_1},
	{"access", "has", has},
	{"access", "alive", alive},
	{"churn", "frames", churn},
	{"churn", "after", churn_after},
	{"churn", "tag", churn_tag},
}
