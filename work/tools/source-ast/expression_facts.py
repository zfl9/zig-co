"""Query the expression facts of one source file.

The index emits, for every file, the member reads (`receiver.name`), the bracket reads
(`base[operand + operand]`, flagged when the bracket is a range) and the parenthesized
groups with an ordinary callee (`callee(arg)`) that the lexer found there. Each fact is a set of
spans into the source, so the text a gate reasons about comes from the file the gate already
read, and a comment or a string literal can never appear in one: the lexer saw a comment
token, not a dot.

A fact is a shape, not a meaning. Whether a parenthesized group is a call or a function
signature, and which shape a gate may rely on, is the consumer's judgment; the span filter is
how a consumer says "only inside this switch arm".

Every span here is a byte offset, so the text is cut by `SourceText` and never by a decoded
`str`: a file with one non-ASCII character before a span makes the two disagree by one position
per byte, and a wrong-but-plausible slice reports a verdict instead of an error.
"""

from __future__ import annotations

import bisect
from typing import Any, Iterable

from zig_source_ast_client import SourceText

Span = dict[str, int]
Fact = dict[str, Any]


def collapsed(source: "SourceText", span: Span) -> str:
    """Return the span's text with whitespace removed.

    Whitespace inside a token run cannot change what the run is, so dropping it makes a
    comparison independent of formatting without making it fuzzy: two different expressions
    still differ in the text that remains.
    """
    if span["end"] <= span["start"]:
        return ""
    return source.collapsed(span)


class Expressions:
    """The expression facts of one file, queried by span and by kind."""

    def __init__(self, record: dict[str, Any], source: SourceText) -> None:
        self.source = source
        self._facts: list[Fact] = list(record["token_facts"])
        self._facts.sort(key=lambda fact: (fact["span"]["start"], fact["span"]["end"]))
        self._starts = [fact["span"]["start"] for fact in self._facts]

    def within(self, span: Span) -> list[Fact]:
        """Return the facts whose whole expression lies inside the span."""
        first = bisect.bisect_left(self._starts, span["start"])
        selected: list[Fact] = []
        for fact in self._facts[first:]:
            if fact["span"]["start"] >= span["end"]:
                break
            if fact["span"]["end"] <= span["end"]:
                selected.append(fact)
        return selected

    def of_kind(self, span: Span, kind: str) -> list[Fact]:
        """Return the facts of one kind inside the span."""
        return [fact for fact in self.within(span) if fact["kind"] == kind]

    def text(self, span: Span) -> str:
        """Return this file's text for a span."""
        return collapsed(self.source, span)

    def parts(self, fact: Fact) -> list[str]:
        """Return the fact's top-level operands or arguments as text."""
        return [self.text(part) for part in fact["parts"]]

    def names(self, spans: Iterable[Span]) -> list[str]:
        """Return the text of the given name spans, in order."""
        return [self.text(span) for span in spans]

    def members_on(self, span: Span, base: str) -> list[Fact]:
        """Return the member reads inside the span whose receiver is this text."""
        return [fact for fact in self.of_kind(span, "member") if self.text(fact["base"]) == base]

    def indexes_on(self, span: Span, base: str) -> list[Fact]:
        """Return the bracket reads inside the span whose receiver is this text."""
        return [fact for fact in self.of_kind(span, "index") if self.text(fact["base"]) == base]

    def calls_named(self, span: Span, callee: str) -> list[Fact]:
        """Return the parenthesized groups inside the span with this callee name."""
        return [fact for fact in self.of_kind(span, "call") if self.text(fact["name"]) == callee]
