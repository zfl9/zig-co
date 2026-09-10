#!/usr/bin/env python3
"""Align a translated comment list against its source list.

Translation discipline: one source comment line maps to exactly one target
comment line. Merging or splitting a pair shifts every following mapping
*silently*, so a positional check cannot catch it. This tool recovers the true
alignment by sequence alignment (Needleman-Wunsch style, scored on ASCII
identifier overlap) and reports which source lines have no target and which
target lines are extra.

Usage:
    comment-align.py <source-list> <target-list> [--dump <out>]

Inputs are one comment per line (leading '//' kept), typically produced by
extracting every Chinese line of a corpus. With --dump, it writes the target
list re-ordered to match the source list, with @@MISSING@@ placeholders, so a
missing translation can be filled in place.

Exit status is 1 when any pair is missing or extra, so the tool can gate a
translation commit.
"""
import re
import sys

IDENTIFIER = re.compile(r'[A-Za-z_][A-Za-z0-9_]{2,}|\d{2,}')

# Common English words carry no signal and would produce false matches between
# unrelated prose lines; drop them from every signature.
STOPWORDS = frozenset("""
the and with for not but its from that this into over after before value expected
segment frame slot path code case test when only then than same each which where
bound boundary fix root cause out per are was has have one two all any empty
under must does onto via use used uses
""".split())


def signature(text: str) -> set[str]:
    return {t.lower() for t in IDENTIFIER.findall(text)} - STOPWORDS


def align(source: list[str], target: list[str]) -> list[tuple[str, int, int]]:
    """Return the alignment as (kind, source_idx, target_idx) triples."""
    src_sigs = [signature(s) for s in source]
    tgt_sigs = [signature(t) for t in target]
    n, m = len(source), len(target)
    gap = -2
    dp = [[0] * (m + 1) for _ in range(n + 1)]
    back = [[None] * (m + 1) for _ in range(n + 1)]
    for i in range(1, n + 1):
        dp[i][0] = dp[i - 1][0] + gap
        back[i][0] = 'up'
    for j in range(1, m + 1):
        dp[0][j] = dp[0][j - 1] + gap
        back[0][j] = 'left'
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            shared = len(src_sigs[i - 1] & tgt_sigs[j - 1])
            best = dp[i - 1][j - 1] + (shared if shared else -1)
            step = 'diag'
            if dp[i - 1][j] + gap > best:
                best, step = dp[i - 1][j] + gap, 'up'
            if dp[i][j - 1] + gap > best:
                best, step = dp[i][j - 1] + gap, 'left'
            dp[i][j], back[i][j] = best, step
    i, j = n, m
    path: list[tuple[str, int, int]] = []
    while i > 0 or j > 0:
        step = back[i][j]
        if step == 'diag':
            path.append(('pair', i - 1, j - 1))
            i, j = i - 1, j - 1
        elif step == 'up':
            path.append(('source_only', i - 1, -1))
            i -= 1
        else:
            path.append(('target_only', -1, j - 1))
            j -= 1
    path.reverse()
    return path


def main() -> int:
    argv = sys.argv[1:]
    dump_path = None
    positional: list[str] = []
    i = 0
    while i < len(argv):
        if argv[i] == '--dump':
            dump_path = argv[i + 1]
            i += 2
        else:
            positional.append(argv[i])
            i += 1
    if len(positional) != 2:
        print(__doc__.strip().split('\n\n')[1], file=sys.stderr)
        return 2
    source = [l.rstrip('\n') for l in open(positional[0], encoding='utf-8')]
    target = [l.rstrip('\n') for l in open(positional[1], encoding='utf-8')]
    path = align(source, target)
    pairing = {s: t for kind, s, t in path if kind == 'pair'}
    source_only = [s for kind, s, _ in path if kind == 'source_only']
    target_only = [t for kind, _, t in path if kind == 'target_only']

    print(f'source lines: {len(source)}  target lines: {len(target)}')
    print(f'paired: {len(pairing)}  source-only (missing translation): {len(source_only)}'
          f'  target-only (extra): {len(target_only)}')
    for idx in source_only[:10]:
        print(f'  missing {idx + 1}: {source[idx][:100]}')
    for idx in target_only[:10]:
        print(f'  extra   {idx + 1}: {target[idx][:100]}')

    if dump_path:
        with open(dump_path, 'w', encoding='utf-8') as fh:
            for i, line in enumerate(source):
                fh.write(target[pairing[i]] + '\n' if i in pairing else '@@MISSING@@\n')
        print(f'wrote alignment to {dump_path}')

    return 1 if (source_only or target_only) else 0


if __name__ == '__main__':
    sys.exit(main())
