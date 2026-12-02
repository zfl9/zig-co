"""Facts about a pre-optimization LLVM module, read as line text.

Three gates read the module the engine leaves behind (`ZIG_CO_IR=pre`) because the lowering passes
they pin have no runtime observable: a load count, an alloca's readers, a folded switch's shape.
Each one used to carry its own copy of "which line is a load of which value", and a regex fixed in
one copy does not fix the others. The rules live here, stated once:

- a definition and the line it defines are matched by `LOAD`, `STORE` and `ALLOCA`;
- the pointer operand is the one after the comma (`load i32, ptr %p`, `store i32 %v, ptr %p`).
  A pointee type may itself contain `ptr` (`load ptr, ptr %p`), so the first `ptr` on the line is
  the type half the time and the operand the other;
- `function_body` takes a symbol's body out of the module by its `define` line and the first
  `}` at column zero, and `load_use_count` counts the instructions that name a load's result.

Limits of a line reader, not of the compiler: a trailing `;` comment is not stripped (the engine's
modules print comments on their own lines), and a `%name` inside a string constant would be counted
(no such constant carries one today). Anything structural about `*.zig` source goes through
`source-ast/`; this module is only for the IR the pass emits.
"""

import re

VALUE = r"%[-A-Za-z$._0-9]+"
BLOCK = re.compile(r"^([A-Za-z_][-A-Za-z0-9_.$]*):")
ALLOCA = re.compile(r"^\s*(" + VALUE + r")\s*=\s*alloca\b")
# Both forms anchor on the comma before the operand: `load <ty>, ptr %p` and `store <ty> <v>, ptr %p`.
LOAD = re.compile(r"^\s*(" + VALUE + r")\s*=\s*load\b[^\n]*,\s*ptr\s+(" + VALUE + r")")
STORE = re.compile(r"^\s*store\b[^\n]*,\s*ptr\s+(" + VALUE + r")")


def function_body(ir: str, symbol: str) -> str | None:
    """The body of `symbol` in `ir`, or None when no `define` line names it.

    A `define` without a closing `}` is the module being truncated, not a missing symbol: the caller
    is reading evidence, so this aborts the read instead of answering absence.
    """
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", ir, re.M)
    if match is None:
        return None
    end = ir.find("\n}\n", match.end())
    if end < 0:
        raise ValueError(f"the body of {symbol} never closes: the module is truncated")
    return ir[match.end():end]


def name_pattern(name: str) -> str:
    """A regex matching one SSA name exactly (identifier characters bound both sides)."""
    return r"(?<![-A-Za-z$._0-9])" + re.escape(name) + r"(?![-A-Za-z$._0-9])"


def load_use_count(body: str, load_line: str) -> int:
    """How many instructions name the value this load defines (the load's own line excluded)."""
    result = load_line.split("=", 1)[0].strip()
    if not result.startswith("%"):
        return 0
    pattern = name_pattern(result)
    stripped = load_line.strip()
    return sum(1 for line in body.splitlines() if re.search(pattern, line) and line.strip() != stripped)


def load_result_is_read(body: str, load_line: str) -> bool:
    """Whether some other instruction in the body names the value this load defines.

    Existence in the right block says where the load stands, not that anyone reads it: a reader
    whose operand an earlier rewrite already replaced leaves its own load dead, and a dead load is
    exactly what a placement that did not happen looks like.
    """
    return load_use_count(body, load_line) > 0
