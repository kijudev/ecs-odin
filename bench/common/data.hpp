// Parts, shuffles and hierarchy shapes shared by every case. oecs/data.odin mirrors this
// exactly, so the checksums of all libraries can be compared.
#pragma once

#include <cstdint>
#include <numeric>
#include <utility>
#include <vector>

namespace bench {

// >---------------------------------------------------------------------- Parts

// A, B, C and D share a shape but must be distinct types for EnTT and flecs.
template <int I>
struct Part {
    float x = 1, y = 0, z = 0, w = 0;
};

using A = Part<0>;
using B = Part<1>;
using C = Part<2>;
using D = Part<3>;

struct Tag {};

struct Local {
    float x = 1, y = 1;
};

struct Global {
    float x = 0, y = 0;
};

// >------------------------------------------------------------------ Shuffling

// splitmix64 finalizer.
inline uint64_t hash(uint64_t i) {
    i += 0x9E3779B97F4A7C15ull;
    i = (i ^ (i >> 30)) * 0xBF58476D1CE4E5B9ull;
    i = (i ^ (i >> 27)) * 0x94D049BB133111EBull;
    return i ^ (i >> 31);
}

// 0 .. n-1, shuffled. Filled by the harness before the cases of each size run.
inline std::vector<int> perm;

inline void make_perm(int n) {
    perm.resize(n);
    std::iota(perm.begin(), perm.end(), 0);
    for (int i = n - 1; i > 0; i--)
        std::swap(perm[i], perm[hash(uint64_t(n) + i) % (i + 1)]);
}

// Whether entity i is in the `permille` part of a sparse setup.
inline bool is_sparse(int i, int permille) { return hash(i) % 1000 < uint64_t(permille); }

// >------------------------------------------------------------------ Hierarchy

// A tree with 4 children per node: the parent of i is (i - 1) / 4, and 0 is the only root.
inline int parent_of(int i) { return i == 0 ? -1 : (i - 1) / 4; }

} // namespace bench
