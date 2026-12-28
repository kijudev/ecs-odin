// Flat cases, see README.md. EnTT has no command buffer and no systems, so
// `.later` and `query.system` are left out.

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
            w.destroy(t);
    });

    return count_alive(w);
}

// >------------------------------------------------------------------ Structure

double add_tag(Sampler &s, int n) {
    World w;
    make_full(w, n);

    s.time(n, [&] {
        for (auto t : things)
            w.emplace<Tag>(t);
    });

    return double(w.storage<Tag>().size());
}

double remove_tag(Sampler &s, int n) {
    World w;
    make_full(w, n);
    for (auto t : things)
        w.emplace<Tag>(t);

    s.time(n, [&] {
        for (auto t : things)
            w.remove<Tag>(t);
    });

    return double(w.storage<Tag>().size());
}

double add_d(Sampler &s, int n) {
    World w;
    make_empty(w);
    spawn<A, B, C>(w, n);

    s.time(n, [&] {
        for (auto t : things)
            w.emplace<D>(t);
    });

    return sum_x<D>(w);
}

double remove_d(Sampler &s, int n) {
    World w;
    make_full(w, n);

    s.time(n, [&] {
        for (auto t : things)
            w.remove<D>(t);
    });

    return double(w.storage<D>().size());
}

// >-------------------------------------------------------------------- Queries

void update(A &a, const auto &...rest) { a.x += (1.0f + ... + rest.x); }

template <typename... Rest>
void query(World &w, auto... exclude) {
    w.view<A, const Rest...>(exclude...).each([](A &a, const Rest &...rest) {
        update(a, rest...);
    });
}

template <typename... Rest>
double uniform(Sampler &s, int n) {
    World w;
    make_full(w, n);

    s.repeat(n, [&] { query<Rest...>(w); });

    return sum_x<A>(w);
}

double exclude(Sampler &s, int n) {
    World w;
    make_full(w, n);
    for (int i = 0; i < n; i += 2)
        w.emplace<Tag>(things[i]);

    s.repeat(n, [&] { query<B>(w, entt::exclude<Tag>); });

    return sum_x<A>(w);
}

double sparse(Sampler &s, int n) {
    World w;
    make_sparse(w, n, 100);

    s.repeat(n, [&] { query<B>(w); });

    return sum_x<A>(w);
}

double fragmented(Sampler &s, int n) {
    World w;
    make_fragmented(w, n);

    s.repeat(n, [&] { query<B>(w); });

    return sum_x<A>(w);
}

double baseline(Sampler &s, int n) {
    World w;
    make_full(w, n);

    s.repeat(n, [&] {
        for (auto &a : w.storage<A>())
            a.x += 1;
    });

    return sum_x<A>(w);
}

// >--------------------------------------------------------------------- Access

double get_1(Sampler &s, int n) {
    World w;
    make_full(w, n);

    double sum = 0;
    s.repeat(n, [&] {
        for (int j = 0; j < n; j++)
            sum += w.try_get<A>(things[perm[j]])->x;
    });

    return sum;
}

double get_4(Sampler &s, int n) {
    World w;
    make_full(w, n);

    double sum = 0;
    s.repeat(n, [&] {
        for (int j = 0; j < n; j++) {
            auto [a, b, c, d] = w.try_get<A, B, C, D>(things[perm[j]]);
            sum += a->x + b->x + c->x + d->x;
        }
    });

    return sum;
}

double write_1(Sampler &s, int n) {
    World w;
    make_full(w, n);

    s.repeat(n, [&] {
        for (int j = 0; j < n; j++)
            w.get<A>(things[perm[j]]).x += 1;
    });

    return sum_x<A>(w);
}

double has(Sampler &s, int n) {
    World w;
    make_sparse(w, n, 500);

    double count = 0;
    s.repeat(n, [&] {
        for (int j = 0; j < n; j++)
            count += w.all_of<B>(things[perm[j]]);
    });

    return count;
}

double alive(Sampler &s, int n) {
    World w;
    make_full(w, n);
    for (int i = 0; i < n; i += 2)
        w.destroy(things[i]);

    double count = 0;
    s.repeat(n, [&] {
        for (int j = 0; j < n; j++)
            count += w.valid(things[perm[j]]);
    });

    return count;
}

// >---------------------------------------------------------------------- Churn

constexpr int FRAMES = 100;

// Kills 1% of the entities, respawns them with A–D, runs the A,B query.
void churn_frame(World &w, int n, int frame) {
    int per = n / FRAMES;
    int first = frame * per;

    for (int j = first; j < first + per; j++) w.destroy(things[perm[j]]);

    for (int j = first; j < first + per; j++) {
        auto t = w.create();
        w.emplace<A>(t);
        w.emplace<B>(t);
        w.emplace<C>(t);
        w.emplace<D>(t);
        things[perm[j]] = t;
    }

    query<B>(w);
}

double churn(Sampler &s, int n) {
    World w;
    make_full(w, n);

    s.time(FRAMES, [&] {
        for (int frame = 0; frame < FRAMES; frame++) churn_frame(w, n, frame);
    });

    return sum_x<A>(w);
}

double churn_after(Sampler &s, int n) {
    World w;
    make_full(w, n);
    for (int frame = 0; frame < FRAMES; frame++) churn_frame(w, n, frame);

    s.repeat(n, [&] { query<B, C, D>(w); });

    return sum_x<A>(w);
}

// Each frame tags a window of 10% of the entities and untags the previous window, then runs the
// A,B query without Tag.
double churn_tag(Sampler &s, int n) {
    World w;
    make_full(w, n);
    int per = n / 10;

    s.time(FRAMES, [&] {
        for (int frame = 0; frame < FRAMES; frame++) {
            int first = frame % 10 * per;
            int last = (frame + 9) % 10 * per;
            if (frame > 0)
                for (int j = last; j < last + per; j++) w.remove<Tag>(things[perm[j]]);
            for (int j = first; j < first + per; j++) w.emplace<Tag>(things[perm[j]]);

            query<B>(w, entt::exclude<Tag>);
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

        {"structure", "add.tag", add_tag},
        {"structure", "remove.tag", remove_tag},
        {"structure", "add.D", add_d},
        {"structure", "remove.D", remove_d},

        {"query", "uniform.1", uniform<>},
        {"query", "uniform.2", uniform<B>},
        {"query", "uniform.4", uniform<B, C, D>},
        {"query", "exclude", exclude},
        {"query", "sparse", sparse},
        {"query", "fragmented", fragmented},
        {"query", "baseline", baseline},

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
