#!/usr/bin/env python3
"""Rewrite z-dialect actor dispatch from blockaddress plus indirectbr into a dense switch.

Measurement scaffolding for the switch dispatch decision, kept as a tool because the decision it
serves cannot be made from hand written fixtures: a fixture gets folded before the inliner ever sees
a live dispatch, so the only honest question is what a real module looks like once its dispatch is
changed. This takes the pre-optimization IR the pass emits for a real case, rewrites every function
that still dispatches through an indirect branch, and writes a module that opt can be run on with
the same flags as the original, so the two can be compared instruction for instruction.

The rewrite is deliberately loud. Every shape it expects is asserted, it refuses to finish if any
blockaddress or indirectbr survives in a rewritten function, and it reports how many continuations
and pc store groups it found per function. A silent partial rewrite would produce a measurement that
means nothing, which is the one failure mode worth being paranoid about here.

The pc store is emitted as a single constant store and the dispatch as a switch over the pc with
consecutive constants starting at zero, which is what the pass is expected to emit once continuation
identifiers are dense indexes instead of byte offsets from a label address.

Usage:
  rewrite-dispatch-to-switch.py <input.ll> <output.ll> [--default first|unreachable]

  --default first        route the switch default at continuation zero
  --default unreachable  route it at a fresh block containing unreachable, which is what a validated
                         pc invariant would justify and what the range narrowing of the pc depends on
"""
import argparse
import pathlib
import re
import sys

DEFINE = re.compile(r"^define [^\n]*@([^\s(]+)\([^\n]*\n", re.M)
INDIRECT_BRANCH = re.compile(r"^ *indirectbr ptr (%\w+), \[([^\]]*)\](?:, [^\n]*)?$", re.M)
PC_LOAD = re.compile(r"^ *(%\w+) = load i32, ptr (%\w+), align 4$", re.M)


def pc_store_group(function_name, label):
    """Match one continuation's pc store: label address, minus base, truncated, stored."""
    return (
        r"^( *)(%\w+) = ptrtoint ptr blockaddress\(@{fn}, {label}\) to i64(, [^\n]*)?\n"
        r"\1%\w+ = sub nuw i64 \2, %\w+(, [^\n]*)?\n"
        r"\1%\w+ = trunc i64 %\w+ to i32(, [^\n]*)?\n"
        r"(?:\1%\w+ = getelementptr[^\n]*\n)?"
        r"\1store i32 %\w+, ptr %\w+, align 4(, [^\n]*)?\n").format(
            fn=re.escape(function_name), label=re.escape(label))


def dispatch_helpers(function_name, entry_label, pc_register):
    """The four instruction shapes the old dispatch needs beyond the pc load itself."""
    return (
        r"^ *%\w+ = ptrtoint ptr blockaddress\(@{fn}, {label}\) to i64\n".format(
            fn=re.escape(function_name), label=re.escape(entry_label)),
        r"^ *%\w+ = zext i32 {register} to i64\n".format(register=re.escape(pc_register)),
        r"^ *%\w+ = add nuw i64 %\w+, %\w+(, [^\n]*)?\n",
        r"^ *%\w+ = inttoptr i64 %\w+ to ptr\n",
    )


def rewrite_function(name, body, default_kind):
    text = "".join(body)
    indirect = INDIRECT_BRANCH.search(text)
    if not indirect:
        return body, None
    labels = re.findall(r"label (%\w+)", indirect.group(2))
    assert labels, f"{name}: indirect branch lists no labels"
    load = PC_LOAD.search(text)
    if not load:
        # Zig lowers a sparse switch of its own to a jump table behind an indirect branch, and such a
        # function has nothing to do with actor dispatch: skip it and say so, because a module that
        # still contains indirect branches for other reasons is exactly what the comparison expects.
        print(f"  {name}: skipped, indirect branch without an actor pc load")
        return body, None
    pc_register, pc_field = load.group(1), load.group(2)

    for pattern in dispatch_helpers(name, labels[0], pc_register):
        text, count = re.subn(pattern, "", text, flags=re.M)
        assert count == 1, f"{name}: dispatch helper {pattern!r} matched {count} times"

    if default_kind == "first":
        default = labels[0]
    else:
        # A label definition carries no sigil; only the reference in the switch does.
        block = re.sub(r"\W", "_", name) + "_out_of_range"
        default = "%" + block
        text, count = re.subn(r"^\}\n", block + ":\n  unreachable\n}\n", text, count=1, flags=re.M)
        assert count == 1, f"{name}: could not append the out of range block"

    cases = "".join(f"    i32 {index}, label {label}\n" for index, label in enumerate(labels))
    text, count = re.subn(
        r"^([ ]*)indirectbr[^\n]*\n",
        lambda mo: f"{mo.group(1)}switch i32 {pc_register}, label {default} [\n{cases}{mo.group(1)}  ]\n",
        text, count=1, flags=re.M)
    assert count == 1, f"{name}: switch emission matched {count} times"

    stored = 0
    for index, label in enumerate(labels):
        text, count = re.subn(
            pc_store_group(name, label),
            lambda mo, constant=index: f"{mo.group(1)}store i32 {constant}, ptr {pc_field}, align 4\n",
            text, flags=re.M)
        stored += count
    assert stored == len(labels) - 1, f"{name}: expected {len(labels) - 1} pc stores, rewrote {stored}"
    remaining = text.count("blockaddress")
    assert remaining == 0, f"{name}: {remaining} blockaddress references survived"
    assert "indirectbr" not in text, f"{name}: indirectbr survived"
    return text.splitlines(keepends=True), (len(labels), stored)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("source", help="pre-optimization IR emitted by the pass")
    parser.add_argument("output", help="module to write with dense switch dispatch")
    parser.add_argument("--default", choices=("first", "unreachable"), default="unreachable")
    args = parser.parse_args()

    lines = pathlib.Path(args.source).read_text().splitlines(keepends=True)
    out, index, rewritten = [], 0, 0
    while index < len(lines):
        define = DEFINE.match(lines[index])
        if not define:
            out.append(lines[index])
            index += 1
            continue
        name = define.group(1)
        end = next((j for j in range(index + 1, len(lines)) if lines[j] == "}\n"), None)
        assert end is not None, f"{name}: function body does not terminate"
        body, summary = rewrite_function(name, lines[index:end + 1], args.default)
        if summary:
            rewritten += 1
            print(f"  {name}: continuations={summary[0]} pc_stores_rewritten={summary[1]}")
        out.extend(body)
        index = end + 1

    pathlib.Path(args.output).write_text("".join(out))
    if rewritten == 0:
        print("no dispatcher found: nothing to compare", file=sys.stderr)
        return 1
    print(f"{args.output}: {rewritten} functions rewritten, default={args.default}, no blockaddress left")
    return 0


sys.exit(main())
