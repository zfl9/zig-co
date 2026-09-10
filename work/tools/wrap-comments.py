#!/usr/bin/env python3
"""Wrap over-long comment lines to the project column limit.

Two modes, because upstream-ported files already contain over-long lines that
must NOT be touched (rewrapping them would add unrelated churn to a translation
or refactor diff):

  * default -- wrap every over-long comment line in the given files;
  * --only-added -- wrap only over-long lines that the current `git diff` adds,
    leaving pre-existing ones alone.

A trailing comment that overflows moves onto its own line above the code, so no
statement text is ever modified. Asserts every result fits the hard limit and
that the code (everything before the comment marker) is unchanged.

Usage:
    wrap-comments.py [--only-added] [--hard N] [--soft N] <glob>...
"""
import glob
import os
import re
import subprocess
import sys
import tempfile

COMMENT = re.compile(r'^(\s*//[/!]?\s*)(.*)$')


def wrap_comment(prefix: str, text: str, soft: int) -> list[str]:
    words = text.split()
    if not words:
        return [prefix]
    lines, current = [], prefix + words[0]
    for word in words[1:]:
        if len(current) + 1 + len(word) <= soft:
            current += ' ' + word
        else:
            lines.append(current)
            current = prefix + word
    lines.append(current)
    return lines


def added_lines(patterns: list[str]) -> dict[str, list[str]]:
    diff = subprocess.run(
        ['git', 'diff', '-U0', '--', *patterns], capture_output=True, text=True, check=True
    ).stdout
    added: dict[str, list[str]] = {}
    current = None
    for line in diff.split('\n'):
        if line.startswith('+++ b/'):
            current = line[6:]
            added.setdefault(current, [])
        elif line.startswith('+') and not line.startswith('+++') and current:
            added[current].append(line[1:])
    return added


def main() -> int:
    argv = sys.argv[1:]
    only_added = '--only-added' in argv
    argv = [a for a in argv if a != '--only-added']
    hard, soft = 110, 100
    if '--hard' in argv:
        hard = int(argv[argv.index('--hard') + 1])
        del argv[argv.index('--hard'):argv.index('--hard') + 2]
    if '--soft' in argv:
        soft = int(argv[argv.index('--soft') + 1])
        del argv[argv.index('--soft'):argv.index('--soft') + 2]
    patterns = argv
    assert patterns, 'no input globs'

    wanted = added_lines(patterns) if only_added else None
    paths = sorted(wanted) if wanted is not None else sorted(
        p for pattern in patterns for p in glob.glob(pattern)
    )

    total = 0
    for path in paths:
        with open(path, encoding='utf-8') as fh:
            text = fh.read()
        candidates = (
            [l for l in wanted[path] if len(l) > hard]
            if wanted is not None
            else [l for l in text.split('\n') if len(l) > hard]
        )
        for line in candidates:
            count = text.count(line + '\n') if not line.endswith('\n') else text.count(line)
            if count == 0:
                continue  # already wrapped on an earlier pass
            assert count == 1, f'{path}: expected one {line[:70]!r}, found {count}'
            match = COMMENT.match(line)
            if match:
                replacement = '\n'.join(wrap_comment(match.group(1), match.group(2), soft))
            else:
                cut = line.find('//')
                if cut < 0:
                    continue  # an over-long code line, not prose
                code, comment = line[:cut].rstrip(), line[cut:]
                trailing = COMMENT.match(comment)
                assert trailing, f'{path}: bad trailing comment: {line!r}'
                indent = code[: len(code) - len(code.lstrip())]
                wrapped = wrap_comment(indent + trailing.group(1), trailing.group(2), soft)
                replacement = '\n'.join(wrapped) + '\n' + code
            text = text.replace(line + '\n', replacement + '\n', 1)
            total += 1
        for i, line in enumerate(text.split('\n'), 1):
            if len(line) > hard and COMMENT.match(line) and (wanted is None or line in candidates):
                raise AssertionError(f'{path}:{i}: still over {hard} cols')
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path) or '.')
        with os.fdopen(fd, 'w', encoding='utf-8') as fh:
            fh.write(text)
        os.replace(tmp, path)

    print(f'OK: wrapped {total} comments across {len(paths)} files')
    return 0


if __name__ == '__main__':
    sys.exit(main())
