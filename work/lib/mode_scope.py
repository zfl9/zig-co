"""Read a case's declared optimize-mode scope from a whole-line comment directive.

The directive is corpus metadata, not program structure: it says which optimize modes a case can
hold in, so the plan generator can leave it out of a compilation unit that would otherwise report
one false red per release run. That is why this module reads text: "what does this comment say" is
exactly the question `strip_comments` answers, and the source index publishes no comment facts at
all. The bound against false hits is the line's shape, not a parser: a directive counts only when
the whole line is `// mode-scope: <scope>`, so code, a trailing comment, or a doc comment quoting
the spelling cannot exclude a case.

One shape this scan cannot separate from a real directive is a multiline string whose line happens
to be spelled `// mode-scope: <scope>`. A false exclusion is caught downstream: the `mode-scope`
gate compiles every marked case in an excluded mode and requires it to fail there, so a case that
holds anyway turns the gate red and asks for the marker to be removed.
"""

from __future__ import annotations

import re

from strip_comments import strip_comments

# The compiler's own mode names (std.builtin.OptimizeMode), because they are the spelling the
# matrix accepts in `-O<mode>` and what the generator's --optimize-mode receives.
MODES = ("Debug", "ReleaseSafe", "ReleaseFast", "ReleaseSmall")

# The modes whose runtime safety checks are off (Sema.wantSafetyByMode). The scope dimension is
# safety, not "release": ReleaseSafe keeps the checks on and must still run a safety-only case.
SAFETY_OFF_MODES = frozenset(("ReleaseFast", "ReleaseSmall"))

SCOPES = ("all", "safety-only")

_DIRECTIVE = "mode-scope:"
_LINE = re.compile(r"^//\s*mode-scope:\s*(\S+)\s*$")


class ModeScopeError(ValueError):
    """A directive that is present but cannot be read, so the case must not run unclassified."""


def safety_on(mode: str) -> bool:
    return mode not in SAFETY_OFF_MODES


def read(text: str, label: str) -> str:
    """Return the scope declared by `text` (`all` when there is no directive).

    `label` names the file in error messages. A line that mentions the term but is not the
    directive is an error when it is entirely a comment -- a near-miss spelling must not degrade
    into "no marker" and let a safety-only case run in a release matrix -- and is ignored when it
    is code (a string or a trailing comment is not an attempt to declare anything).
    """
    blanked = strip_comments(text).splitlines()
    scope: str | None = None
    first_line = 0
    for lineno, (raw, code) in enumerate(zip(text.splitlines(), blanked), 1):
        if _DIRECTIVE not in raw:
            continue
        stripped = raw.strip()
        match = _LINE.match(stripped)
        if match is None:
            if not code.strip() and stripped.startswith("//"):
                raise ModeScopeError(
                    f"{label}:{lineno}: malformed mode scope directive "
                    f"(write `// mode-scope: {'|'.join(SCOPES)}` on its own line)"
                )
            continue
        if scope is not None:
            raise ModeScopeError(
                f"{label}:{lineno}: duplicate mode scope directive (the first is on line {first_line})"
            )
        value = match.group(1)
        if value not in SCOPES:
            raise ModeScopeError(
                f"{label}:{lineno}: unknown mode scope '{value}' (expected {'|'.join(SCOPES)})"
            )
        scope = value
        first_line = lineno
    return scope or "all"
