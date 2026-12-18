const std = @import("std");
const source_ast = @import("zig_source_ast.zig");

const Ast = source_ast.Ast;
const Span = source_ast.Span;
const TokenTag = std.zig.Token.Tag;

/// One expression fact, carried as spans only: the source stays on disk and the consumer
/// resolves the text, so the JSON never duplicates it and a fact can never quote a
/// substring the lexer did not see.
pub const Fact = struct {
    kind: Kind,
    /// The whole expression: `base.field`, `base[...]`, `callee(...)` or `.{ ... }`.
    span: Span,
    /// What the expression hangs off: the run before the dot or the bracket, the callee for
    /// a call. Empty when the expression has no such prefix.
    base: Span,
    /// The member name after a dot, or the callee before a call's bracket.
    name: Span,
    /// The token immediately left of a member dot, so a consumer can tell a member read off
    /// an index from one read off a plain identifier.
    left: Span,
    /// Top-level operands of an index (split on `+`), arguments of a call (split on `,`), or
    /// the field designators of a struct literal, in source order.
    parts: []const Span,
    /// The single token each struct-literal designator assigns, parallel to `parts`. A
    /// designator assigned an expression rather than a token gets the empty span.
    values: []const Span,
    /// An index whose bracket holds a range (`[a..b]`), which is a slice, not an element read.
    is_slice: bool,
    /// For a call: one entry per argument, in argument order and parallel to `parts`, describing
    /// the string literals that argument is built from.
    arg_literals: []const LiteralRun,
};

/// The literal half of one call argument.
///
/// An argument is usually either a literal (`log.debug("a: {s}", .{x})`) or a concatenation that
/// starts with one (`log.debug("a: " ++ fmt, .{x})`). Both print a format string whose head is
/// source text, and the difference matters: the first is the whole format, the second continues
/// with a value the bridge cannot see. `complete` is that distinction, so a consumer never has to
/// guess whether it is looking at the entire string or at its head.
///
/// The span covers the literal tokens as written, not their decoded value. Decoding is
/// `std.zig.string_literal.parseWrite`'s job and a fact carrying a decoded copy would be a second
/// decoder to keep in step with the compiler's.
pub const LiteralRun = struct {
    /// The run of `string_literal` tokens at the head of the argument, joined by `++`. Empty when
    /// the argument does not start with a literal (`@tagName(tag)`, `fmt`, `"a" ++ x ++ "b"`'s
    /// middle is not reachable, so a run stops at the first non-literal operand).
    span: Span,
    /// True when the run is the entire argument. False when a `++` continues past it, which is
    /// how `"failure: {s} " ++ fmt` reports a format head rather than a whole format.
    complete: bool,
};

pub const Kind = enum {
    /// `receiver.name`
    member,
    /// `base[operand + operand]`
    index,
    /// `callee(arg, arg)`
    call,
    /// `.{ .name = value, ... }`
    struct_literal,
    /// `[_]T{ elem, ... }`, the typed list literal: a tag set, a matrix, a sentinel list.
    array_literal,
};

const empty_span = Span{ .start = 0, .end = 0 };

pub fn deinit(facts: *std.ArrayList(Fact), allocator: std.mem.Allocator) void {
    for (facts.items) |fact| {
        allocator.free(fact.parts);
        allocator.free(fact.values);
        allocator.free(fact.arg_literals);
    }
    facts.deinit(allocator);
}

/// Build the expression facts of one file by walking its token stream.
///
/// Tokens, not characters and not a second parser: the AST already lexed the file, so a
/// comment or a string literal can never contribute a `.name`, a bracket or a `+` here, and
/// every fact is anchored to a real token rather than to a line window. The shapes are the
/// ones the AIR gates reason about (member reads, extra-table indexing, calls); anything else
/// in the file yields no fact, and a consumer that needs a shape this does not carry has to
/// say so rather than read prose that looks like code.
pub fn build(allocator: std.mem.Allocator, document: *const source_ast.Document) !std.ArrayList(Fact) {
    var facts: std.ArrayList(Fact) = .empty;
    errdefer deinit(&facts, allocator);

    const tree = &document.tree;
    const tags = tree.tokens.items(.tag);
    const token_count = tags.len;

    var token_index: u32 = 0;
    while (token_index < token_count) : (token_index += 1) {
        switch (tags[token_index]) {
            .period => {
                if (token_index + 1 >= token_count) continue;
                if (tags[token_index + 1] != .identifier) continue;
                if (token_index == 0) continue;
                const base_start = runStart(tree, token_index);
                try facts.append(allocator, .{
                    .kind = .member,
                    .span = .{
                        .start = tree.tokenStart(base_start),
                        .end = tree.tokenStart(token_index + 1) + nameLen(tree, token_index + 1),
                    },
                    .base = receiverSpan(tree, base_start, token_index),
                    .name = spanOfToken(tree, token_index + 1),
                    .left = spanOfToken(tree, token_index - 1),
                    .parts = &.{},
                    .values = &.{},
                    .is_slice = false,
                    .arg_literals = &.{},
                });
            },
            .l_bracket => {
                if (token_index == 0) continue;
                const close = closingPair(tree, token_index, .l_bracket, .r_bracket) orelse continue;
                const base_start = runStart(tree, token_index);
                try facts.append(allocator, .{
                    .kind = .index,
                    .span = .{
                        .start = tree.tokenStart(base_start),
                        .end = tree.tokenStart(close) + @as(u32, @intCast(tree.tokenSlice(close).len)),
                    },
                    .base = receiverSpan(tree, base_start, token_index),
                    .name = empty_span,
                    .left = spanOfToken(tree, token_index - 1),
                    .parts = try splitTopLevel(allocator, tree, token_index + 1, close, .plus),
                    .values = &.{},
                    .is_slice = hasTopLevel(tree, token_index + 1, close, .ellipsis2),
                    .arg_literals = &.{},
                });
            },
            .l_paren => {
                const close = closingPair(tree, token_index, .l_paren, .r_paren) orelse continue;
                const callee = calleeToken(tree, token_index);
                try facts.append(allocator, .{
                    .kind = .call,
                    .span = .{
                        .start = if (callee) |name| tree.tokenStart(name) else tree.tokenStart(token_index),
                        .end = tree.tokenStart(close) + @as(u32, @intCast(tree.tokenSlice(close).len)),
                    },
                    .base = if (callee) |name| spanOfToken(tree, name) else empty_span,
                    .name = if (callee) |name| spanOfToken(tree, name) else empty_span,
                    .left = empty_span,
                    .parts = try splitTopLevel(allocator, tree, token_index + 1, close, .comma),
                    .values = &.{},
                    .is_slice = false,
                    .arg_literals = try argumentLiterals(allocator, tree, token_index + 1, close),
                });
            },
            .l_brace => {
                // A struct literal opens with `.` then `{`; a typed list literal opens with
                // `[_]T` then `{`; a block or a struct body does neither, so the tokens in
                // front of the brace tell the three apart.
                if (token_index == 0) continue;
                const close = closingPair(tree, token_index, .l_brace, .r_brace) orelse continue;
                if (tags[token_index - 1] == .period) {
                    const designators = try structDesignators(allocator, tree, token_index + 1, close);
                    try facts.append(allocator, .{
                        .kind = .struct_literal,
                        .span = .{
                            .start = tree.tokenStart(token_index - 1),
                            .end = tree.tokenStart(close) + @as(u32, @intCast(tree.tokenSlice(close).len)),
                        },
                        .base = spanOfToken(tree, token_index - 1),
                        .name = empty_span,
                        .left = spanOfToken(tree, token_index - 2),
                        .parts = designators.names,
                        .values = designators.values,
                        .is_slice = false,
                        .arg_literals = &.{},
                    });
                } else if (typedListUnderscore(tree, tags, token_index)) |underscore| {
                    // `[_]` is three tokens, so the type run starts two past the underscore and
                    // the literal itself starts one before it. The fact's base is the type run,
                    // so a consumer can read which list this is without the elements having to
                    // spell it out.
                    const type_start = underscore + 2;
                    try facts.append(allocator, .{
                        .kind = .array_literal,
                        .span = .{
                            .start = tree.tokenStart(underscore - 1),
                            .end = tree.tokenStart(close) + @as(u32, @intCast(tree.tokenSlice(close).len)),
                        },
                        .base = spanOfTokens(tree, type_start, token_index - 1),
                        .name = spanOfToken(tree, token_index - 1),
                        .left = spanOfToken(tree, token_index - 2),
                        .parts = try splitTopLevel(allocator, tree, token_index + 1, close, .comma),
                        .values = &.{},
                        .is_slice = false,
                        .arg_literals = &.{},
                    });
                }
            },
            else => {},
        }
    }

    return facts;
}

/// Return the `_` of a `[_]` type prefix when the brace at `brace` opens a typed list literal.
///
/// The discriminator is that prefix: a struct body is named (`struct {`), a block is preceded
/// by a keyword or by a condition's closing bracket, and only a list literal walks back over a
/// type run to the `_` between two brackets. Reading it this way keeps a struct body from
/// arriving as a list of its own field types.
fn typedListUnderscore(tree: *const Ast, tags: []const TokenTag, brace: u32) ?u32 {
    var token = brace;
    while (token > 0) {
        token -= 1;
        switch (tags[token]) {
            .identifier => {
                // `_` lexes as an identifier here, so the prefix is recognized by its text.
                if (std.mem.eql(u8, tree.tokenSlice(token), "_")) {
                    return if (token > 0 and tags[token - 1] == .l_bracket) token else null;
                }
            },
            .period, .r_bracket, .r_paren, .asterisk, .question_mark => {},
            else => return null,
        }
    }
    return null;
}

fn spanOfToken(tree: *const Ast, token: u32) Span {
    return .{
        .start = tree.tokenStart(token),
        .end = tree.tokenStart(token) + @as(u32, @intCast(tree.tokenSlice(token).len)),
    };
}

fn spanOfTokens(tree: *const Ast, first: u32, last: u32) Span {
    return .{ .start = tree.tokenStart(first), .end = spanOfToken(tree, last).end };
}

/// The run a dot or bracket hangs off, or the empty span when there is none: a type bracket
/// (`[]u32`), a slice bound (`[:0]`) and an array literal all open with a bare bracket, and
/// a fact that has no receiver says so instead of claiming one.
fn receiverSpan(tree: *const Ast, run_first: u32, token: u32) Span {
    if (run_first >= token) return empty_span;
    return spanOfTokens(tree, run_first, token - 1);
}

fn nameLen(tree: *const Ast, token: u32) u32 {
    return @as(u32, @intCast(tree.tokenSlice(token).len));
}

const Designators = struct {
    names: []const Span,
    values: []const Span,
};

/// Collect the `.name = value` designators of a struct literal body, at brace depth zero.
/// A designator assigned an expression rather than a single token records the empty span for
/// its value, so a consumer that needs a literal sees that there is none.
fn structDesignators(
    allocator: std.mem.Allocator,
    tree: *const Ast,
    first: u32,
    last: u32,
) !Designators {
    const tags = tree.tokens.items(.tag);
    var names: std.ArrayList(Span) = .empty;
    errdefer names.deinit(allocator);
    var values: std.ArrayList(Span) = .empty;
    errdefer values.deinit(allocator);

    var depth: u32 = 0;
    var token = first;
    while (token + 1 < last) : (token += 1) {
        switch (tags[token]) {
            .l_brace, .l_bracket, .l_paren => depth += 1,
            .r_brace, .r_bracket, .r_paren => {
                if (depth > 0) depth -= 1;
            },
            else => {},
        }
        if (depth != 0) continue;
        if (tags[token] != .period) continue;
        if (tags[token + 1] != .identifier) continue;
        if (tags[token + 2] != .equal) continue;
        try names.append(allocator, spanOfToken(tree, token + 1));
        try values.append(allocator, designatorValue(tree, tags, token + 3, last));
    }
    return .{ .names = try names.toOwnedSlice(allocator), .values = try values.toOwnedSlice(allocator) };
}

/// The span of the value a designator assigns, when that value is a literal token or a
/// dotted name (`.add`, `.@"try"`); anything longer is an expression the consumer has to
/// judge for itself, so it gets the empty span.
fn designatorValue(tree: *const Ast, tags: []const TokenTag, value: u32, last: u32) Span {
    if (value >= last or !startsValue(tags[value])) return empty_span;
    if (tags[value] == .period) {
        if (value + 1 >= last) return empty_span;
        return switch (tags[value + 1]) {
            .identifier, .builtin => spanOfTokens(tree, value, value + 1),
            else => empty_span,
        };
    }
    return spanOfToken(tree, value);
}

fn startsValue(tag: TokenTag) bool {
    return switch (tag) {
        .identifier,
        .builtin,
        .string_literal,
        .period,
        .period_asterisk,
        .number_literal,
        .char_literal,
        .l_brace,
        .l_bracket,
        .l_paren,
        => true,
        else => false,
    };
}

/// Walk back over the expression a dot, bracket or bracket pair hangs off: identifier and
/// dot runs continue it, and a closed bracket or paren contributes its whole group. The
/// result is the first token of that run, so the fact's base span is exact source.
fn runStart(tree: *const Ast, token: u32) u32 {
    var start = token;
    while (start > 0) {
        const previous = start - 1;
        switch (tree.tokens.items(.tag)[previous]) {
            .identifier, .period => start = previous,
            .r_bracket => {
                start = openingPair(tree, previous, .l_bracket, .r_bracket) orelse return start;
            },
            .r_paren => {
                start = openingPair(tree, previous, .l_paren, .r_paren) orelse return start;
            },
            else => return start,
        }
    }
    return start;
}

/// The closing token of the group an opening bracket starts, or null when the file ends
/// without one.
fn closingPair(tree: *const Ast, open: u32, open_tag: TokenTag, close_tag: TokenTag) ?u32 {
    const tags = tree.tokens.items(.tag);
    var depth: u32 = 0;
    var token = open;
    while (token < tags.len) : (token += 1) {
        if (tags[token] == open_tag) {
            depth += 1;
        } else if (tags[token] == close_tag) {
            depth -= 1;
            if (depth == 0) return token;
        }
    }
    return null;
}

/// The opening token of the group a closing bracket ends, or null when the file starts
/// without one.
fn openingPair(tree: *const Ast, close: u32, open_tag: TokenTag, close_tag: TokenTag) ?u32 {
    const tags = tree.tokens.items(.tag);
    var depth: u32 = 0;
    var token = close;
    while (true) {
        if (tags[token] == close_tag) {
            depth += 1;
        } else if (tags[token] == open_tag) {
            depth -= 1;
            if (depth == 0) return token;
        }
        if (token == 0) return null;
        token -= 1;
    }
}

/// The identifier a call hangs off, or null for a call whose callee is not a plain name
/// (a parenthesized expression, for instance). A null callee is a fact the consumer sees as
/// an unnamed call rather than one it silently attributes to whatever precedes it.
fn calleeToken(tree: *const Ast, open: u32) ?u32 {
    if (open == 0) return null;
    const previous = open - 1;
    return switch (tree.tokens.items(.tag)[previous]) {
        .identifier, .builtin => previous,
        else => null,
    };
}

/// Split the tokens in `[first, last)` on a separator token that is not nested in brackets.
/// Each part is a span; an empty region yields no parts.
fn splitTopLevel(
    allocator: std.mem.Allocator,
    tree: *const Ast,
    first: u32,
    last: u32,
    separator: TokenTag,
) ![]const Span {
    const tags = tree.tokens.items(.tag);
    var parts: std.ArrayList(Span) = .empty;
    errdefer parts.deinit(allocator);

    var depth: u32 = 0;
    var part_start = first;
    var token = first;
    while (token < last) : (token += 1) {
        switch (tags[token]) {
            .l_bracket, .l_paren, .l_brace => depth += 1,
            .r_bracket, .r_paren, .r_brace => {
                if (depth > 0) depth -= 1;
            },
            else => {},
        }
        if (depth == 0 and tags[token] == separator) {
            if (token > part_start) try parts.append(allocator, spanOfTokens(tree, part_start, token - 1));
            part_start = token + 1;
        }
    }
    if (last > part_start) try parts.append(allocator, spanOfTokens(tree, part_start, last - 1));
    return parts.toOwnedSlice(allocator);
}

/// One `LiteralRun` per call argument, in argument order, parallel to `splitTopLevel(... .comma)`.
///
/// This is the shape a format string arrives in. `log.debug("a: {s}", .{x})` passes a whole
/// literal, `log.debug("a: " ++ fmt, .{x})` passes a literal head and then a value the bridge
/// cannot evaluate, and a call site that names its helper (`Failure.emittedBody(.x, "tag={s} ")`)
/// passes the same thing one level down. A consumer that read these off lines instead would have
/// to know where the call's arguments end, and a `)` or a `,` inside the format text ends them
/// early.
///
fn argumentLiterals(
    allocator: std.mem.Allocator,
    tree: *const Ast,
    first: u32,
    last: u32,
) ![]const LiteralRun {
    const tags = tree.tokens.items(.tag);
    var literals: std.ArrayList(LiteralRun) = .empty;
    errdefer literals.deinit(allocator);

    // One pass over the arguments, splitting on top-level commas and judging each run as it
    // closes. `f()` has `first > last`, so the loop does not run and the result is empty: an
    // empty call has no arguments, which is different from one argument it could not read.
    var depth: u32 = 0;
    var run_first = first;
    var token = first;
    while (token < last) : (token += 1) {
        switch (tags[token]) {
            .l_bracket, .l_paren, .l_brace => depth += 1,
            .r_bracket, .r_paren, .r_brace => {
                if (depth > 0) depth -= 1;
            },
            else => {},
        }
        if (depth == 0 and tags[token] == .comma) {
            try literals.append(allocator, literalRun(tree, tags, run_first, token - 1));
            run_first = token + 1;
        }
    }
    if (last > run_first) {
        try literals.append(allocator, literalRun(tree, tags, run_first, last - 1));
    }
    return literals.toOwnedSlice(allocator);
}

/// The literal head of one argument.
///
/// `"a"` and `"a" ++ "b"` are complete runs; `"a" ++ fmt` is a run of one literal that stops at
/// the operand the bridge cannot evaluate, and `fmt ++ "a"` has no head at all. Reporting the
/// head rather than nothing is what keeps `log.debug("failure: {s} " ++ fmt, ...)` visible: the
/// event name and the leading keys live in that head.
fn literalRun(tree: *const Ast, tags: []const TokenTag, first: u32, last: u32) LiteralRun {
    const none = LiteralRun{ .span = empty_span, .complete = false };
    if (first > last) return none;

    // The argument is read as alternating operands and `++`: a literal must sit where an operand
    // is expected, a `++` must sit between two of them, and the first token that breaks that
    // alternation is where the literal head stops. Writing it as the alternation rather than as
    // three ad-hoc checks is what makes `"a"`, `"a" ++ "b"` and `"a" ++ fmt` one rule.
    var token = first;
    var run_last = first;
    var saw_literal = false;
    var expect_literal = true;
    var stopped_early = false;
    while (token <= last) : (token += 1) {
        if (expect_literal and tags[token] == .string_literal) {
            saw_literal = true;
            run_last = token;
            expect_literal = false;
            continue;
        }
        if (!expect_literal and tags[token] == .plus_plus) {
            expect_literal = true;
            continue;
        }
        stopped_early = true;
        break;
    }
    if (!saw_literal) return none;

    return .{
        .span = spanOfTokens(tree, first, run_last),
        // A run that consumed the whole argument is the format; one the argument continued past
        // is only its head, and a trailing `++` (malformed Zig) is not a complete literal either.
        .complete = !stopped_early and !expect_literal,
    };
}

fn hasTopLevel(tree: *const Ast, first: u32, last: u32, needle: TokenTag) bool {
    const tags = tree.tokens.items(.tag);
    var depth: u32 = 0;
    var token = first;
    while (token < last) : (token += 1) {
        switch (tags[token]) {
            .l_bracket, .l_paren, .l_brace => depth += 1,
            .r_bracket, .r_paren, .r_brace => {
                if (depth > 0) depth -= 1;
            },
            else => {},
        }
        if (depth == 0 and tags[token] == needle) return true;
    }
    return false;
}

const testing = std.testing;

fn textOf(source: []const u8, span: Span) []const u8 {
    return source[span.start..span.end];
}

/// Facts of one kind whose base is this text, so a test states what it expects about the
/// expressions it wrote rather than about every bracket in the file.
fn basedOn(facts: []const Fact, kind: Kind, source: []const u8, base: []const u8) []Fact {
    var selected: std.ArrayList(Fact) = .empty;
    for (facts) |fact| {
        if (fact.kind == kind and std.mem.eql(u8, textOf(source, fact.base), base)) {
            selected.append(testing.allocator, fact) catch unreachable;
        }
    }
    return selected.toOwnedSlice(testing.allocator) catch unreachable;
}

test "member facts carry the run they hang off" {
    const source =
        "const f = struct {" ++
        "    fn read(datas: []u32, idx: usize) u32 {" ++
        "        _ = idx;" ++
        "        return datas[idx].ty_pl.payload;" ++
        "    }" ++
        "};\n";

    var document = try source_ast.Document.init(testing.allocator, source);
    defer document.deinit();

    var facts = try build(testing.allocator, &document);
    defer deinit(&facts, testing.allocator);

    const first = basedOn(facts.items, .member, source, "datas[idx]");
    defer testing.allocator.free(first);
    try testing.expectEqual(@as(usize, 1), first.len);
    try testing.expectEqualStrings("ty_pl", textOf(source, first[0].name));
    try testing.expectEqualStrings("]", textOf(source, first[0].left));
    try testing.expectEqualStrings("datas[idx].ty_pl", textOf(source, first[0].span));

    const second = basedOn(facts.items, .member, source, "datas[idx].ty_pl");
    defer testing.allocator.free(second);
    try testing.expectEqual(@as(usize, 1), second.len);
    try testing.expectEqualStrings("payload", textOf(source, second[0].name));
    try testing.expectEqualStrings("ty_pl", textOf(source, second[0].left));
}

test "index facts split a top-level operand chain" {
    const source =
        "const g = struct {" ++
        "    fn pick(items: []u32, payload: u32, k: u32) u32 {" ++
        "        _ = payload;" ++
        "        _ = k;" ++
        "        return items[payload + 1 + k] + items[payload];" ++
        "    }" ++
        "};\n";

    var document = try source_ast.Document.init(testing.allocator, source);
    defer document.deinit();

    var facts = try build(testing.allocator, &document);
    defer deinit(&facts, testing.allocator);

    const reads = basedOn(facts.items, .index, source, "items");
    defer testing.allocator.free(reads);
    try testing.expectEqual(@as(usize, 2), reads.len);
    try testing.expectEqual(@as(usize, 3), reads[0].parts.len);
    try testing.expectEqualStrings("payload", textOf(source, reads[0].parts[0]));
    try testing.expectEqualStrings("1", textOf(source, reads[0].parts[1]));
    try testing.expectEqualStrings("k", textOf(source, reads[0].parts[2]));
    try testing.expect(!reads[0].is_slice);
    try testing.expectEqual(@as(usize, 1), reads[1].parts.len);
    try testing.expectEqualStrings("payload", textOf(source, reads[1].parts[0]));
}

test "call facts name the callee and split arguments" {
    const source =
        "const h = struct {" ++
        "    fn read() u32 {" ++
        "        return extraData(Air.Bin, 0).len + @intFromEnum(1);" ++
        "    }" ++
        "};\n";

    var document = try source_ast.Document.init(testing.allocator, source);
    defer document.deinit();

    var facts = try build(testing.allocator, &document);
    defer deinit(&facts, testing.allocator);

    const calls = basedOn(facts.items, .call, source, "extraData");
    defer testing.allocator.free(calls);
    try testing.expectEqual(@as(usize, 1), calls.len);
    try testing.expectEqual(@as(usize, 2), calls[0].parts.len);
    try testing.expectEqualStrings("Air.Bin", textOf(source, calls[0].parts[0]));
    try testing.expectEqualStrings("0", textOf(source, calls[0].parts[1]));

    const builtins = basedOn(facts.items, .call, source, "@intFromEnum");
    defer testing.allocator.free(builtins);
    try testing.expectEqual(@as(usize, 1), builtins.len);
    try testing.expectEqual(@as(usize, 1), builtins[0].parts.len);
}

test "comments and strings never contribute facts" {
    const source =
        "const k = struct {" ++
        "    fn read(items: []u32, payload: u32) u32 {" ++
        "        // items[payload + 1] and datas[idx].ty_pl are prose here.\n" ++
        "        const note = \"items[payload + 2] . fake\";\n" ++
        "        _ = note;" ++
        "        return items[payload];" ++
        "    }" ++
        "};\n";

    var document = try source_ast.Document.init(testing.allocator, source);
    defer document.deinit();

    var facts = try build(testing.allocator, &document);
    defer deinit(&facts, testing.allocator);

    const reads = basedOn(facts.items, .index, source, "items");
    defer testing.allocator.free(reads);
    try testing.expectEqual(@as(usize, 1), reads.len);
    try testing.expectEqual(@as(usize, 1), reads[0].parts.len);
    try testing.expectEqualStrings("payload", textOf(source, reads[0].parts[0]));

    const members = basedOn(facts.items, .member, source, "datas[idx]");
    defer testing.allocator.free(members);
    try testing.expectEqual(@as(usize, 0), members.len);
}

test "a slice is not an element read" {
    const source =
        "const m = struct {" ++
        "    fn head(items: []u8) []const u8 {" ++
        "        return items[1..3];" ++
        "    }" ++
        "};\n";

    var document = try source_ast.Document.init(testing.allocator, source);
    defer document.deinit();

    var facts = try build(testing.allocator, &document);
    defer deinit(&facts, testing.allocator);

    const slices = basedOn(facts.items, .index, source, "items");
    defer testing.allocator.free(slices);
    try testing.expectEqual(@as(usize, 1), slices.len);
    try testing.expect(slices[0].is_slice);
}

test "struct literal facts carry designators and their values" {
    const source =
        "const n = struct {" ++
        "    fn skip() bool {" ++
        "        // .{ .ok = true, .found = false } is prose, not a literal.\n" ++
        "        _ = .{ .ok = true, .found = false };\n" ++
        "        return true;\n" ++
        "    }" ++
        "};\n";

    var document = try source_ast.Document.init(testing.allocator, source);
    defer document.deinit();

    var facts = try build(testing.allocator, &document);
    defer deinit(&facts, testing.allocator);

    var literals: usize = 0;
    for (facts.items) |fact| {
        if (fact.kind != .struct_literal) continue;
        literals += 1;
        try testing.expectEqual(@as(usize, 2), fact.parts.len);
        try testing.expectEqual(@as(usize, 2), fact.values.len);
        try testing.expectEqualStrings("ok", textOf(source, fact.parts[0]));
        try testing.expectEqualStrings("true", textOf(source, fact.values[0]));
        try testing.expectEqualStrings("found", textOf(source, fact.parts[1]));
        try testing.expectEqualStrings("false", textOf(source, fact.values[1]));
    }
    try testing.expectEqual(@as(usize, 1), literals);
}

test "a typed list literal carries its elements and its type" {
    const source = "const Kind = enum { block, @\"try\", loop_switch_br };\n" ++
        "pub const Tags = [_]Kind{ .block, .@\"try\", .loop_switch_br };\n";

    var document = try source_ast.Document.init(testing.allocator, source);
    defer document.deinit();

    var facts = try build(testing.allocator, &document);
    defer deinit(&facts, testing.allocator);

    var literals: usize = 0;
    for (facts.items) |fact| {
        if (fact.kind != .array_literal) continue;
        literals += 1;
        try testing.expectEqual(@as(usize, 3), fact.parts.len);
        try testing.expectEqualStrings("Kind", textOf(source, fact.base));
        try testing.expectEqualStrings(".block", textOf(source, fact.parts[0]));
        try testing.expectEqualStrings(".@\"try\"", textOf(source, fact.parts[1]));
        try testing.expectEqualStrings(".loop_switch_br", textOf(source, fact.parts[2]));
    }
    try testing.expectEqual(@as(usize, 1), literals);
}

test "a struct body is not a list literal" {
    // The same braces, but named rather than typed: a consumer that read this as a list would
    // see the field types as elements, so the discriminator has to hold here too.
    const source =
        "const Record = struct {" ++
        "    lhs: u32," ++
        "    rhs: u32," ++
        "};\n" ++
        "const Packed = packed struct(u8) {" ++
        "    flag: bool," ++
        "};\n" ++
        "pub fn main() void {" ++
        "    const block = if (true) 1 else 2;" ++
        "    _ = block;" ++
        "    switch (block) {" ++
        "        1 => {},\n" ++
        "        else => {},\n" ++
        "    }\n" ++
        "}\n";

    var document = try source_ast.Document.init(testing.allocator, source);
    defer document.deinit();

    var facts = try build(testing.allocator, &document);
    defer deinit(&facts, testing.allocator);

    for (facts.items) |fact| {
        try testing.expect(fact.kind != .array_literal);
    }
}

test "a call reports the literals of each argument" {
    // The three shapes a format-string call site arrives in: a whole literal, a literal head that a
    // `++` continues, and an argument with no literal at all. The middle one is why the fact
    // carries `complete` rather than only a span -- reporting it as absent would hide the event
    // name that lives in the head, and reporting it as whole would claim the format ends there.
    const source =
        "fn f(fmt: []const u8, n: u32) void {\n" ++
        "    log.debug(\"whole: n={d}\", .{n});\n" ++
        "    log.debug(\"head: n={d} \" ++ fmt, .{n});\n" ++
        "    log.debug(fmt, .{n});\n" ++
        "}\n";

    var document = try source_ast.Document.init(testing.allocator, source);
    defer document.deinit();

    var facts = try build(testing.allocator, &document);
    defer deinit(&facts, testing.allocator);

    // The three `log.debug` calls, in source order: one whole literal, one head, one with none.
    var log_calls: [3]@TypeOf(facts.items[0]) = undefined;
    var found: usize = 0;
    for (facts.items) |fact| {
        if (fact.kind != .call) continue;
        if (fact.arg_literals.len != 2) continue;
        // A declaration's parameter list also lexes as a call, so the log calls are the ones whose
        // callee is `debug` rather than the function under test.
        if (!std.mem.eql(u8, document.source[fact.name.start..fact.name.end], "debug")) continue;
        log_calls[found] = fact;
        found += 1;
    }
    try testing.expectEqual(@as(usize, 3), found);

    const whole = log_calls[0].arg_literals[0];
    try testing.expectEqualStrings("\"whole: n={d}\"", document.source[whole.span.start..whole.span.end]);
    try testing.expect(whole.complete);

    const head = log_calls[1].arg_literals[0];
    try testing.expectEqualStrings("\"head: n={d} \"", document.source[head.span.start..head.span.end]);
    try testing.expect(!head.complete);

    const none = log_calls[2].arg_literals[0];
    try testing.expectEqual(@as(u32, 0), none.span.end);
    try testing.expect(!none.complete);
}

test "an argument without a literal reports the empty span" {
    const source =
        "fn f(fmt: []const u8) void {\n" ++
        "    log.debug(fmt, .{1});\n" ++
        "}\n";

    var document = try source_ast.Document.init(testing.allocator, source);
    defer document.deinit();

    var facts = try build(testing.allocator, &document);
    defer deinit(&facts, testing.allocator);

    var saw_log_call = false;
    for (facts.items) |fact| {
        if (fact.kind != .call) continue;
        if (fact.arg_literals.len != 2) continue;
        saw_log_call = true;
        for (fact.arg_literals) |literal| {
            try testing.expectEqual(@as(u32, 0), literal.span.start);
            try testing.expectEqual(@as(u32, 0), literal.span.end);
            try testing.expect(!literal.complete);
        }
    }
    try testing.expect(saw_log_call);
}
