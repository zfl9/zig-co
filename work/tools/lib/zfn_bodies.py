#!/usr/bin/env python3
"""Locate a zfn's body in Zig source: where it opens, where it closes, and what it says.

`census/census-spawn-meta.py` is the caller: it reads every `@spawn` in the corpus and needs the
body of the enclosing zfn, with comments stripped so prose about a construct does not read as a use
of it. `zfn_bodies` yields (name, body) pairs; `body_open`/`matching_brace` are the span primitives.

The subtle part is finding the body brace. Naively taking the first `{` after the parameter
list lands on the error-set brace of a fallible return type (`error{OutOfMemory}!u32`), so the
scan skips balanced groups introduced by a type keyword (`error{...}`, and the anonymous
`struct`/`union`/`enum`/`opaque` forms) and takes the next brace as the body.
"""
import re

TYPE_KEYWORDS = ("error", "struct", "union", "enum", "opaque")


def skip_string(src: str, i: int) -> int:
    """Return the index just past the string literal starting at `i`."""
    quote = src[i]
    i += 1
    while i < len(src):
        if src[i] == "\\":
            i += 2
            continue
        if src[i] == quote:
            return i + 1
        i += 1
    return i


def param_close(src: str, open_paren: int) -> int:
    """Return the index just past the parameter list that starts at `open_paren`."""
    depth = 0
    i = open_paren
    while i < len(src):
        char = src[i]
        if char in "\"'":
            i = skip_string(src, i)
            continue
        if char == "(":
            depth += 1
        elif char == ")":
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    return -1


def matching_brace(src: str, open_brace: int) -> int:
    """Return the index of the `}` closing the `{` at `open_brace`, or -1."""
    depth = 0
    i = open_brace
    while i < len(src):
        char = src[i]
        if char in "\"'":
            i = skip_string(src, i)
            continue
        if char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return -1


def body_open(src: str, after_params: int) -> int:
    """Return the index of the function body's `{`, or -1."""
    i = after_params
    while i < len(src):
        char = src[i]
        if char in "\"'":
            i = skip_string(src, i)
            continue
        if char == "{":
            back = i - 1
            while back >= 0 and src[back].isspace():
                back -= 1
            word_end = back + 1
            while back >= 0 and (src[back].isalnum() or src[back] == "_"):
                back -= 1
            if src[back + 1 : word_end] in TYPE_KEYWORDS:
                close = matching_brace(src, i)
                if close < 0:
                    return -1
                i = close + 1
                continue
            return i
        if char == "}" or char == ";":
            # A declaration has no body brace: leave the caller to skip it.
            return -1
        i += 1
    return -1


def zfn_bodies(src: str):
    """Yield (start, end, name, body) for every `zfn` declaration, braces matched."""
    for match in re.finditer(r"\bzfn\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(", src):
        close = param_close(src, match.end() - 1)
        if close < 0:
            continue
        open_brace = body_open(src, close)
        if open_brace < 0:
            continue
        end = matching_brace(src, open_brace)
        if end < 0:
            continue
        yield match.start(), end + 1, match.group(1), src[open_brace : end + 1]


def strip_comments(body: str) -> str:
    """Drop `//` line comments, ignoring marker characters inside string literals."""
    out = []
    i = 0
    while i < len(body):
        char = body[i]
        if char in "\"'":
            end = skip_string(body, i)
            out.append(body[i:end])
            i = end
            continue
        if char == "/" and i + 1 < len(body) and body[i + 1] == "/":
            while i < len(body) and body[i] != "\n":
                i += 1
            continue
        out.append(char)
        i += 1
    return "".join(out)
