package bench

import ecs "../../ecs"

// >-------------------------------------------------------------------- Helpers

attach_all :: proc(w: ^World, n: int) {
	for i in 1 ..< n do ecs.attach_now(w, .Transform, things[i], things[parent_of(i)])
}

propagate :: proc(w: ^World) {
	q := ecs.hierarchy_query_make(ecs.stuff_make_unrestricted(w), .Transform, {.Local, .Global}, {})
	for _ in ecs.hierarchy_query_iter(&q) {
		local := ecs.get_part(&q, .Local, Vec2)
		global := ecs.write_part(&q, .Global, Vec2)
		parent, has_parent := ecs.hierarchy_query_get_parent_part(&q, .Global, Vec2)
		global^ = has_parent ? Vec2{parent.x + local.x, parent.y + local.y} : local
	}
}

make_nodes :: proc(w: ^World, n: int) {
	make_world(w, n, hierarchy = true)
	spawn(w, n, {.Local, .Global})
}

make_tree :: proc(w: ^World, n: int) {
	make_nodes(w, n)
	attach_all(w, n)
	ecs.world_rebuild_hierarchy(w, .Transform)
}

global_sum :: proc(w: ^World) -> f64 {
	sum: f64
	for g in ecs.get_parts(w, .Global, Vec2) do sum += f64(g.x + g.y)
	return sum
}

count_children :: proc(w: ^World) -> f64 {
	count: f64
	for t in things {
		if ecs.is_alive(w, t) && ecs.get_parent(w, .Transform, t) != ecs.THING_NIL do count += 1
	}
	return count
}

// >---------------------------------------------------------------------- Cases

// attach and reparent time the rebuild too: oecs needs it before ordered iteration, while flecs
// keeps its order up to date as it goes.

attach_case :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_nodes(&w, n)
	defer ecs.world_destroy(&w)

	for timed(s, n - 1) {
		attach_all(&w, n)
		ecs.world_rebuild_hierarchy(&w, .Transform)
	}

	return count_children(&w)
}

propagate_case :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_tree(&w, n)
	defer ecs.world_destroy(&w)

	for repeated(s, n) do propagate(&w)

	return global_sum(&w)
}

parent_case :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_tree(&w, n)
	defer ecs.world_destroy(&w)

	count: f64
	for repeated(s, n) {
		for j in 0 ..< n {
			if ecs.get_parent(&w, .Transform, things[perm[j]]) != ecs.THING_NIL do count += 1
		}
	}

	return count
}

children_case :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_tree(&w, n)
	defer ecs.world_destroy(&w)

	count: f64
	for repeated(s, n) {
		for t in things {
			children := ecs.iter_children(&w, .Transform, t)
			for _ in ecs.hierarchy_children_iter(&children) do count += 1
		}
	}

	return count
}

reparent_case :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_tree(&w, n)
	defer ecs.world_destroy(&w)
	propagate(&w)

	for timed(s, n / 10) {
		for j in 0 ..< n / 10 {
			if c := perm[j]; c > 0 do ecs.attach_now(&w, .Transform, things[c], things[0])
		}
		ecs.world_rebuild_hierarchy(&w, .Transform)
	}

	propagate(&w)
	return global_sum(&w)
}

kill_whole_case :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_tree(&w, n)
	defer ecs.world_destroy(&w)

	for timed(s, n) do ecs.kill_tree_now(&w, .Transform, things[0])

	return count_alive(&w)
}

kill_small_case :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_tree(&w, n)
	defer ecs.world_destroy(&w)

	for timed(s, n / 100) {
		for j in 0 ..< n / 100 do ecs.kill_tree_now(&w, .Transform, things[perm[j]])
	}

	return count_alive(&w)
}

// Each frame kills the subtrees of N / 10000 entities, replaces each with a fresh leaf under its
// old parent (or the root, if that died too), then rebuilds and propagates.
churn_case :: proc(s: ^Sampler, n: int) -> f64 {
	w: World
	make_tree(&w, n)
	defer ecs.world_destroy(&w)
	propagate(&w)
	per := n / 10000

	for timed(s, FRAMES) {
		for frame in 0 ..< FRAMES {
			for j in frame * per ..< (frame + 1) * per {
				c := perm[j]
				if c == 0 do continue

				if ecs.is_alive(&w, things[c]) do ecs.kill_tree_now(&w, .Transform, things[c])

				parent := things[parent_of(c)]
				if !ecs.is_alive(&w, parent) do parent = things[0]

				t := ecs.spawn(&w)
				ecs.set_now(&w, t, .Local, LOCAL)
				ecs.set_now(&w, t, .Global, Vec2{})
				ecs.attach_now(&w, .Transform, t, parent)
				things[c] = t
			}

			ecs.world_rebuild_hierarchy(&w, .Transform)
			propagate(&w)
		}
	}

	return global_sum(&w)
}

hierarchy_cases := []Case {
	{"hierarchy", "attach", attach_case},
	{"hierarchy", "propagate", propagate_case},
	{"hierarchy", "parent", parent_case},
	{"hierarchy", "children", children_case},
	{"hierarchy", "reparent", reparent_case},
	{"hierarchy", "kill.whole", kill_whole_case},
	{"hierarchy", "kill.small", kill_small_case},
	{"hierarchy", "churn", churn_case},
}
