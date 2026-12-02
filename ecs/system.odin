package ecs

import "base:intrinsics"
import "core:fmt"
import "core:mem"

// >-------------------------------------------------------- Constants and Types

/*
The kinds something may read and write, under a name for assert messages. Writing a kind implies
reading it. Systems declare one when scheduled; it orders them and limits the Stuff they get.
*/
Access :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	name:   string,
	reads:  bit_set[K],
	writes: bit_set[K],
}

/* A scheduled system, with its access. */
System_Info :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	system:       proc(stuff: Stuff(K)),
	using access: Access(K),
}

/*
Holds the systems in schedule order, plus the dependency graph that decides the order they run
in. It has room for `capacity` systems, allocated up front.
*/
System_Pool :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	systems:   []System_Info(K),
	count:     int,
	graph:     System_Graph,
	capacity:  int,
	allocator: mem.Allocator,
}

/*
The dependencies between the scheduled systems. A system depends on every earlier system it
conflicts with: `adj_matrix[i * capacity + j]` means `j` waits for `i`. `pending_count` counts
down during a run, and `ready` holds the systems whose turn has come.
*/
System_Graph :: struct {
	adj_matrix:       []bool,
	dependency_count: []int,
	pending_count:    []int,
	ready:            []int,
	capacity:         int,
	system_count:     int,
	allocator:        mem.Allocator,
}

// >---------------------------------------------------------------- System_Info

/* Checks whether the systems conflict: one writes a kind the other reads or writes. */
system_info_conflicts :: proc(a, b: ^System_Info($K)) -> bool {
	return a.writes & b.writes != {} || a.writes & b.reads != {} || a.reads & b.writes != {}
}

// >---------------------------------------------------------------- System_Pool

/*
Initializes the pool with room for `capacity` systems and their graph, allocated up front with
`allocator`.

Asserts:
- `capacity` is greater than 0.
*/
system_pool_init :: proc(
	pool: ^System_Pool($K),
	capacity: int = SYSTEM_POOL_DEFAULT_CAPACITY,
	allocator: mem.Allocator = context.allocator,
) {
	fmt.assertf(capacity > 0, "System pool capacity has to be greater than 0, got %v.", capacity)

	systems, err := make([]System_Info(K), capacity, allocator)
	if err != nil do panic("Failed to allocate memory for system pool.")

	pool^ = System_Pool(K) {
		systems   = systems,
		capacity  = capacity,
		allocator = allocator,
	}
	system_graph_init(&pool.graph, capacity, allocator)
}

/* Frees the pool with the allocator it was initialized with and zeroes it. */
system_pool_destroy :: proc(pool: ^System_Pool($K)) {
	delete(pool.systems, pool.allocator)
	system_graph_destroy(&pool.graph)
	pool^ = System_Pool(K){}
}

/* Unschedules every system and clears the graph. */
system_pool_reset :: proc(pool: ^System_Pool($K)) {
	pool.count = 0
	system_graph_reset(&pool.graph)
}

/*
Schedules the system under `name`, declaring the kinds it reads and writes. Of two conflicting
systems, the one scheduled first runs first. The graph is stale until `system_pool_build_graph`.

Asserts:
- `system` is not nil.
- `name` is not empty.
- the pool has fewer systems than its capacity.
*/
system_pool_schedule :: proc(
	pool: ^System_Pool($K),
	system: proc(stuff: Stuff(K)),
	name: string,
	reads: bit_set[K],
	writes: bit_set[K],
) {
	assert(system != nil, "Cannot schedule a nil system.")
	assert(name != "", "Cannot schedule a system without a name.")
	fmt.assertf(pool.count < pool.capacity, "Cannot schedule more than %v systems.", pool.capacity)

	pool.systems[pool.count] = System_Info(K) {
		system = system,
		access = Access(K){name = name, reads = reads, writes = writes},
	}
	pool.count += 1
}

/* Counts the scheduled systems. */
system_pool_count_systems :: proc(pool: ^System_Pool($K)) -> int {
	return pool.count
}

/*
Gets the scheduled systems, in schedule order.

The slice is valid until the pool is destroyed. Scheduling and resetting change its contents.
*/
system_pool_get_systems :: proc(pool: ^System_Pool($K)) -> []System_Info(K) {
	return pool.systems[:pool.count]
}

/*
Builds the dependency graph from the scheduled systems. Call it after scheduling and before
running.
*/
system_pool_build_graph :: proc(pool: ^System_Pool($K)) {
	system_graph_build(&pool.graph, system_pool_get_systems(pool))
}

/*
Runs every system once on this thread. A system runs only after every earlier system it
conflicts with, and gets a stuff for the world of `stuff`, limited to its access.

Returns the number of systems that ran.

Asserts:
- the graph was built after the systems last changed.
*/
system_pool_run_sync :: proc(pool: ^System_Pool($K), stuff: Stuff(K)) -> int {
	graph := &pool.graph
	systems := system_pool_get_systems(pool)

	n := len(systems)
	fmt.assertf(
		graph.system_count == n,
		"System graph is stale, it was built for %v systems but there are %v.",
		graph.system_count,
		n,
	)

	ran := 0
	ready_count := 0
	for i in 0 ..< n do if graph.pending_count[i] == 0 {
		graph.ready[ready_count] = i
		ready_count += 1
	}

	for ready_count > 0 {
		ready_count -= 1
		i := graph.ready[ready_count]
		systems[i].system(stuff_make_restricted(stuff.world, systems[i].access))
		ran += 1

		for j in i + 1 ..< n do if graph.adj_matrix[i * graph.capacity + j] {
			graph.pending_count[j] -= 1
			if graph.pending_count[j] == 0 {
				graph.ready[ready_count] = j
				ready_count += 1
			}
		}
	}

	fmt.assertf(ran == n, "Not all systems ran. Ran %v out of %v.", ran, n)
	system_graph_refresh(graph)

	return ran
}

// >--------------------------------------------------------------- System_Graph

/*
Initializes the graph with room for `capacity` systems, allocated up front with `allocator`.

Asserts:
- `capacity` is greater than 0.
*/
system_graph_init :: proc(
	graph: ^System_Graph,
	capacity: int,
	allocator: mem.Allocator = context.allocator,
) {
	fmt.assertf(capacity > 0, "System graph capacity has to be greater than 0, got %v.", capacity)

	adj_matrix, adj_err := make([]bool, capacity * capacity, allocator)
	if adj_err != nil do panic("Failed to allocate memory for system graph.")

	dependency_count, dependency_err := make([]int, capacity, allocator)
	if dependency_err != nil do panic("Failed to allocate memory for system graph.")

	pending_count, pending_err := make([]int, capacity, allocator)
	if pending_err != nil do panic("Failed to allocate memory for system graph.")

	ready, ready_err := make([]int, capacity, allocator)
	if ready_err != nil do panic("Failed to allocate memory for system graph.")

	graph^ = System_Graph {
		adj_matrix       = adj_matrix,
		dependency_count = dependency_count,
		pending_count    = pending_count,
		ready            = ready,
		capacity         = capacity,
		system_count     = 0,
		allocator        = allocator,
	}
}

/* Frees the graph with the allocator it was initialized with and zeroes it. */
system_graph_destroy :: proc(graph: ^System_Graph) {
	delete(graph.adj_matrix, graph.allocator)
	delete(graph.dependency_count, graph.allocator)
	delete(graph.pending_count, graph.allocator)
	delete(graph.ready, graph.allocator)
	graph^ = System_Graph{}
}

/*
Builds the graph from the systems, in schedule order. Each system depends on every
earlier one it conflicts with.

Asserts:
- there are no more systems than the graph capacity.
*/
system_graph_build :: proc(graph: ^System_Graph, systems: []System_Info($K)) {
	n := len(systems)
	fmt.assertf(
		n <= graph.capacity,
		"System graph has room for %v systems, got %v.",
		graph.capacity,
		n,
	)

	system_graph_reset(graph)

	for i in 0 ..< n {
		for j in i + 1 ..< n {
			if system_info_conflicts(&systems[i], &systems[j]) {
				graph.adj_matrix[i * graph.capacity + j] = true
				graph.dependency_count[j] += 1
			}
		}
	}

	graph.system_count = n
	system_graph_refresh(graph)
}

/* Clears the graph, leaving it built for no systems. */
system_graph_reset :: proc(graph: ^System_Graph) {
	mem.zero_slice(graph.adj_matrix)
	mem.zero_slice(graph.dependency_count)
	mem.zero_slice(graph.pending_count)
	graph.system_count = 0
}

/* Resets the pending counts so the systems can run again. */
system_graph_refresh :: proc(graph: ^System_Graph) {
	copy(graph.pending_count, graph.dependency_count)
}
