#!/usr/bin/env python3
"""Census the frame-byte decomposition the lowering prints, so frame work argues from data.

Frame minimization needs to know which group of the frame spends the bytes: the parameters are
written by the caller into the callee frame (and read back by the callee), so they are not
removable without an ABI change, while the local slots, the spills region and the child
region come from decisions the lowering makes. The lowering prints one line per frame
(`flat cfg frame bytes: pc=... params=... ... total=...`), so this tool turns a run's per-case
compile logs into group totals, per-group shares and the worst frames.

Usage:
    ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh
    python3 work/tools/frame-bytes-census.py [log-dir]
"""
import re
import sys
from pathlib import Path

LINE_RE = re.compile(
    r"flat cfg frame bytes: pc=(\d+) params=(\d+) locals=(\d+) spills=(\d+) child=(\d+) total=(\d+)"
)
GROUPS = ("pc", "params", "locals", "spills", "child")
CARRIED_RE = re.compile(r"flat cfg carried: kind=(\w+)")
DEMOTE_RE = re.compile(r"flat cfg alloc demote: reason=(\w+)")


def newest_log_dir() -> Path:
    dirs = sorted(Path("work/log").glob("run-tests-*"))
    if not dirs:
        sys.exit("no run-tests log dir under work/log")
    return dirs[-1]


def main() -> int:
    log_dir = Path(sys.argv[1]) if len(sys.argv) > 1 else newest_log_dir()
    totals = [0] * len(GROUPS)
    frames = 0
    cases = 0
    realm_bytes = 0
    worst: list[tuple[int, str, list[int]]] = []
    # Each carrier decision and each demotion reason is counted once per line and once per case, so
    # a rule that fires often in one shape is not mistaken for a rule that covers many shapes.
    carried: dict[str, list[int]] = {}
    demoted: dict[str, list[int]] = {}
    for path in sorted(log_dir.glob("t_*.c.log")):
        case_frames = 0
        file_carried: set[str] = set()
        file_demoted: set[str] = set()
        for line in path.read_text(errors="replace").splitlines():
            for pattern, table, seen in (
                (CARRIED_RE, carried, file_carried),
                (DEMOTE_RE, demoted, file_demoted),
            ):
                hit = pattern.search(line)
                if hit is None:
                    continue
                entry = table.setdefault(hit.group(1), [0, 0])
                entry[0] += 1
                seen.add(hit.group(1))
            match = LINE_RE.search(line)
            if match is None:
                continue
            values = [int(group) for group in match.groups()]
            case_frames += 1
            frames += 1
            realm_bytes += values[-1]
            for index, value in enumerate(values[: len(GROUPS)]):
                totals[index] += value
            worst.append((values[-1], path.name, values[: len(GROUPS)]))
        for key in file_carried:
            carried[key][1] += 1
        for key in file_demoted:
            demoted[key][1] += 1
        cases += 1 if case_frames else 0
    if frames == 0:
        sys.exit(f"no frame lines in {log_dir} (rerun with --debug-log z_lower)")

    total_bytes = sum(totals)
    print(
        f"{log_dir}: cases={cases} frames={frames} "
        f"mean_group_sum={total_bytes / frames:.1f} mean_frame={realm_bytes / frames:.1f}"
    )
    print(f"{'group':>9} {'bytes':>8} {'per frame':>10} {'share':>7}")
    for name, value in zip(GROUPS, totals):
        print(f"{name:>9} {value:>8} {value / frames:>10.1f} {100 * value / total_bytes:>6.1f}%")
    print(f"{'sum':>9} {total_bytes:>8} {total_bytes / frames:>10.1f}")
    print(f"{'padding':>9} {realm_bytes - total_bytes:>8} {(realm_bytes - total_bytes) / frames:>10.1f}")

    worst.sort(reverse=True)
    print("\nlargest frames:")
    for total, case, values in worst[:10]:
        parts = " ".join(f"{name}={value}" for name, value in zip(GROUPS, values))
        print(f"  {total:>5}  {case}  {parts}")

    def print_table(title: str, table: dict[str, list[int]]) -> None:
        if not table:
            return
        print(f"\n{title} (lines / cases):")
        for key, (lines, case_count) in sorted(table.items(), key=lambda item: -item[1][0]):
            print(f"{key:>16} {lines:>6} {case_count:>5}")

    print_table("carrier decisions", carried)
    print_table("allocation demotion reasons", demoted)
    return 0


if __name__ == "__main__":
    sys.exit(main())
