#include "world.hpp"

namespace {

// >------------------------------------------------------------------ Lifecycle

template <typename... P>
double spawn_case(Sampler &s, int n) {
    World w;
    make_empty(w);

    s.time(n, [&] { spawn<P...>(w, n); });

    return sizeof...(P) == 0 ? count_alive(w) : sum_x<A>(w);
}

double kill(Sampler &s, int n) {
    World w;
    make_full(w, n);

    s.time(n, [&] {
        for (auto t : things)
            t.destruct();
    });

    return count_alive(w);
}

double kill_later(Sampler &s, int n) {
    World w;
    make_full(w, n);

    s.time(n, [&] {
        auto stage = w.get_stage(0);
        for (auto t : things)
            t.stage(stage).destruct();
        stage.merge();
    });

    return count_alive(w);
}

// >------------------------------------------------------------------ Structure

double add_tag(Sampler &s, int n) {
    World w;
    make_full(w, n);

    s.time(n, [&] {
        for (auto t : things)
            t.add<Tag>();
    });

    return double(w.count<Tag>());
}

double add_tag_later(Sampler &s, int n) {
    World w;
    make_full(w, n);

    s.time(n, [&] {
        auto stage = w.get_stage(0);
        for (auto t : things)
            t.stage(stage).add<Tag>();
        stage.merge();
    });

    return double(w.count<Tag>());
}

double remove_tag(Sampler &s, int n) {
    World w;
    make_full(w, n);
    for (auto t : things)
        t.add<Tag>();

    s.time(n, [&] {
        for (auto t : things)
            t.remove<Tag>();
    });

    return double(w.count<Tag>());
}

double add_d(Sampler &s, int n) {
    World w;
    make_empty(w);
    spawn<A, B, C>(w, n);

    s.time(n, [&] {
        for (auto t : things)
            t.set(D{});
    });

    return sum_x<D>(w);
}

double remove_d(Sampler &s, int n) {
    World w;
    make_full(w, n);

    s.time(n, [&] {
        for (auto t : things)
            t.remove<D>();
    });

    return double(w.count<D>());
}

// >-------------------------------------------------------------------- Queries

void update(A &a, const auto &...rest) { a.x += (1.0f + ... + rest.x); }

template <typename... Rest>
void run_query(flecs::query<A, const Rest...> &q) {
    q.each([](A &a, const Rest &...rest) { update(a, rest...); });
}

template <typename... Rest>
double uniform(Sampler &s, int n) {
    World w;
    make_full(w, n);
    auto q = w.query<A, const Rest...>();

    s.repeat(n, [&] { run_query(q); });

    return sum_x<A>(w);
}

double exclude(Sampler &s, int n) {
    World w;
    make_full(w, n);
    for (int i = 0; i < n; i += 2)
        things[i].add<Tag>();
    auto q = w.query_builder<A, const B>().without<Tag>().build();

    s.repeat(n, [&] { run_query(q); });

    return sum_x<A>(w);
}

double sparse(Sampler &s, int n) {
    World w;
    make_sparse(w, n, 100);
    auto q = w.query<A, const B>();

    s.repeat(n, [&] { run_query(q); });

    return sum_x<A>(w);
}

double fragmented(Sampler &s, int n) {
    World w;
    make_fragmented(w, n);
    auto q = w.query<A, const B>();

    s.repeat(n, [&] { run_query(q); });

    return sum_x<A>(w);
}

double system(Sampler &s, int n) {
    World w;
    make_full(w, n);
    auto sys = w.system<A, const B>().each([](A &a, const B &b) { update(a, b); });

    s.repeat(n, [&] { sys.run(); });

    return sum_x<A>(w);
}

// >--------------------------------------------------------------------- Access

double get_1(Sampler &s, int n) {
    World w;
    make_full(w, n);

    double sum = 0;
    s.repeat(n, [&] {
        for (int j = 0; j < n; j++)
            sum += things[perm[j]].try_get<A>()->x;
    });

    return sum;
}

double get_4(Sampler &s, int n) {
    World w;
    make_full(w, n);

    double sum = 0;
    s.repeat(n, [&] {
        for (int j = 0; j < n; j++) {
            things[perm[j]].get([&](const A &a, const B &b, const C &c, const D &d) {
                sum += a.x + b.x + c.x + d.x;
            });
        }
    });

    return sum;
}

double write_1(Sampler &s, int n) {
    World w;
    make_full(w, n);

    s.repeat(n, [&] {
        for (int j = 0; j < n; j++)
            things[perm[j]].get_mut<A>().x += 1;
    });

    return sum_x<A>(w);
}

double has(Sampler &s, int n) {
    World w;
    make_sparse(w, n, 500);

    double count = 0;
    s.repeat(n, [&] {
        for (int j = 0; j < n; j++)
            count += things[perm[j]].has<B>();
    });

    return count;
}

double alive(Sampler &s, int n) {
    World w;
    make_full(w, n);
    for (int i = 0; i < n; i += 2)
        things[i].destruct();

    double count = 0;
    s.repeat(n, [&] {
        for (int j = 0; j < n; j++)
            count += things[perm[j]].is_alive();
    });

    return count;
}

// >---------------------------------------------------------------------- Churn

constexpr int FRAMES = 100;

// Kills 1% of the entities, respawns them with A–D, runs the A,B query.
void churn_frame(World &w, flecs::query<A, const B> &q, int n, int frame) {
    int per = n / FRAMES;
    int first = frame * per;

    for (int j = first; j < first + per; j++)
        things[perm[j]].destruct();

    for (int j = first; j < first + per; j++)
        things[perm[j]] = w.entity().set(A{}).set(B{}).set(C{}).set(D{});

    run_query(q);
}

double churn(Sampler &s, int n) {
    World w;
    make_full(w, n);
    auto q = w.query<A, const B>();

    s.time(FRAMES, [&] {
        for (int frame = 0; frame < FRAMES; frame++)
            churn_frame(w, q, n, frame);
    });

    return sum_x<A>(w);
}

double churn_after(Sampler &s, int n) {
    World w;
    make_full(w, n);
    auto q = w.query<A, const B>();
    for (int frame = 0; frame < FRAMES; frame++)
        churn_frame(w, q, n, frame);
    auto q4 = w.query<A, const B, const C, const D>();

    s.repeat(n, [&] { run_query(q4); });

    return sum_x<A>(w);
}

// Each frame tags a window of 10% of the entities and untags the previous window, then runs the
// A,B query without Tag.
double churn_tag(Sampler &s, int n) {
    World w;
    make_full(w, n);
    auto q = w.query_builder<A, const B>().without<Tag>().build();
    int per = n / 10;

    s.time(FRAMES, [&] {
        for (int frame = 0; frame < FRAMES; frame++) {
            int first = frame % 10 * per;
            int last = (frame + 9) % 10 * per;
            if (frame > 0)
                for (int j = last; j < last + per; j++)
                    things[perm[j]].remove<Tag>();
            for (int j = first; j < first + per; j++)
                things[perm[j]].add<Tag>();

            run_query(q);
        }
    });

    return sum_x<A>(w);
}

} // namespace

std::vector<Case> flat_cases() {
    return {
        {"lifecycle", "spawn.0", spawn_case<>},
        {"lifecycle", "spawn.4", spawn_case<A, B, C, D>},
        {"lifecycle", "kill", kill},
        {"lifecycle", "kill.later", kill_later},

        {"structure", "add.tag", add_tag},
        {"structure", "add.tag.later", add_tag_later},
        {"structure", "remove.tag", remove_tag},
        {"structure", "add.D", add_d},
        {"structure", "remove.D", remove_d},

        {"query", "uniform.1", uniform<>},
        {"query", "uniform.2", uniform<B>},
        {"query", "uniform.4", uniform<B, C, D>},
        {"query", "exclude", exclude},
        {"query", "sparse", sparse},
        {"query", "fragmented", fragmented},
        {"query", "system", system},

        {"access", "get.1", get_1},
        {"access", "get.4", get_4},
        {"access", "write.1", write_1},
        {"access", "has", has},
        {"access", "alive", alive},

        {"churn", "frames", churn},
        {"churn", "after", churn_after},
        {"churn", "tag", churn_tag},
    };
}
