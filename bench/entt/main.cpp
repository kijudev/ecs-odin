// EnTT implementation of README.md. Run with: just entt

#include "world.hpp"

int main(int argc, char **argv) {
    return bench::run("entt", flat_cases(), argc, argv);
}
