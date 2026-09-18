#!/usr/bin/env python3
"""Census the frame-byte decomposition the lowering prints, so frame work argues from data.

Frame minimization needs to know which group of the frame spends the bytes: the parameters are
written by the caller into the callee frame (and read back by the callee), so they are not
removable without an ABI change, while the variable slots, the child region and the spill-like
slots come from decisions the lowering makes. The lowering prints one line per frame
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
    r"flat cfg frame bytes: pc=(\d+) params=(\d+) vars=(\d+) child=(\d+)"
    r" carriers=(\d+) spill=(\d+) total=(\d+)"
)
GROUPS = ("pc", "params", "vars", "child", "carriers", "spill")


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
    for path in sorted(log_dir.glob("t_*.c.log")):
        case_frames = 0
        for line in path.read_text(errors="replace").splitlines():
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
    return 0


if __name__ == "__main__":
    sys.exit(main())
