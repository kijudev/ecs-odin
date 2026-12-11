package ecs

// >---------------------------------------------------------------------- Thing

THING_IDX_BITS :: 20
THING_GEN_BITS :: 12
THING_IDX_COUNT :: 1 << THING_IDX_BITS
THING_GEN_COUNT :: 1 << THING_GEN_BITS
THING_NIL :: Thing{}

THING_POOL_MIN_CAPACITY :: 64
THING_POOL_MAX_CAPACITY :: THING_IDX_COUNT
THING_POOL_DEFAULT_CAPACITY :: 1 << 16

// >----------------------------------------------------------------------- Part

PART_SET_PAGE_BITS :: 14
PART_SET_PAGE_SIZE :: 1 << PART_SET_PAGE_BITS
PART_SET_PAGE_COUNT :: THING_IDX_COUNT / PART_SET_PAGE_SIZE
PART_SET_MAX_CAPACITY :: THING_IDX_COUNT

/* The bits a dense slot takes, enough for PART_SET_MAX_CAPACITY. */
PART_SET_SLOT_BITS :: THING_IDX_BITS

#assert(PART_SET_PAGE_BITS <= THING_IDX_BITS)

// >----------------------------------------------------------------------- Sort

/* The alignment of the key scratch, so the most a sort key can be aligned to. */
SORT_KEYS_ALIGN :: 64

// >------------------------------------------------------------------ Archetype

ARCHETYPE_POOL_MIN_CAPACITY :: THING_POOL_MIN_CAPACITY
ARCHETYPE_POOL_MAX_CAPACITY :: THING_POOL_MAX_CAPACITY
ARCHETYPE_POOL_DEFAULT_CAPACITY :: THING_POOL_DEFAULT_CAPACITY

// >---------------------------------------------------------------------- Stash

STASH_POOL_DEFAULT_CAPACITY :: 1 << 16

// >------------------------------------------------------------------------ Cmd

/* The most bytes of values a buffer holds between resets. */
COMMANDS_MAX_BYTES :: int(max(Cmd_Offset))

/* The largest value `Commands` accept, in bytes. */
COMMANDS_MAX_VALUE_SIZE :: int(max(Cmd_Size))

COMMANDS_DEFAULT_CAPACITY :: 1 << 8
COMMANDS_DEFAULT_BYTES :: 1 << 12

// >--------------------------------------------------------------------- System

SYSTEM_POOL_DEFAULT_CAPACITY :: 64

// >------------------------------------------------------------------ Hierarchy

HIERARCHY_SET_MIN_CAPACITY :: THING_POOL_MIN_CAPACITY
HIERARCHY_SET_MAX_CAPACITY :: THING_POOL_MAX_CAPACITY

/* The deepest a thing can sit in a hierarchy, roots are at depth 0. */
HIERARCHY_MAX_DEPTH :: int(max(Hierarchy_Depth))

/* Where the depth sits in a depth sort key, above the thing idx and the slot. */
@(private)
DEPTH_KEY_DEPTH_SHIFT :: PART_SET_SLOT_BITS + THING_IDX_BITS

#assert(DEPTH_KEY_DEPTH_SHIFT + 8 * size_of(Hierarchy_Depth) <= 64)

// >---------------------------------------------------------------------- Dirty

DIRTY_SET_MIN_CAPACITY :: THING_POOL_MIN_CAPACITY
DIRTY_SET_MAX_CAPACITY :: THING_POOL_MAX_CAPACITY
