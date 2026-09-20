#!/usr/bin/env python3
"""Read the demotion census out of a `run-tests` log directory.

A local is refused a stack home by the first rule that fires in scan order, and that rule becomes the
reported reason. The pass also records every other rule that fired for the same local, plus the byte
offset of each raw-word scan hit, so this tool can answer three questions the reason alone cannot:
how many demotions each reason accounts for, which reasons are only first because of scan order, and
which scan hits stand alone (the only place a reference the visitor cannot see could hide).

Usage: census-demote-behind.py work/log/run-tests-<stamp>
"""
import argparse
import collections
import glob
import os
import re

REASON = re.compile(r"flat cfg alloc demote: reason=(\w+)")
BEHIND = re.compile(r"flat cfg alloc demote also: alloc=(\d+) reason=(\w+) also=(\w+)")
HIT = re.compile(r"flat cfg alloc backstop: user=(\d+) tag=(\w+) offset=(\d+)")


def read_events(path):
    """Yield one record per demotion: reason, hidden rules, and the scan hits behind it."""
    hidden = set()
    hits = []
    for line in open(path, "r", errors="replace"):
        match = BEHIND.search(line)
        if match:
            hidden.add(match.group(3))
            continue
        match = HIT.search(line)
        if match:
            hits.append(match.groups())
            continue
        match = REASON.search(line)
        if not match:
            continue
        yield match.group(1), tuple(sorted(hidden)), tuple(hits)
        hidden.clear()
        hits.clear()


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("logdir", help="run-tests-* directory holding the per-case logs")
    args = parser.parse_args()

    total = collections.Counter()
    grouped = collections.Counter()
    standalone = collections.Counter()
    hits_by_case = collections.defaultdict(list)
    tags = collections.Counter()
    for path in sorted(glob.glob(os.path.join(args.logdir, "t_*.c.log"))):
        case = os.path.basename(path)[2:-len(".c.log")]
        for reason, hidden, hits in read_events(path):
            total[reason] += 1
            grouped[(reason, hidden)] += 1
            if reason == "backstop":
                if hidden:
                    standalone["hidden:" + ",".join(hidden)] += 1
                else:
                    standalone["standalone"] += 1
                    hits_by_case[case].extend(hits)
                    for _, tag, _ in hits:
                        tags[tag] += 1

    print("== demotions by reported reason ==")
    for name, count in total.most_common():
        print(f"{name:16s} {count}")
    print(f"{'TOTAL':16s} {sum(total.values())}")
    print()
    print("== reported reason x rules hidden behind it ==")
    for (name, hidden), count in sorted(grouped.items(), key=lambda kv: (-kv[1], kv[0])):
        print(f"{name:16s} {','.join(hidden) if hidden else '-':40s} {count}")
    print()
    print("== byte-scan hits as the reported reason ==")
    for key, count in standalone.most_common():
        print(f"{key:44s} {count}")
    print()
    print(f"== cases whose scan hit stands alone ({len(hits_by_case)}) ==")
    for case, hits in sorted(hits_by_case.items()):
        print(case)
        for user, tag, offset in hits:
            print(f"    user={user:6s} tag={tag:32s} offset={offset}")
    print()
    print("== tags of the stand-alone hits ==")
    for tag, count in tags.most_common():
        print(f"{tag:32s} {count}")


if __name__ == "__main__":
    main()
