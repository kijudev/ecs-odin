"""Merges the benchmark CSVs into side-by-side tables. Usage: python3 compare.py build/*.csv"""

import csv
import sys
from collections import defaultdict

LIBS = ["oecs", "entt", "flecs"]

MEMORY = [
    ("empty world", "lifecycle.spawn.0", "live", False),
    ("spawn 4 parts (peak)", "lifecycle.spawn.4", "peak", True),
    ("full (A-D)", "query.uniform.4", "live", True),
    ("sparse 10%", "query.sparse", "live", True),
    ("fragmented", "query.fragmented", "live", True),
    ("after churn", "churn.after", "live", True),
    ("tree", "hierarchy.propagate", "live", True),
]


def load(paths):
    rows = defaultdict(dict)  # (n, id) -> lib -> row
    for path in paths:
        with open(path) as f:
            for row in csv.DictReader(f):
                rows[(int(row["n"]), row["group"] + "." + row["case"])][row["lib"]] = (
                    row
                )
    return rows


def sig3(x):
    """x with 3 significant digits, e.g. 1.23, 12.3, 123."""
    return f"{x:.2f}" if x < 10 else f"{x:.1f}" if x < 100 else f"{x:.0f}"


def fmt_ns(ns):
    for unit in ["ns", "µs", "ms"]:
        if ns < 1000:
            return f"{sig3(ns)} {unit}"
        ns /= 1000
    return f"{sig3(ns)} s"


def fmt_bytes(b):
    if b < 1024:
        return f"{b:.1f} B" if b != int(b) else f"{b:.0f} B"
    for unit in ["KB", "MB"]:
        b /= 1024
        if b < 1024:
            return f"{b:.1f} {unit}"
    return f"{b / 1024:.1f} GB"


def table(header, lines):
    widths = [
        max(len(str(line[i])) for line in [header] + lines) for i in range(len(header))
    ]
    out = [
        "  ".join(
            h.ljust(w) if i == 0 else h.rjust(w)
            for i, (h, w) in enumerate(zip(header, widths))
        )
    ]
    out.append("  ".join("-" * w for w in widths))
    for line in lines:
        out.append(
            "  ".join(
                str(c).ljust(w) if i == 0 else str(c).rjust(w)
                for i, (c, w) in enumerate(zip(line, widths))
            )
        )
    return "\n".join(out)


def main():
    rows = load(sys.argv[1:])
    libs = [lib for lib in LIBS if any(lib in r for r in rows.values())]
    sizes = sorted({n for n, _ in rows})
    ids = list(dict.fromkeys(i for _, i in rows))  # keeps the binaries' case order

    print("time per op, median.  * fastest   ~ noisy (MAD > 10%)   ! checksums disagree")
    print(
        "oecs/best: oecs time over the best other library, below 1 means oecs is faster\n"
    )

    for n in sizes:
        groups = defaultdict(list)
        for i in ids:
            if (n, i) in rows:
                groups[i.split(".")[0]].append(i)

        for group, group_ids in groups.items():
            # Libraries that run no case of this group, like EnTT in hierarchy, get no column.
            group_libs = [lib for lib in libs if any(lib in rows[(n, i)] for i in group_ids)]
            lines = []
            for i in group_ids:
                by_lib = rows[(n, i)]
                times = {lib: float(r["median_ns_op"]) for lib, r in by_lib.items()}
                best = min(times.values())
                checksums = {float(r["checksum"]) for r in by_lib.values()}

                line = [i.split(".", 1)[1] + (" !" if len(checksums) > 1 else "")]
                for lib in group_libs:
                    r = by_lib.get(lib)
                    if not r:
                        line.append("-")
                        continue
                    t = times[lib]
                    noisy = float(r["mad_ns_op"]) > 0.1 * t
                    line.append(
                        fmt_ns(t)
                        + ("*" if t == best and len(times) > 1 else " ")
                        + ("~" if noisy else " ")
                    )

                others = [t for lib, t in times.items() if lib != "oecs"]
                line.append(
                    f"{times['oecs'] / min(others):.2f}"
                    if "oecs" in times and others
                    else "-"
                )
                lines.append(line)

            print(f"## {group}, n = {n:,}\n")
            print(table(["case"] + group_libs + ["oecs/best"], lines))
            print()

        lines = []
        for label, i, field, per_entity in MEMORY:
            if (n, i) not in rows:
                continue
            line = [label + (" per entity" if per_entity else "")]
            for lib in libs:
                r = rows[(n, i)].get(lib)
                if not r:
                    line.append("-")
                    continue
                b = float(r[field + "_bytes"])
                line.append(fmt_bytes(b / n if per_entity else b))
            lines.append(line)

        if lines:
            print(f"## memory, n = {n:,}\n")
            print(table(["setup"] + libs, lines))
            print()


if __name__ == "__main__":
    main()
