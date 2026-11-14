#!/usr/bin/env python3
"""Aggregate the frame-byte decomposition the lowering prints, so frame work argues from data.

Frame minimization needs to know which group of the frame spends the bytes: the parameters are
written by the caller into the callee frame (and read back by the callee), so they are not
removable without an ABI change, while the locals and the child region come from decisions the
lowering makes. The lowering prints one line per frame
(`frame-bytes: pc=... params=... ... total=...`), so this tool turns a run's per-case
compile logs into group totals, per-group shares and the worst frames.

Usage:
    ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh
    python3 work/tools/instruments/frame-bytes.py [log-dir]
"""
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from repo import LOG_ROOT  # noqa: E402 (sibling helper, located by its own marker)

LINE_RE = re.compile(
    r"frame-bytes: pc=(\d+) params=(\d+) locals=(\d+) child=(\d+) total=(\d+) align=(\d+)"
)
GROUPS = ("pc", "params", "locals", "child")
# Padding is attributed to the group whose first field follows it, plus the frame's own tail. The
# two are different currencies in a layout change: field alignment inside a group, the alignment of
# the next group's first field, and the frame-level rounding at the end.
PADDING_RE = re.compile(
    r"frame-padding: pc=(\d+) params=(\d+) locals=(\d+) child=(\d+) tail=(\d+)"
)
PADDING_PARTS = (*GROUPS, "tail")
LIVE_ACROSS_SUSPEND_RE = re.compile(r"live-across-suspend: kind=(\w+)")
PROMOTION_RE = re.compile(r"local-promotion: reason=(\w+)")
# Register-value placement. A definition whose readers all share its segment keeps `direct` (the
# consumer reads the instruction that produced it); only the ones the reachability test separates
# from a read take a frame slot.
REGISTER_VALUE_RE = re.compile(
    r"register-value-placement: total=(\d+) direct=(\d+) frame=(\d+) "
    r"direct_bytes=(\d+) frame_bytes=(\d+)"
)
# The same question for the locals group, in the order the lowering prints its own events: allocs,
# call results, resume values, containers, loop-switch operands and spilled register values that
# asked for a slot against the ones that took a frame slot. The gap is direct delivery or an
# entry-zone stack slot.
LOCALS_PLACEMENT_RE = re.compile(
    r"locals-placement: total=(\d+) direct=\d+ stack=\d+ frame=(\d+) "
    r"direct_bytes=\d+ stack_bytes=\d+ frame_bytes=(\d+) frame_slots=(\d+) "
    r"max_slot_bytes=(\d+)"
)


def newest_log_dir() -> Path:
    dirs = sorted(LOG_ROOT.glob("run-tests-*"))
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
    # Each live-across-suspend decision and each promotion reason is counted once per line and once
    # per case, so a rule that fires often in one shape is not mistaken for a rule that covers many
    # shapes.
    live_across_suspend: dict[str, list[int]] = {}
    promoted: dict[str, list[int]] = {}
    register_value_total = 0
    register_value_direct = 0
    register_value_frame = 0
    register_value_frame_bytes = 0
    register_value_lines = 0
    register_value_cases = 0
    local_total = 0
    placed_locals = 0
    local_lines = 0
    local_cases = 0
    local_fields = 0
    local_bytes = 0
    local_ceiling = 0
    local_share: dict[int, int] = {}
    for path in sorted(log_dir.glob("t_*.c.log")):
        case_frames = 0
        case_register_values = 0
        case_locals = 0
        file_live_across_suspend: set[str] = set()
        file_promoted: set[str] = set()
        for line in path.read_text(errors="replace").splitlines():
            for pattern, table, seen in (
                (LIVE_ACROSS_SUSPEND_RE, live_across_suspend, file_live_across_suspend),
                (PROMOTION_RE, promoted, file_promoted),
            ):
                hit = pattern.search(line)
                if hit is None:
                    continue
                entry = table.setdefault(hit.group(1), [0, 0])
                entry[0] += 1
                seen.add(hit.group(1))
            match = LOCALS_PLACEMENT_RE.search(line)
            if match is not None:
                total, slots, slot_bytes, fields, max_slot_bytes = map(int, match.groups())
                if slots != fields:
                    sys.exit(
                        f"local counts: {slots} slot(s) but {fields} frame field(s) in {path.name}; "
                        "a slot was appended outside the counted placements"
                    )
                local_total += total
                placed_locals += slots
                local_fields += fields
                local_bytes += slot_bytes
                # One slot always survives, so sharing every slot could recover at most the rest.
                local_ceiling += slot_bytes - max_slot_bytes
                local_share[slots] = local_share.get(slots, 0) + 1
                local_lines += 1
                case_locals += 1
            match = REGISTER_VALUE_RE.search(line)
            if match is not None:
                total, direct, frame, _direct_bytes, frame_bytes = map(int, match.groups())
                register_value_total += total
                register_value_direct += direct
                register_value_frame += frame
                register_value_frame_bytes += frame_bytes
                register_value_lines += 1
                case_register_values += 1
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
        for key in file_live_across_suspend:
            live_across_suspend[key][1] += 1
        for key in file_promoted:
            promoted[key][1] += 1
        cases += 1 if case_frames else 0
        register_value_cases += 1 if case_register_values else 0
        local_cases += 1 if case_locals else 0
    if frames == 0:
        sys.exit(f"no frame lines in {log_dir} (rerun with --debug-log z_lowering)")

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
        if placed_locals > local_total:
            sys.exit(f"local counts: {placed_locals} slot(s) over {local_total} total value(s)")
        outside_frame = local_total - placed_locals
        share = 100 * placed_locals / local_total
        print("\nlocals placement (allocs, call results, resume values, containers, switch operands, spilled values):")
        print(f"{'total':>12} {local_total:>8}")
        print(f"{'frame':>12} {placed_locals:>8} ({share:.1f}% of total)")
        print(f"{'direct+stack':>12} {outside_frame:>8} ({100 - share:.1f}%)")
        print(
            f"  over {local_lines} planned body(ies) in {local_cases} case(s); "
            "the split of the rest is in the per-kind `*-placement` lines"
        )
        if local_bytes != totals[GROUPS.index("locals")]:
            sys.exit(
                f"local counts: {local_bytes} slot byte(s) but the frame table reports "
                f"{totals[GROUPS.index('locals')]} for the locals group"
            )
        at_most = sum(count for slots, count in local_share.items() if slots <= 1)
        print(f"  reuse ceiling: {local_ceiling} B (frame_bytes - max_slot_bytes, every body), "
              f"{local_ceiling / local_lines:.2f} B per body")
        print(f"  bodies with 0 or 1 local slot: {at_most} of {local_lines} "
              f"({100 * at_most / local_lines:.1f}%) -- sharing cannot help them")

    if register_value_lines:
        if register_value_frame > register_value_total:
            sys.exit(
                f"register values: {register_value_frame} frame slot(s) over "
                f"{register_value_total} total definition(s)"
            )
        share = 100 * register_value_frame / register_value_total
        print("\nregister value placement (bodies that offered register-value definitions):")
        print(f"{'total':>12} {register_value_total:>8}")
        print(f"{'direct':>12} {register_value_direct:>8} ({100 - share:.1f}%) -- reads its own instruction")
        print(
            f"{'frame':>12} {register_value_frame:>8} ({share:.1f}% of total, "
            f"{register_value_frame_bytes} B in frame slots)"
        )
        print(
            f"  over {register_value_lines} planned body(ies) in {register_value_cases} case(s); "
            "a frame slot is one frame field, no `stack` member exists for this kind"
        )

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

    print_table("live-across-suspend decisions", live_across_suspend)
    print_table("allocation promotion reasons", promoted)
    return 0


if __name__ == "__main__":
    sys.exit(main())
