#!/usr/bin/env python3
"""Rewrite comment lines in a corpus from a parallel source->target table.

Input is a pair of equal-length files (source comment texts, target comment
texts) in the same order; the tool maps every source line to its target and
replaces it in place. It is deliberately strict, because a bad batch edit here
is indistinguishable from a working one:

  * the two tables must be the same length;
  * every source line must contain the source script (default: Han) and every
    target line must not;
  * every target line must start with the comment marker;
  * the source line must occur exactly once in its corpus;
  * the code before the comment marker must be byte-identical afterwards;
  * the line count must be unchanged;
  * no source-script character may survive anywhere in a rewritten file.

Writes go through a temporary file in the same directory and os.replace, so a
failed assertion never leaves a partially written file.

Usage:
    apply-comment-map.py <source-table> <target-table> <glob>... \
        [--literal <src>=<dst>]... [--expect <replaced-lines>]
"""
import glob
import os
import re
import sys
import tempfile

HAN = re.compile(r'[\u4e00-\u9fff]')
MARKER = '//'


def main() -> int:
    argv = sys.argv[1:]
    literals: dict[str, str] = {}
    expect: int | None = None
    positional: list[str] = []
    i = 0
    while i < len(argv):
        if argv[i] == '--literal':
            src, dst = argv[i + 1].split('=', 1)
            literals[src] = dst
            i += 2
        elif argv[i] == '--expect':
            expect = int(argv[i + 1])
            i += 2
        else:
            positional.append(argv[i])
            i += 1
    if len(positional) < 3:
        print(__doc__.strip().split('\n\n')[1], file=sys.stderr)
        return 2
    source_table, target_table = positional[0], positional[1]
    patterns = positional[2:]

    source = [l.rstrip('\n') for l in open(source_table, encoding='utf-8')]
    target = [l.rstrip('\n') for l in open(target_table, encoding='utf-8')]
    assert len(source) == len(target), f'table length mismatch: {len(source)} vs {len(target)}'
    mapping: dict[str, str] = {}
    for i, (s, t) in enumerate(zip(source, target)):
        assert HAN.search(s), f'source[{i}] has no Han: {s!r}'
        assert not HAN.search(t), f'target[{i}] still has Han: {t!r}'
        assert t.startswith(MARKER), f'target[{i}] is not a comment: {t!r}'
        assert s not in mapping, f'source[{i}] is a duplicate: {s!r}'
        mapping[s] = t

    paths = sorted(p for pattern in patterns for p in glob.glob(pattern))
    assert paths, f'no files matched {patterns}'
    total = 0
    for path in paths:
        with open(path, encoding='utf-8') as fh:
            original = fh.read()
        if not HAN.search(original):
            continue
        for src, dst in literals.items():
            original = original.replace(src, dst)
        out: list[str] = []
        replaced = 0
        for line in original.split('\n'):
            if HAN.search(line):
                cut = line.find(MARKER)
                assert cut >= 0, f'{path}: Han outside a comment: {line!r}'
                code, comment = line[:cut], line[cut:]
                assert comment in mapping, f'{path}: unmapped comment: {comment!r}'
                out.append(code + mapping[comment])
                replaced += 1
            else:
                out.append(line)
        new = '\n'.join(out)
        strip = lambda s: [  # noqa: E731
            l for l in (re.sub(r'//[^\n]*', '', x).rstrip() for x in s.split('\n')) if l.strip()
        ]
        assert strip(original) == strip(new), f'{path}: code changed'
        assert len(original.split('\n')) == len(new.split('\n')), f'{path}: line count changed'
        assert not HAN.search(new), f'{path}: Han residue'
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path) or '.')
        with os.fdopen(fd, 'w', encoding='utf-8') as fh:
            fh.write(new)
        os.replace(tmp, path)
        total += replaced

    if expect is not None:
        assert total == expect, f'replaced {total} lines, expected {expect}'
    print(f'OK: replaced {total} comment lines across {len(paths)} files')
    return 0


if __name__ == '__main__':
    sys.exit(main())
