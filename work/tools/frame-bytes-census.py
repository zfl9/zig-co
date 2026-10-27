#!/usr/bin/env python3
"""Census the frame-byte decomposition the lowering prints, so frame work argues from data.

Frame minimization needs to know which group of the frame spends the bytes: the parameters are
written by the caller into the callee frame (and read back by the callee), so they are not
removable without an ABI change, while the local slots, the spills region and the child
region come from decisions the lowering makes. The lowering prints one line per frame
(`frame bytes: pc=... params=... ... total=...`), so this tool turns a run's per-case
compile logs into group totals, per-group shares and the worst frames.

Usage:
    ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh
    python3 work/tools/frame-bytes-census.py [log-dir]
"""
import re
import sys
from pathlib import Path

LINE_RE = re.compile(
    r"frame bytes: pc=(\d+) params=(\d+) locals=(\d+) spills=(\d+) child=(\d+) total=(\d+) "
    r"align=(\d+)"
)
GROUPS = ("pc", "params", "locals", "spills", "child")
# Padding is attributed to the group whose first field follows it, plus the frame's own tail. The
# two are different currencies in a layout change: field alignment inside a group, the alignment of
# the next group's first field, and the frame-level rounding at the end.
PADDING_RE = re.compile(
    r"frame padding: pc=(\d+) params=(\d+) locals=(\d+) spills=(\d+) child=(\d+) tail=(\d+)"
)
PADDING_PARTS = (*GROUPS, "tail")
CARRIED_RE = re.compile(r"carried: kind=(\w+)")
DEMOTE_RE = re.compile(r"alloc demote: reason=(\w+)")
# The on-demand spill ratio. A definition whose uses all stay in its own segment never gets a
# frame slot, so the gap between the two numbers is what the linear test keeps in registers.
SPILL_RE = re.compile(r"spill promotion: defs=(\d+) slots=(\d+)")
# The same question for the local group: station results, containers, allocs, resume values and
# loop-switch operands that asked for a slot against the ones that took one. The gap is what the
# delivery ladder kept on the stack or delivered in place.
LOCAL_RE = re.compile(
    r"local promotion: defs=(\d+) slots=(\d+) frame_fields=(\d+) bytes=(\d+) max_slot=(\d+)"
)


def newest_log_dir() -> Path:
    dirs = sorted(Path("work/log").glob("run-tests-*"))
    if not dirs:
        sys.exit("no run-tests log dir under work/log")
    return dirs[-1]


def main() -> int:
    log_dir = Path(sys.argv[1]) if len(sys.argv) > 1 else newest_log_dir()
    totals = [0] * len(GROUPS)
    padding_totals = [0] * len(PADDING_PARTS)
    padding_frames = 0
    padding_bytes = 0
    pad_min_frames = 0
    pad_min_bytes = 0
    recoverable_bytes = 0
    frames = 0
    cases = 0
    realm_bytes = 0
    worst: list[tuple[int, str, list[int]]] = []
    # Each carrier decision and each demotion reason is counted once per line and once per case, so
    # a rule that fires often in one shape is not mistaken for a rule that covers many shapes.
    carried: dict[str, list[int]] = {}
    demoted: dict[str, list[int]] = {}
    spill_defs = 0
    spill_slots = 0
    spill_lines = 0
    spill_cases = 0
    local_defs = 0
    local_slots = 0
    local_lines = 0
    local_cases = 0
    local_fields = 0
    local_bytes = 0
    local_ceiling = 0
    local_share: dict[int, int] = {}
    for path in sorted(log_dir.glob("t_*.c.log")):
        case_frames = 0
        case_spills = 0
        case_locals = 0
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
            match = LOCAL_RE.search(line)
            if match is not None:
                defs, slots, fields, slot_bytes, max_slot = map(int, match.groups())
                if slots != fields:
                    sys.exit(
                        f"local census: {slots} slot(s) but {fields} frame field(s) in {path.name}; "
                        "a slot was appended outside the counted tiers"
                    )
                local_defs += defs
                local_slots += slots
                local_fields += fields
                local_bytes += slot_bytes
                # One slot always survives, so sharing every slot could recover at most the rest.
                local_ceiling += slot_bytes - max_slot
                local_share[slots] = local_share.get(slots, 0) + 1
                local_lines += 1
                case_locals += 1
            match = SPILL_RE.search(line)
            if match is not None:
                spill_defs += int(match.group(1))
                spill_slots += int(match.group(2))
                spill_lines += 1
                case_spills += 1
            match = PADDING_RE.search(line)
            if match is not None:
                pad_values = [int(part) for part in match.groups()]
                padding_frames += 1
                padding_bytes += sum(pad_values)
                for index, value in enumerate(pad_values):
                    padding_totals[index] += value
                continue
            match = LINE_RE.search(line)
            if match is None:
                continue
            values = [int(group) for group in match.groups()]
            case_frames += 1
            frames += 1
            realm_bytes += values[-2]
            content_bytes = sum(values[: len(GROUPS)])
            frame_align = values[-1]
            for index, value in enumerate(values[: len(GROUPS)]):
                totals[index] += value
            worst.append((values[-2], path.name, values[: len(GROUPS)]))
            # A layout free to reorder fields packs them without internal gaps, so the only padding
            # it cannot remove is the rounding of the content size up to the frame's own alignment.
            # That makes this a floor on padding, and its distance from the observed number the most
            # a reorder could recover (still subject to the group ranks, so it is an upper bound on a
            # layout change's win, not a promise). A floor above the observed padding means one side
            # is misreading the layout, so the run stops instead of reporting negative recovery.
            pad_min = -content_bytes % frame_align
            observed = values[-2] - content_bytes
            if pad_min > observed:
                sys.exit(
                    f"{path.name}: frame alignment {frame_align} implies at least {pad_min} padding "
                    f"byte(s) but the layout reports {observed} (content={content_bytes}, size={values[-2]})"
                )
            pad_min_frames += 1
            pad_min_bytes += pad_min
            recoverable_bytes += observed - pad_min
        for key in file_carried:
            carried[key][1] += 1
        for key in file_demoted:
            demoted[key][1] += 1
        cases += 1 if case_frames else 0
        spill_cases += 1 if case_spills else 0
        local_cases += 1 if case_locals else 0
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

    if local_lines:
        if local_slots > local_defs:
            sys.exit(f"local census: {local_slots} slot(s) over {local_defs} candidate(s)")
        off_frame = local_defs - local_slots
        share = 100 * local_slots / local_defs
        print("\nlocal placement (station results, containers, allocs, resume values, switch operands):")
        print(f"{'candidates':>12} {local_defs:>8}")
        print(f"{'slots':>12} {local_slots:>8} ({share:.1f}% of candidates)")
        print(f"{'off frame':>12} {off_frame:>8} ({100 - share:.1f}%)")
        print(f"  over {local_lines} planned body(ies) in {local_cases} case(s); loop-switch operands have no other tier")
        if local_bytes != totals[GROUPS.index("locals")]:
            sys.exit(
                f"local census: {local_bytes} slot byte(s) but the frame table reports "
                f"{totals[GROUPS.index('locals')]} for the locals group"
            )
        at_most = sum(count for slots, count in local_share.items() if slots <= 1)
        print(f"  reuse ceiling: {local_ceiling} B (bytes - largest slot, every body), "
              f"{local_ceiling / local_lines:.2f} B per body")
        print(f"  bodies with 0 or 1 local slot: {at_most} of {local_lines} "
              f"({100 * at_most / local_lines:.1f}%) -- sharing cannot help them")

    if spill_lines:
        if spill_slots > spill_defs:
            sys.exit(f"spill census: {spill_slots} slot(s) over {spill_defs} candidate(s)")
        kept = spill_defs - spill_slots
        share = 100 * kept / spill_defs
        print("\nspill placement (bodies that offered a slot candidate):")
        print(f"{'candidates':>12} {spill_defs:>8}")
        print(f"{'slots':>12} {spill_slots:>8} ({100 - share:.1f}% of candidates)")
        print(f"{'in register':>12} {kept:>8} ({share:.1f}%)")
        print(f"  over {spill_lines} planned body(ies) in {spill_cases} case(s); a slot is one frame field")

    if padding_frames:
        print(f"\npadding by following group ({padding_frames} frame(s) reported it):")
        print(f"{'group':>9} {'bytes':>8} {'per frame':>10} {'share':>7}")
        for name, value in zip(PADDING_PARTS, padding_totals):
            print(f"{name:>9} {value:>8} {value / frames:>10.1f} {100 * value / padding_bytes:>6.1f}%")
        print(f"{'sum':>9} {padding_bytes:>8} {padding_bytes / frames:>10.1f}")
        # The attribution has to add up to what the frame table reports as padding, or one of the
        # two sides is measuring something else.
        expected = realm_bytes - total_bytes
        if padding_frames == frames and padding_bytes != expected:
            sys.exit(f"padding attribution reports {padding_bytes} but the frame table reports {expected}")
        if padding_frames != frames:
            print(f"  note: only {padding_frames} of {frames} frame(s) reported padding")

    if pad_min_frames:
        # The floor is the unavoidable rounding; everything above it is what a different field
        # order could theoretically reach, and the group-rank invariants bound how much of that is
        # actually available.
        print("\nlayout floor and recoverable padding (assumes a free field reorder):")
        print(f"{'item':>12} {'bytes':>8} {'per frame':>10}")
        print(f"{'floor':>12} {pad_min_bytes:>8} {pad_min_bytes / frames:>10.1f}")
        print(f"{'recoverable':>12} {recoverable_bytes:>8} {recoverable_bytes / frames:>10.1f}")
        share = 100 * recoverable_bytes / padding_bytes if padding_bytes else 0.0
        print(
            f"  floor = content rounded up to each frame's own alignment; recoverable = observed "
            f"padding - floor ({share:.1f}% of the {padding_bytes} observed byte(s))"
        )
        if pad_min_frames != frames:
            print(f"  note: only {pad_min_frames} of {frames} frame(s) reported an alignment")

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
