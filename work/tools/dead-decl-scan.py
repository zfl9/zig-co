#!/usr/bin/env python3
"""Report top-level declarations that nothing in the source tree refers to.

Built for the z_lower.zig retirement work: after a body of code loses its callers, the declarations
that only it used become dead as well, and a fixpoint over "names that appear once (their own
definition)" finds them all. Zig has no name reflection, so the compiler is the final authority: a
name that is still referenced anywhere under src/ fails the build the moment the scan is wrong.

Usage:
    python3 work/tools/dead-decl-scan.py work/zig-src/src/z_lower.zig [--base <git-rev>]

With --base, the scan also runs against that revision and prints which declarations this change
orphaned (the difference), which is what a commit message wants to say.

Known limit: this is a count of names, not a reachability walk, so a function whose only references
are its own recursive calls is reported dead while the names it uses look alive through it.
`loadTailRefOk` was that case, and deleting it also removed `FindWalker`, `isAnyDbgDecoration` and
`isDbgDecoration`. Trace the users of every reported name before deleting it, and let the compiler
confirm the set afterwards: the build, not the scan, is what proves a deletion safe.

Second known limit: only top-level declarations are scanned. Declarations inside a container (a
struct's methods and fields) are invisible even when nothing calls them -- the deleted
`FrameLayout.appendCarriers` and its four `carrier*` accessors were exactly that, and the scan kept
reporting `dead (0)` while they sat unused. Check container bodies by hand (`grep` the name) when a
container loses a feature.
"""

import argparse
import os
import re
import subprocess

SRC_ROOT = 'work/zig-src/src'


def strip_comments(text):
    """Drop line comments outside string literals so mentions in prose cannot keep a name alive."""
    out, i, n, in_str = [], 0, len(text), False
    while i < n:
        c = text[i]
        if in_str:
            if c == '\\':
                out.append(text[i:i + 2])
                i += 2
                continue
            if c == '"':
                in_str = False
            out.append(c)
            i += 1
            continue
        if c == '"':
            in_str = True
            out.append(c)
            i += 1
            continue
        if c == '/' and i + 1 < n and text[i + 1] == '/':
            j = text.find('\n', i)
            i = n if j < 0 else j
            continue
        out.append(c)
        i += 1
    return ''.join(out)


def corpus(except_path):
    blobs = []
    for root, _dirs, files in os.walk(SRC_ROOT):
        for name in files:
            path = os.path.join(root, name)
            if name.endswith('.zig') and path != except_path:
                with open(path) as handle:
                    blobs.append(strip_comments(handle.read()))
    return blobs


def declarations(lines):
    pattern = re.compile(r'^(?:pub )?(?:export )?(fn|const|var|type) ([A-Za-z_][A-Za-z0-9_]*)')
    return [(match.group(2), i) for i, line in enumerate(lines) if (match := pattern.match(line))]


def declaration_end(lines, start):
    """Last line of the declaration opening at `start`: handles `}`, `};`, and single-line forms."""
    head = lines[start]
    if '=' in head and '{' not in head.split('=', 1)[1] and not head.rstrip().endswith('{'):
        return start
    i = start + 1
    while i < len(lines):
        if lines[i] in ('}', '};') or lines[i].startswith('};'):
            return i
        i += 1
    raise AssertionError(f'unterminated declaration at line {start + 1}')


def word_counts(text):
    """Identifier frequency table of one comment-stripped source blob."""
    from collections import Counter
    return Counter(re.findall(r'[A-Za-z_][A-Za-z0-9_]*', text))


def scan(path, revision=None):
    if revision is None:
        with open(path) as handle:
            text = handle.read()
    else:
        text = subprocess.run(
            ['git', 'show', f'{revision}:{path}'],
            capture_output=True,
            text=True,
            check=True,
        ).stdout
    lines = text.split('\n')
    # Inverted index: count every identifier in the rest of the tree once, then each
    # declaration is a dict lookup. Scanning the whole corpus per name crawls on
    # huge trees (Sema.zig timed out); only the target file is recounted per round.
    from collections import Counter
    frozen = Counter()
    for blob in corpus(path):
        frozen.update(word_counts(blob))
    dead = []
    while True:
        live = frozen + word_counts(strip_comments('\n'.join(lines)))
        found = []
        for name, i in declarations(lines):
            if lines[i].strip() == '':
                continue
            if live.get(name, 0) <= 1:
                found.append((name, i))
        if not found:
            return dead
        for name, i in sorted(found, key=lambda item: -item[1]):
            end = declaration_end(lines, i)
            for j in range(i, end + 1):
                lines[j] = ''
            dead.append(name)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('path')
    parser.add_argument('--base', default=None, help='revision to diff the dead set against')
    args = parser.parse_args()

    dead = scan(args.path)
    print(f'dead ({len(dead)}): ' + ' '.join(sorted(dead)))
    if args.base:
        baseline = set(scan(args.path, args.base))
        orphaned = sorted(set(dead) - baseline)
        print(f'orphaned by this change ({len(orphaned)}): ' + ' '.join(orphaned))


if __name__ == '__main__':
    main()
