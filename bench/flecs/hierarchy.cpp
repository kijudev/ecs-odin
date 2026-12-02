#include "world.hpp"

namespace {

// >-------------------------------------------------------------------- Helpers

// The hierarchy uses the non-fragmenting flecs::Parent rather than ChildOf: ChildOf gives every
// parent its own table, about N / 4 tables for this tree.
void attach(flecs::entity child, flecs::entity parent) { child.set(flecs::Parent{parent}); }

void propagate_one(const Local &local, Global &global, const Global *parent) {
    global = parent ? Global{parent->x + local.x, parent->y + local.y} : Global{local.x, local.y};
}

// The roots first, then the children one depth group at a time. Groups are not iterated in
// depth order on their own, hence the explicit loop.
struct Propagate {
    World &w;
    flecs::query<const Local, Global> roots;
    flecs::query<const Local, Global, const flecs::Parent> children;

    explicit Propagate(World &w)
        : w(w),
          roots(w.query_builder<const Local, Global>().without<flecs::Parent>().build()),
          children(w.query_builder<const Local, Global, const flecs::Parent>()
                       .group_by(flecs::ParentDepth)
                       .build()) {}

    void run() {
        roots.each(
            [](const Local &local, Global &global) { propagate_one(local, global, nullptr); });

        for (uint64_t depth = 1; children.group_info(depth); depth++) {
            children.set_group(depth).each(
                [&](const Local &local, Global &global, const flecs::Parent &parent) {
                    propagate_one(local, global, flecs::entity(w, parent.value).try_get<Global>());
                });
        }
    }
};

void make_nodes(World &w, int n) {
    make_empty(w);
    spawn<Local, Global>(w, n);
}

void attach_all(int n) {
    for (int i = 1; i < n; i++)
        attach(things[i], things[parent_of(i)]);
}

void make_tree(World &w, int n) {
    make_nodes(w, n);
    attach_all(n);
}

double global_sum(World &w) {
    double sum = 0;
    w.each([&](const Global &g) { sum += g.x + g.y; });
    return sum;
}

double count_children() {
    double count = 0;
    for (auto t : things)
        if (t.is_alive())
            count += t.parent() != 0;
    return count;
}

// >---------------------------------------------------------------------- Cases

double attach_case(Sampler &s, int n) {
    World w;
    make_nodes(w, n);

    s.time(n - 1, [&] { attach_all(n); });

    return count_children();
}

double propagate_case(Sampler &s, int n) {
    World w;
    make_tree(w, n);
    Propagate propagate(w);

    s.repeat(n, [&] { propagate.run(); });

    return global_sum(w);
}

double parent_case(Sampler &s, int n) {
    World w;
    make_tree(w, n);

    double count = 0;
    s.repeat(n, [&] {
        for (int j = 0; j < n; j++)
            count += things[perm[j]].parent() != 0;
    });

    return count;
}

double children_case(Sampler &s, int n) {
    World w;
    make_tree(w, n);

    double count = 0;
    s.repeat(n, [&] {
        for (auto t : things)
            t.children([&](flecs::entity) { count += 1; });
    });

    return count;
}

double reparent_case(Sampler &s, int n) {
    World w;
    make_tree(w, n);
    Propagate propagate(w);
    propagate.run(); // As in a running game, so every Global starts fresh.

    s.time(n / 10, [&] {
        for (int j = 0; j < n / 10; j++)
            if (int c = perm[j]; c > 0)
                attach(things[c], things[0]);
    });

    propagate.run();
    return global_sum(w);
}

double kill_whole_case(Sampler &s, int n) {
    World w;
    make_tree(w, n);

    s.time(n, [&] { things[0].destruct(); });

    return count_alive(w);
}

double kill_small_case(Sampler &s, int n) {
    World w;
    make_tree(w, n);

    s.time(n / 100, [&] {
        for (int j = 0; j < n / 100; j++)
            if (things[perm[j]].is_alive())
                things[perm[j]].destruct();
    });

    return count_alive(w);
}

// Each frame kills the subtrees of N / 10000 entities, replaces each with a fresh leaf under its
// old parent (or the root, if that died too), then propagates.
double churn_case(Sampler &s, int n) {
    constexpr int FRAMES = 100;

    World w;
    make_tree(w, n);
    Propagate propagate(w);
    propagate.run();
    int per = n / 10000;

    s.time(FRAMES, [&] {
        for (int frame = 0; frame < FRAMES; frame++) {
            for (int j = frame * per; j < (frame + 1) * per; j++) {
                int c = perm[j];
                if (c == 0)
                    continue;

                if (things[c].is_alive())
                    things[c].destruct();

                auto parent = things[parent_of(c)];
                if (!parent.is_alive())
                    parent = things[0];

                things[c] = w.entity().set(Local{}).set(Global{});
                attach(things[c], parent);
            }

            propagate.run();
        }
    });

    return global_sum(w);
}

} // namespace

std::vector<Case> hierarchy_cases() {
    return {
        {"hierarchy", "attach", attach_case},         {"hierarchy", "propagate", propagate_case},
        {"hierarchy", "parent", parent_case},         {"hierarchy", "children", children_case},
        {"hierarchy", "reparent", reparent_case},     {"hierarchy", "kill.whole", kill_whole_case},
        {"hierarchy", "kill.small", kill_small_case}, {"hierarchy", "churn", churn_case},
    };
}
