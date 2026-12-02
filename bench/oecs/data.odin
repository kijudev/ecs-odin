package bench

// >------------------------------------------------------------------ Shuffling

hash :: proc(i: u64) -> u64 {
	i := i
	i += 0x9E3779B97F4A7C15
	i = (i ~ (i >> 30)) * 0xBF58476D1CE4E5B9
	i = (i ~ (i >> 27)) * 0x94D049BB133111EB
	return i ~ (i >> 31)
}

perm: []int

make_perm :: proc(n: int) {
	delete(perm)
	perm = make([]int, n)
	for i in 0 ..< n do perm[i] = i
	for i := n - 1; i > 0; i -= 1 {
		j := int(hash(u64(n) + u64(i)) % u64(i + 1))
		perm[i], perm[j] = perm[j], perm[i]
	}
}

is_sparse :: proc(i, permille: int) -> bool {
	return hash(u64(i)) % 1000 < u64(permille)
}

// >------------------------------------------------------------------ Hierarchy

// A tree with 4 children per node: the parent of i is (i - 1) / 4, and 0 is the only root.
parent_of :: #force_inline proc(i: int) -> int {
	return i == 0 ? -1 : (i - 1) / 4
}
