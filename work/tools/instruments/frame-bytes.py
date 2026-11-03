#!/usr/bin/env python3
"""Aggregate the frame-byte decomposition the lowering prints, so frame work argues from data.

Frame minimization needs to know which group of the frame spends the bytes: the parameters are
written by the caller into the callee frame (and read back by the callee), so they are not
removable without an ABI change, while the body slots, the spills region and the child
region come from decisions the lowering makes. The lowering prints one line per frame
(`frame-bytes: pc=... params=... ... total=...`), so this tool turns a run's per-case
compile logs into group totals, per-group shares and the worst frames.

Usage:
    ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh
    python3 work/tools/instruments/frame-bytes.py [log-dir]
"""
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from repo import LOG_ROOT  # noqa: E402 (sibling helper, located by its own marker)

LINE_RE = re.compile(
    r"frame-bytes: pc=(\d+) params=(\d+) body_slots=(\d+) spills=(\d+) child=(\d+) total=(\d+) "
    r"align=(\d+)"
)
GROUPS = ("pc", "params", "body_slots", "spills", "child")
# Padding is attributed to the group whose first field follows it, plus the frame's own tail. The
# two are different currencies in a layout change: field alignment inside a group, the alignment of
# the next group's first field, and the frame-level rounding at the end.
PADDING_RE = re.compile(
    r"frame-padding: pc=(\d+) params=(\d+) body_slots=(\d+) spills=(\d+) child=(\d+) tail=(\d+)"
)
PADDING_PARTS = (*GROUPS, "tail")
LIVE_ACROSS_SUSPEND_RE = re.compile(r"live-across-suspend: kind=(\w+)")
PROMOTION_RE = re.compile(r"local-promotion: reason=(\w+)")
# The on-demand spill ratio. A definition whose uses all stay in its own segment never gets a
# frame slot, so the gap between the two numbers is what the linear test keeps in registers.
SPILL_RE = re.compile(r"spill-placement: candidates=(\d+) placed=(\d+)")
# The same question for the body-slot group: call results, containers, allocs, resume values and
# loop-switch operands that asked for a slot against the ones that took one. The gap is what the
# delivery ladder kept on the stack or delivered in place.
BODY_SLOT_RE = re.compile(
    r"body-slot-placement: candidates=(\d+) placed=(\d+) frame_fields=(\d+) "
    r"bytes=(\d+) largest_bytes=(\d+)"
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
    spill_candidates = 0
    spill_slots = 0
    spill_lines = 0
    spill_cases = 0
    body_slot_candidates = 0
    placed_body_slots = 0
    body_slot_lines = 0
    body_slot_cases = 0
    body_slot_fields = 0
    body_slot_bytes = 0
    body_slot_ceiling = 0
    body_slot_share: dict[int, int] = {}
    for path in sorted(log_dir.glob("t_*.c.log")):
        case_frames = 0
        case_spills = 0
        case_body_slots = 0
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
            match = BODY_SLOT_RE.search(line)
            if match is not None:
                defs, slots, fields, slot_bytes, largest_slot_bytes = map(int, match.groups())
                if slots != fields:
                    sys.exit(
                        f"body-slot counts: {slots} slot(s) but {fields} frame field(s) in {path.name}; "
                        "a slot was appended outside the counted tiers"
                    )
                body_slot_candidates += defs
                placed_body_slots += slots
                body_slot_fields += fields
                body_slot_bytes += slot_bytes
                # One slot always survives, so sharing every slot could recover at most the rest.
                body_slot_ceiling += slot_bytes - largest_slot_bytes
                body_slot_share[slots] = body_slot_share.get(slots, 0) + 1
                body_slot_lines += 1
                case_body_slots += 1
            match = SPILL_RE.search(line)
            if match is not None:
                spill_candidates += int(match.group(1))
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
        for key in file_live_across_suspend:
            live_across_suspend[key][1] += 1
        for key in file_promoted:
            promoted[key][1] += 1
        cases += 1 if case_frames else 0
        spill_cases += 1 if case_spills else 0
        body_slot_cases += 1 if case_body_slots else 0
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

    if body_slot_lines:
        if placed_body_slots > body_slot_candidates:
            sys.exit(f"body-slot counts: {placed_body_slots} slot(s) over {body_slot_candidates} candidate(s)")
        off_frame = body_slot_candidates - placed_body_slots
        share = 100 * placed_body_slots / body_slot_candidates
        print("\nbody-slot placement (call results, containers, allocs, resume values, switch operands):")
        print(f"{'candidates':>12} {body_slot_candidates:>8}")
        print(f"{'placed':>12} {placed_body_slots:>8} ({share:.1f}% of candidates)")
        print(f"{'off frame':>12} {off_frame:>8} ({100 - share:.1f}%)")
        print(
            f"  over {body_slot_lines} planned body(ies) in {body_slot_cases} case(s); "
            "loop-switch operands have no other tier"
        )
        if body_slot_bytes != totals[GROUPS.index("body_slots")]:
            sys.exit(
                f"body-slot counts: {body_slot_bytes} slot byte(s) but the frame table reports "
                f"{totals[GROUPS.index('body_slots')]} for the body-slot group"
            )
        at_most = sum(count for slots, count in body_slot_share.items() if slots <= 1)
        print(f"  reuse ceiling: {body_slot_ceiling} B (bytes - largest slot, every body), "
              f"{body_slot_ceiling / body_slot_lines:.2f} B per body")
        print(f"  bodies with 0 or 1 body slot: {at_most} of {body_slot_lines} "
              f"({100 * at_most / body_slot_lines:.1f}%) -- sharing cannot help them")

    if spill_lines:
        if spill_slots > spill_candidates:
            sys.exit(f"spill counts: {spill_slots} slot(s) over {spill_candidates} candidate(s)")
        kept = spill_candidates - spill_slots
        share = 100 * kept / spill_candidates
        print("\nspill placement (bodies that offered a slot candidate):")
        print(f"{'candidates':>12} {spill_candidates:>8}")
        print(f"{'placed':>12} {spill_slots:>8} ({100 - share:.1f}% of candidates)")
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

    print_table("live-across-suspend decisions", live_across_suspend)
    print_table("allocation promotion reasons", promoted)
    return 0


if __name__ == "__main__":
    sys.exit(main())
