"""Blank out the comments and string literals of Zig source, keeping every offset.

A caller that searches source text for a token must not match inside prose or a literal: a `//`
comment that mentions `@spawn` is not a spawn, and a doc comment quoting a declaration is not a
reference to it. Blanking rather than deleting is the point -- the result has the same length as
the input, so an offset found in the blanked text is the offset in the real file, and a caller can
report a line number without translating anything.

Where the answer has to be exact -- a function's body, a declaration's type, whether a function is
a `zfn` -- the source index is the answer and this module is not: `work/tools/source-ast/` parses
with the compiler's own parser and publishes spans, so nothing here has to know that `error{...}`
opens a brace that is not a body. This module exists for the one question the index does not
answer, which is "what does this text say once prose is removed".
"""

NESTING_NONE = 0


def strip_comments(text: str) -> str:
    """Replace comments and literals with spaces, preserving newlines and length.

    Zig's nested block comments are handled with a depth counter; a multiline string (`\\\\`) runs to
    the end of its line. Every replaced byte becomes one space and every newline stays, so
    `len(result) == len(text)` and a line number computed on the result is the line in the file.
    """
    out: list[str] = []
    i = 0
    n = len(text)
    block_depth = NESTING_NONE
    while i < n:
        char = text[i]
        following = text[i + 1] if i + 1 < n else ""
        if block_depth:
            if char == "/" and following == "*":
                block_depth += 1
                out.extend("  ")
                i += 2
            elif char == "*" and following == "/":
                block_depth -= 1
                out.extend("  ")
                i += 2
            else:
                out.append("\n" if char == "\n" else " ")
                i += 1
            continue
        if char == "/" and following == "/":
            while i < n and text[i] != "\n":
                out.append(" ")
                i += 1
            continue
        if char == "/" and following == "*":
            block_depth = 1
            out.extend("  ")
            i += 2
            continue
        if char == "\\" and following == "\\":
            while i < n and text[i] != "\n":
                out.append(" ")
                i += 1
            continue
        if char == '"':
            out.append(" ")
            i += 1
            while i < n:
                if text[i] == "\\":
                    out.extend("  " if i + 1 < n else " ")
                    i += 2
                    continue
                if text[i] == "\n":
                    break
                terminated = text[i] == '"'
                out.append(" ")
                i += 1
                if terminated:
                    break
            continue
        out.append(char)
        i += 1
    return "".join(out)
