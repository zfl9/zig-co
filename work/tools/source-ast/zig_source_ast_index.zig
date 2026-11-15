const std = @import("std");
const source_ast = @import("zig_source_ast.zig");

const Allocator = source_ast.Allocator;
const Ast = source_ast.Ast;
const Span = source_ast.Span;

pub const FunctionFact = struct {
    id: u32,
    name: []const u8,
    span: Span,
    body_span: Span,
    parent: ?u32,
    /// `zfn` rather than `fn`. Upstream parses both into the same `fn_proto` node and keeps the
    /// source keyword as `main_token`'s tag, so this is read rather than inferred from the name or
    /// from what the body contains.
    is_zfn: bool,
    /// The return type's span, `!` included. A declaration that states no type reports an empty
    /// span: `fn f() void` has one, an inferred `fn f()` has not.
    return_type_span: Span,
};

pub const SwitchCaseFact = struct {
    id: u32,
    switch_id: u32,
    label_start: u32,
    label_count: u32,
    is_inline: bool,
    span: Span,
    target_span: Span,
};

pub const SwitchFact = struct {
    id: u32,
    function: ?u32,
    parent: ?u32,
    span: Span,
    condition_span: Span,
    case_start: u32,
    case_count: u32,
};

/// A `while` or `for` statement, with the span of its repeating body and of its `else`.
///
/// `span` covers the whole node: header, body, and `else` clause. `body_span` is only the `then`
/// expression. A borrow rule needs the split: a `for (list.items)` input is evaluated once and
/// stays live through the body, while the `else` runs after the last iteration and cannot use it
/// again. `else_span` is the `else` expression and is empty when the loop has none; it is published
/// for the same reason a conditional publishes its two branches -- a construct written in there is
/// one level deeper than the loop itself, and a consumer that had only `body_span` would count it
/// as sitting directly in the function. `function` is the innermost function declaration whose span
/// holds the loop, or null at container scope.
pub const LoopFact = struct {
    id: u32,
    function: ?u32,
    kind: []const u8,
    span: Span,
    body_span: Span,
    else_span: Span,
};

/// One `if` statement, split into the branches rather than into a nesting level.
///
/// `else_span` is the `else` expression and is empty when the statement has none. The two bodies
/// are what a nesting question needs: a construct's depth is the number of branch spans around it,
/// so an `else if` costs one level per chain link (the chained `if` is a conditional fact of its own,
/// contained in this one's `else_span`) without the fact having to decide what a level is. A
/// consumer that reported the whole `span` instead would count a condition's own clause and the
/// statement containing it as two levels of the same thing.
pub const ConditionalFact = struct {
    id: u32,
    function: ?u32,
    /// The whole statement: `if`, condition, then-branch and the `else` when present.
    span: Span,
    /// The `then` expression.
    body_span: Span,
    /// The `else` expression, empty when the statement has no `else`.
    else_span: Span,
};

pub const FieldFact = struct {
    id: u32,
    container_id: u32,
    name: []const u8,
    type_text: ?[]const u8,
    documentation: ?[]const u8,
    span: Span,
};

pub const ContainerFact = struct {
    id: u32,
    name: []const u8,
    kind: []const u8,
    span: Span,
    parent: ?u32,
    field_start: u32,
    field_count: u32,
};

/// A named constant or variable declared directly in a container: `const pc: usize = 0`. These are
/// declarations a glossary anchor can name (`FrameLayout.pc`) but neither a field nor a function,
/// so the field and function lists do not reach them.
///
/// A declaration is a member only when it is written *directly* in a container body. A function's
/// local (`const tmp` inside `fn f`) is not a member of the container that holds the function: an
/// anchor `FrameLayout.tmp` would name a declaration that does not exist, and the path would then
/// pass a check that exists to catch exactly that. A nested container declaration
/// (`const Inner = struct`) is not a member either: it has its own container fact, and a second
/// record would make one path own two facts.
pub const MemberFact = struct {
    id: u32,
    container_id: u32,
    name: []const u8,
    /// The declaration's type: the annotated type's span, or the initializer's when it infers
    /// one. Both spell a type for the shape an anchor or a comparison reads -- `const Result =
    /// u32;` infers exactly `u32` -- while the declaration's whole span starts at `pub` and runs
    /// to the semicolon, which no type comparison can use.
    type_span: Span,
    span: Span,
};

pub const Index = struct {
    functions: std.ArrayList(FunctionFact),
    switches: std.ArrayList(SwitchFact),
    cases: std.ArrayList(SwitchCaseFact),
    loops: std.ArrayList(LoopFact),
    conditionals: std.ArrayList(ConditionalFact),
    labels: std.ArrayList([]const u8),
    containers: std.ArrayList(ContainerFact),
    fields: std.ArrayList(FieldFact),
    members: std.ArrayList(MemberFact),

    pub fn init() Index {
        return .{
            .functions = .empty,
            .switches = .empty,
            .cases = .empty,
            .loops = .empty,
            .conditionals = .empty,
            .labels = .empty,
            .containers = .empty,
            .fields = .empty,
            .members = .empty,
        };
    }

    pub fn deinit(self: *Index, allocator: Allocator) void {
        self.functions.deinit(allocator);
        self.switches.deinit(allocator);
        self.cases.deinit(allocator);
        self.loops.deinit(allocator);
        self.conditionals.deinit(allocator);
        self.labels.deinit(allocator);
        self.containers.deinit(allocator);
        self.fields.deinit(allocator);
        self.members.deinit(allocator);
    }
};

pub fn build(allocator: Allocator, document: *const source_ast.Document) !Index {
    var index = Index.init();
    errdefer index.deinit(allocator);

    const tree = &document.tree;
    const node_tags = tree.nodes.items(.tag);

    for (node_tags, 0..) |tag, raw_index| {
        const node: Ast.Node.Index = @enumFromInt(raw_index);
        switch (tag) {
            .global_var_decl, .local_var_decl, .simple_var_decl, .aligned_var_decl => {
                if (tree.fullVarDecl(node)) |declaration| {
                    if (declaration.ast.init_node.unwrap()) |init_node| {
                        if (declarationName(tree, node)) |name| {
                            try appendContainer(allocator, &index, tree, name, init_node);
                        }
                    }
                }
            },
            .container_field, .container_field_init, .container_field_align => {
                if (tree.fullContainerField(node)) |field| {
                    if (field.ast.value_expr.unwrap()) |init_node| {
                        try appendContainer(
                            allocator,
                            &index,
                            tree,
                            tree.tokenSlice(field.ast.main_token),
                            init_node,
                        );
                    }
                }
            },
            else => {},
        }
    }

    for (index.containers.items, 0..) |_, container_index| {
        index.containers.items[container_index].parent = containingContainer(
            index.containers.items,
            index.containers.items[container_index].span,
            container_index,
        );
    }

    for (node_tags, 0..) |tag, raw_index| {
        if (tag != .fn_decl) continue;

        const node: Ast.Node.Index = @enumFromInt(raw_index);
        var parameter_buffer: [1]Ast.Node.Index = undefined;
        const function = tree.fullFnProto(&parameter_buffer, node) orelse
            return error.UnsupportedAst;
        const body = tree.nodeData(node).node_and_node[1];
        const name = if (function.name_token) |token|
            tree.tokenSlice(token)
        else
            "<anonymous>";

        try index.functions.append(allocator, .{
            .id = @intCast(index.functions.items.len),
            .name = name,
            .span = source_ast.nodeSpan(tree, node),
            .body_span = source_ast.nodeSpan(tree, body),
            .parent = null,
            .is_zfn = tree.tokenTag(function.ast.fn_token) == .keyword_zfn,
            .return_type_span = functionReturnTypeSpan(tree, function),
        });
    }

    for (index.functions.items, 0..) |_, function_index| {
        index.functions.items[function_index].parent = containingFunction(
            index.functions.items,
            index.functions.items[function_index].span,
            function_index,
        );
    }

    // A named `const`/`var` declared directly in a container is a declaration an anchor can name
    // (`FrameLayout.pc`), but neither a field nor a function, so no other fact reaches it. This pass
    // runs after the functions because the two exclusions below need their body spans: a
    // declaration inside a function body is a local, not a member of the container holding the
    // function. The owner is read from spans, the same relation `containingContainer` gives a
    // container. A file-scope declaration gets no container and is skipped: a bare anchor
    // (`max_body_nesting`) is resolved by the word-boundary search, not by a path.
    for (node_tags, 0..) |tag, raw_index| {
        switch (tag) {
            .global_var_decl, .local_var_decl, .simple_var_decl, .aligned_var_decl => {},
            else => continue,
        }
        const node: Ast.Node.Index = @enumFromInt(raw_index);
        const name = declarationName(tree, node) orelse continue;
        var type_span = Span{ .start = 0, .end = 0 };
        var init_node: ?Ast.Node.Index = null;
        // A nested container has its own fact; listing it here would give one path two records.
        if (tree.fullVarDecl(node)) |declaration| {
            init_node = declaration.ast.init_node.unwrap();
            if (declaration.ast.type_node.unwrap()) |type_node| {
                type_span = source_ast.nodeSpan(tree, type_node);
            } else if (init_node) |init| {
                // An inferred declaration spells its type as the initializer (`const Result = u32;`).
                type_span = source_ast.nodeSpan(tree, init);
            }
            var container_buffer: [2]Ast.Node.Index = undefined;
            if (init_node) |init| {
                if (tree.fullContainerDecl(&container_buffer, init) != null) continue;
            }
        }
        const span = source_ast.nodeSpan(tree, node);
        if (insideFunctionBody(index.functions.items, span)) continue;
        if (containingContainer(index.containers.items, span, index.containers.items.len)) |owner| {
            try index.members.append(allocator, .{
                .id = @intCast(index.members.items.len),
                .container_id = owner,
                .name = name,
                .type_span = type_span,
                .span = span,
            });
        }
    }

    for (node_tags, 0..) |tag, raw_index| {
        if (tag != .@"switch" and tag != .switch_comma) continue;

        const node: Ast.Node.Index = @enumFromInt(raw_index);
        const switch_info = tree.fullSwitch(node) orelse return error.UnsupportedAst;
        const switch_id: u32 = @intCast(index.switches.items.len);
        const case_start: u32 = @intCast(index.cases.items.len);

        for (switch_info.ast.cases) |case_node| {
            const switch_case = tree.fullSwitchCase(case_node) orelse
                return error.UnsupportedAst;
            const label_start: u32 = @intCast(index.labels.items.len);

            for (switch_case.ast.values) |value| {
                const label = std.mem.trim(
                    u8,
                    tree.getNodeSource(value),
                    " \t\r\n",
                );
                try index.labels.append(allocator, label);
            }

            try index.cases.append(allocator, .{
                .id = @intCast(index.cases.items.len),
                .switch_id = switch_id,
                .label_start = label_start,
                .label_count = @intCast(switch_case.ast.values.len),
                .is_inline = switch_case.inline_token != null,
                .span = source_ast.nodeSpan(tree, case_node),
                .target_span = source_ast.nodeSpan(tree, switch_case.ast.target_expr),
            });
        }

        try index.switches.append(allocator, .{
            .id = switch_id,
            .function = containingFunction(index.functions.items, switch_span(tree, node), index.functions.items.len),
            .parent = null,
            .span = switch_span(tree, node),
            .condition_span = source_ast.nodeSpan(tree, switch_info.ast.condition),
            .case_start = case_start,
            .case_count = @intCast(index.cases.items.len - case_start),
        });
    }

    for (index.switches.items, 0..) |_, switch_index| {
        index.switches.items[switch_index].parent = containingSwitch(
            index.switches.items,
            index.switches.items[switch_index].span,
            switch_index,
        );
    }

    // Loops come after functions because the owner is read from the function spans, the same
    // relation `containingFunction` gives a switch. The AST orders these nodes by parse position,
    // which is the order the JSON publishes.
    for (node_tags, 0..) |tag, raw_index| {
        const is_while = switch (tag) {
            .while_simple, .while_cont, .@"while" => true,
            .for_simple, .@"for" => false,
            else => continue,
        };
        const node: Ast.Node.Index = @enumFromInt(raw_index);
        const branches: struct { then_expr: Ast.Node.Index, else_expr: Ast.Node.OptionalIndex } =
            if (is_while) branches: {
                const loop = tree.fullWhile(node) orelse return error.UnsupportedAst;
                break :branches .{
                    .then_expr = loop.ast.then_expr,
                    .else_expr = loop.ast.else_expr,
                };
            } else branches: {
                const loop = tree.fullFor(node) orelse return error.UnsupportedAst;
                break :branches .{
                    .then_expr = loop.ast.then_expr,
                    .else_expr = loop.ast.else_expr,
                };
            };
        const span = source_ast.nodeSpan(tree, node);
        try index.loops.append(allocator, .{
            .id = @intCast(index.loops.items.len),
            .function = containingFunction(
                index.functions.items,
                span,
                index.functions.items.len,
            ),
            .kind = if (is_while) "while" else "for",
            .span = span,
            .body_span = source_ast.nodeSpan(tree, branches.then_expr),
            .else_span = if (branches.else_expr.unwrap()) |else_node|
                source_ast.nodeSpan(tree, else_node)
            else
                Span{ .start = 0, .end = 0 },
        });
    }

    // Conditionals come after the loops for the same reason, and share their shape: the owner is
    // the innermost function holding the statement, read from spans.
    for (node_tags, 0..) |tag, raw_index| {
        switch (tag) {
            .if_simple, .@"if" => {},
            else => continue,
        }
        const node: Ast.Node.Index = @enumFromInt(raw_index);
        const if_statement = tree.fullIf(node) orelse return error.UnsupportedAst;
        const span = source_ast.nodeSpan(tree, node);
        const else_span: Span = if (if_statement.ast.else_expr.unwrap()) |else_node|
            source_ast.nodeSpan(tree, else_node)
        else
            Span{ .start = 0, .end = 0 };
        try index.conditionals.append(allocator, .{
            .id = @intCast(index.conditionals.items.len),
            .function = containingFunction(
                index.functions.items,
                span,
                index.functions.items.len,
            ),
            .span = span,
            .body_span = source_ast.nodeSpan(tree, if_statement.ast.then_expr),
            .else_span = else_span,
        });
    }

    // Node order is not source order for a chain: the parser allocates the `if` inside an `else`
    // before the statement that holds it, so `if (a) {...} else if (b) {...}` would publish the
    // second branch first. A reader asking "the `if` at line N" expects file order, and the ids are
    // only indices, so sort and renumber instead of publishing an order that depends on a parser
    // detail a caller cannot see.
    std.mem.sort(
        ConditionalFact,
        index.conditionals.items,
        {},
        struct {
            fn lessThan(_: void, left: ConditionalFact, right: ConditionalFact) bool {
                return left.span.start < right.span.start;
            }
        }.lessThan,
    );
    for (index.conditionals.items, 0..) |*conditional, position| {
        conditional.id = @intCast(position);
    }

    return index;
}

fn appendContainer(
    allocator: Allocator,
    index: *Index,
    tree: *const Ast,
    name: []const u8,
    init_node: Ast.Node.Index,
) !void {
    var container_buffer: [2]Ast.Node.Index = undefined;
    const container = tree.fullContainerDecl(&container_buffer, init_node) orelse return;

    const container_id: u32 = @intCast(index.containers.items.len);
    const field_start: u32 = @intCast(index.fields.items.len);
    for (container.ast.members) |member| {
        const field = tree.fullContainerField(member) orelse continue;
        const type_text: ?[]const u8 = if (field.ast.type_expr.unwrap()) |type_node|
            tree.getNodeSource(type_node)
        else
            null;

        try index.fields.append(allocator, .{
            .id = @intCast(index.fields.items.len),
            .container_id = container_id,
            .name = tree.tokenSlice(field.ast.main_token),
            .type_text = type_text,
            .documentation = documentationText(tree, field.ast.main_token),
            .span = source_ast.nodeSpan(tree, member),
        });
    }

    const kind = if (container.ast.enum_token) |enum_token|
        tree.tokenSlice(enum_token)
    else
        tree.tokenSlice(container.ast.main_token);

    try index.containers.append(allocator, .{
        .id = container_id,
        .name = name,
        .kind = kind,
        .span = source_ast.nodeSpan(tree, init_node),
        .parent = null,
        .field_start = field_start,
        .field_count = @intCast(index.fields.items.len - field_start),
    });
}

/// The span a function's return type occupies, `!` included.
///
/// The parser eats a bare `!` before it parses the type expression and keeps only the payload in
/// `return_type` (`Parse.zig`'s `_ = p.eatToken(.bang)`), so the node's own span states `u32` for
/// `fn f() !u32`. Comparing that against a declaration's `anyerror!u32` reports every inferred
/// error set as a mismatch, which is the shape `tests/zfn-inferred-ret.zig` pins. The bang is the
/// token immediately before the type when the type is not itself an error union
/// (`error{A}!u32`, whose node already starts at `error`), so the span starts one token earlier
/// only in that case.
fn functionReturnTypeSpan(tree: *const Ast, function: Ast.full.FnProto) Span {
    const return_type = function.ast.return_type.unwrap() orelse
        return Span{ .start = 0, .end = 0 };
    var first = tree.firstToken(return_type);
    const last = tree.lastToken(return_type);
    if (first > 0 and tree.tokenTag(first - 1) == .bang) first -= 1;
    const start = tree.tokenStart(first);
    const end = tree.tokenStart(last) + @as(u32, @intCast(tree.tokenSlice(last).len));
    return .{ .start = start, .end = end };
}

fn declarationName(tree: *const Ast, node: Ast.Node.Index) ?[]const u8 {
    var token = tree.nodeMainToken(node) + 1;
    while (token < tree.tokens.len) {
        switch (tree.tokenTag(token)) {
            .identifier => return tree.tokenSlice(token),
            .equal, .semicolon => return null,
            else => token += 1,
        }
    }
    return null;
}

fn documentationText(tree: *const Ast, name_token: Ast.TokenIndex) ?[]const u8 {
    var token = name_token;
    var first: ?Ast.TokenIndex = null;
    var last = name_token;

    while (token > 0) {
        const previous = token - 1;
        switch (tree.tokenTag(previous)) {
            .keyword_pub, .keyword_comptime => token = previous,
            .container_doc_comment, .doc_comment => {
                // The scan runs backwards from the name, so the first doc token seen ends the
                // block. Recording the end on every step instead would collapse a multi-line
                // doc comment to its first line, which is where upstream states a member name
                // often enough to matter.
                if (first == null) last = previous;
                first = previous;
                token = previous;
            },
            else => break,
        }
    }

    const first_token = first orelse return null;
    const start = tree.tokenStart(first_token);
    const end = tree.tokenStart(last) + @as(u32, @intCast(tree.tokenSlice(last).len));
    return tree.source[start..end];
}

/// Whether the span is written inside some function's body, which makes it a local rather than a
/// declaration of the container that holds the function. The body span, not the whole declaration:
/// a parameter list precedes the body and holds no `const`/`var` node.
fn insideFunctionBody(functions: []const FunctionFact, span: Span) bool {
    for (functions) |function| {
        if (span_contains(function.body_span, span)) return true;
    }
    return false;
}

fn containingContainer(
    containers: []const ContainerFact,
    span: Span,
    current: usize,
) ?u32 {
    var best: ?usize = null;
    for (containers, 0..) |candidate, index| {
        if (index == current or !span_contains(candidate.span, span)) continue;
        if (best) |best_index| {
            if (span_len(candidate.span) < span_len(containers[best_index].span)) {
                best = index;
            }
        } else {
            best = index;
        }
    }
    return if (best) |index| @intCast(index) else null;
}

fn switch_span(tree: *const Ast, node: Ast.Node.Index) Span {
    return source_ast.nodeSpan(tree, node);
}

fn span_contains(outer: Span, inner: Span) bool {
    return outer.start <= inner.start and inner.end <= outer.end;
}

fn span_len(span: Span) u32 {
    return span.end - span.start;
}

fn containingFunction(functions: []const FunctionFact, span: Span, current: usize) ?u32 {
    var best: ?usize = null;
    for (functions, 0..) |candidate, index| {
        if (index == current or !span_contains(candidate.span, span)) continue;
        if (best) |best_index| {
            if (span_len(candidate.span) < span_len(functions[best_index].span)) {
                best = index;
            }
        } else {
            best = index;
        }
    }
    return if (best) |index| @intCast(index) else null;
}

fn containingSwitch(switches: []const SwitchFact, span: Span, current: usize) ?u32 {
    var best: ?usize = null;
    for (switches, 0..) |candidate, index| {
        if (index == current or !span_contains(candidate.span, span)) continue;
        if (best) |best_index| {
            if (span_len(candidate.span) < span_len(switches[best_index].span)) {
                best = index;
            }
        } else {
            best = index;
        }
    }
    return if (best) |index| @intCast(index) else null;
}

test "index container declarations and fields" {
    const source =
        "const Root = struct {\n" ++
        "    const Tag = enum(u8) {\n" ++
        "        /// Uses the `value` field.\n" ++
        "        first,\n" ++
        "        second,\n" ++
        "    };\n" ++
        "    fn run() void {}\n" ++
        "};\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 2), index.containers.items.len);
    try std.testing.expectEqual(@as(usize, 2), index.fields.items.len);

    var root_id: ?u32 = null;
    var tag_id: ?u32 = null;
    for (index.containers.items) |container| {
        if (std.mem.eql(u8, container.name, "Root")) root_id = container.id;
        if (std.mem.eql(u8, container.name, "Tag")) tag_id = container.id;
    }

    try std.testing.expect(root_id != null);
    try std.testing.expect(tag_id != null);
    try std.testing.expectEqual(root_id, index.containers.items[tag_id.?].parent);

    var first_field: ?FieldFact = null;
    for (index.fields.items) |field| {
        if (field.container_id == tag_id.? and std.mem.eql(u8, field.name, "first")) {
            first_field = field;
            break;
        }
    }
    try std.testing.expect(first_field != null);
    try std.testing.expect(first_field.?.documentation != null);
    try std.testing.expect(std.mem.indexOf(
        u8,
        first_field.?.documentation.?,
        "Uses the `value` field.",
    ) != null);
}

test "index a multi-line documentation block whole" {
    const source =
        "const Tag = enum(u8) {\n" ++
        "    /// ?T => bool.\n" ++
        "    /// Result type is always bool.\n" ++
        "    /// Uses the `un_op` field.\n" ++
        "    is_null,\n" ++
        "};\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 1), index.fields.items.len);
    const documentation = index.fields.items[0].documentation orelse return error.TestExpectedEqual;
    const lines = [_][]const u8{ "?T => bool.", "Result type is always bool.", "Uses the `un_op` field." };
    for (lines) |expected| {
        try std.testing.expect(std.mem.indexOf(u8, documentation, expected) != null);
    }
}

test "index functions and switch cases" {
    const source =
        "const Container = struct {\n" ++
        "    fn inner(value: u8) u8 {\n" ++
        "        return switch (value) {\n" ++
        "            inline 0, 1 => value,\n" ++
        "            else => 0,\n" ++
        "        };\n" ++
        "    }\n" ++
        "};\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 1), index.functions.items.len);
    try std.testing.expectEqualStrings("inner", index.functions.items[0].name);
    try std.testing.expectEqual(@as(?u32, null), index.functions.items[0].parent);

    try std.testing.expectEqual(@as(usize, 1), index.switches.items.len);
    try std.testing.expectEqual(@as(usize, 2), index.cases.items.len);
    try std.testing.expectEqual(@as(usize, 2), index.labels.items.len);
    try std.testing.expect(index.cases.items[0].is_inline);
    try std.testing.expect(!index.cases.items[1].is_inline);
    try std.testing.expectEqualStrings("0", index.labels.items[0]);
    try std.testing.expectEqualStrings("1", index.labels.items[1]);
    try std.testing.expectEqual(@as(?u32, null), index.switches.items[0].parent);
}

test "a member fact is a declaration written directly in a container" {
    // The two exclusions are what keep a glossary anchor honest. A function's local shares the
    // container's name space in no sense -- `Outer.loc` names nothing -- so publishing it would let
    // an anchor for a declaration that was deleted keep resolving through a local of the same
    // name. A nested container has a fact of its own, so a member record would give one path two
    // owners and the parent of a container would stop meaning what it says.
    const source =
        "const Outer = struct {\n" ++
        "    const kept: u8 = 0;\n" ++
        "    const Inner = struct {\n" ++
        "        const nested: u8 = 1;\n" ++
        "    };\n" ++
        "    fn f() u8 {\n" ++
        "        const loc: u8 = 2;\n" ++
        "        return loc;\n" ++
        "    }\n" ++
        "};\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    var names: [4][]const u8 = undefined;
    try std.testing.expect(index.members.items.len <= names.len);
    for (index.members.items, 0..) |member, i| names[i] = member.name;
    const found = names[0..index.members.items.len];

    for (found) |name| {
        try std.testing.expect(std.mem.eql(u8, name, "kept") or std.mem.eql(u8, name, "nested"));
    }
    try std.testing.expectEqual(@as(usize, 2), found.len);
}

test "a return type span keeps the bang of an inferred error set" {
    // `fn f() !u32` and `fn f() error{A}!u32` both report their payload through `return_type`;
    // only the bare form loses the `!`, because the parser eats it before parsing the type. A span
    // that states `u32` for the first makes every spawn against an `anyerror!u32` Result read as a
    // mismatch, which is a false verdict rather than an error.
    const source =
        "fn bare() !u32 {\n" ++
        "    return 1;\n" ++
        "}\n" ++
        "fn named() error{A}!u32 {\n" ++
        "    return 1;\n" ++
        "}\n" ++
        "fn wide() anyerror!void {}\n" ++
        "fn optional() ?u32 {\n" ++
        "    return null;\n" ++
        "}\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    const expected = [_][]const u8{ "!u32", "error{A}!u32", "anyerror!void", "?u32" };
    try std.testing.expectEqual(expected.len, index.functions.items.len);
    for (index.functions.items, expected) |function, want| {
        const span = function.return_type_span;
        try std.testing.expectEqualStrings(want, document.source[span.start..span.end]);
    }
}

test "a zfn fact is read off the source keyword" {
    // Upstream parses `zfn` and `fn` into the same `fn_proto` node and keeps the keyword on
    // `main_token`, so the fact has to read the tag. Inferring it from the name or from what the
    // body contains would call a plain function a zfn as soon as it yields.
    const source =
        "fn plain() void {\n" ++
        "    _ = @yield();\n" ++
        "}\n" ++
        "zfn suspending() void {\n" ++
        "    _ = @yield();\n" ++
        "}\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 2), index.functions.items.len);
    try std.testing.expect(!index.functions.items[0].is_zfn);
    try std.testing.expect(index.functions.items[1].is_zfn);
}

test "index loops with their repeating body" {
    // The two facts a borrow rule needs from a loop are the whole node and the `then` body. The
    // `else` block is in neither the body nor the iteration: it runs after the last condition
    // fails, so a consumer that ends a range's live window at `body_span.end` is exact, while one
    // that used the whole span would call a mutation in `else` a hazard.
    const source =
        "fn f(items: []const u8) usize {\n" ++
        "    var count: usize = 0;\n" ++
        "    for (items) |item| {\n" ++
        "        if (item == 'x') count += 1;\n" ++
        "    } else {\n" ++
        "        count += 2;\n" ++
        "    }\n" ++
        "    while (count < 10) : (count += 1) {\n" ++
        "        count += 1;\n" ++
        "    }\n" ++
        "    return count;\n" ++
        "}\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 2), index.loops.items.len);
    try std.testing.expectEqual(@as(?u32, 0), index.loops.items[0].function);
    try std.testing.expectEqual(@as(?u32, 0), index.loops.items[1].function);

    var for_loop: ?LoopFact = null;
    var while_loop: ?LoopFact = null;
    for (index.loops.items) |loop| {
        if (std.mem.eql(u8, loop.kind, "for")) for_loop = loop;
        if (std.mem.eql(u8, loop.kind, "while")) while_loop = loop;
    }
    try std.testing.expect(for_loop != null);
    try std.testing.expect(while_loop != null);

    const for_body = document.source[for_loop.?.body_span.start..for_loop.?.body_span.end];
    try std.testing.expect(std.mem.indexOf(u8, for_body, "count += 1") != null);
    try std.testing.expect(std.mem.indexOf(u8, for_body, "count += 2") == null);
    try std.testing.expect(for_loop.?.span.end > for_loop.?.body_span.end);
    // The `else` is a branch of its own: it runs after the last iteration, so a construct written
    // in there is one level deeper than the loop and must not be read as sitting in the body.
    const for_else = document.source[for_loop.?.else_span.start..for_loop.?.else_span.end];
    try std.testing.expect(std.mem.indexOf(u8, for_else, "count += 2") != null);
    try std.testing.expect(std.mem.indexOf(u8, for_else, "count += 1") == null);
    try std.testing.expect(for_loop.?.else_span.start >= for_loop.?.body_span.end);
    // A loop without an `else` publishes an empty span rather than one guessed from the body.
    try std.testing.expectEqual(while_loop.?.else_span.start, while_loop.?.else_span.end);

    const while_body = document.source[while_loop.?.body_span.start..while_loop.?.body_span.end];
    try std.testing.expect(std.mem.indexOf(u8, while_body, "count += 1") != null);
    try std.testing.expect(while_loop.?.span.start < while_loop.?.body_span.start);
}

test "index conditionals with both branches" {
    // The nesting question is answered by counting branch spans, so the split has to be exact: the
    // `then` body must not reach into the `else`, the `else` span must be empty rather than absent
    // when there is none, and an `else if` must appear as a conditional of its own inside the
    // outer one's `else_span` -- which is what makes a chain cost one level per link.
    const source =
        "fn f(a: u32, b: u32) u32 {\n" ++
        "    if (a == 1) {\n" ++
        "        return 1;\n" ++
        "    }\n" ++
        "    if (b == 2) {\n" ++
        "        return 2;\n" ++
        "    } else if (a == 3) {\n" ++
        "        return 3;\n" ++
        "    } else {\n" ++
        "        return 4;\n" ++
        "    }\n" ++
        "}\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 3), index.conditionals.items.len);
    for (index.conditionals.items) |conditional| {
        try std.testing.expectEqual(@as(?u32, 0), conditional.function);
    }

    const first = index.conditionals.items[0];
    const first_body = document.source[first.body_span.start..first.body_span.end];
    try std.testing.expect(std.mem.indexOf(u8, first_body, "return 1") != null);
    try std.testing.expect(std.mem.indexOf(u8, first_body, "return 2") == null);
    try std.testing.expectEqual(first.else_span.start, first.else_span.end);
    // Without an `else` the branch is the statement's tail, so only the start differs.
    try std.testing.expect(first.span.start < first.body_span.start);
    try std.testing.expectEqual(first.span.end, first.body_span.end);

    const outer = index.conditionals.items[1];
    const outer_body = document.source[outer.body_span.start..outer.body_span.end];
    try std.testing.expect(std.mem.indexOf(u8, outer_body, "return 2") != null);
    try std.testing.expect(std.mem.indexOf(u8, outer_body, "return 4") == null);
    const outer_else = document.source[outer.else_span.start..outer.else_span.end];
    try std.testing.expect(std.mem.indexOf(u8, outer_else, "return 4") != null);
    try std.testing.expect(std.mem.indexOf(u8, outer_else, "return 2") == null);

    const chained = index.conditionals.items[2];
    try std.testing.expect(chained.span.start >= outer.else_span.start);
    try std.testing.expect(chained.span.end <= outer.else_span.end);
    const chained_body = document.source[chained.body_span.start..chained.body_span.end];
    try std.testing.expect(std.mem.indexOf(u8, chained_body, "return 3") != null);
    const chained_else = document.source[chained.else_span.start..chained.else_span.end];
    try std.testing.expect(std.mem.indexOf(u8, chained_else, "return 4") != null);
}
