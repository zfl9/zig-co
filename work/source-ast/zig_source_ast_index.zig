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
    /// The first parameter's type span, empty when the function takes no parameter. An `anytype`
    /// parameter has no type node, so `first_param_is_anytype` carries that case instead.
    first_param_type_span: Span,
    first_param_is_anytype: bool,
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
/// as sitting directly in the function. `function` is the innermost function whose body holds the
/// loop, or null at container scope.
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
    /// The condition expression, without the parentheses or the `if` keyword. A consumer asking
    /// "does this branch test X" reads this span; `span.start` to `body_span.start` also holds
    /// the keyword and any label, so it is not the condition.
    condition_span: Span,
    /// The `then` expression.
    body_span: Span,
    /// The `else` expression, empty when the statement has no `else`.
    else_span: Span,
};

/// A `return` statement, split from the expression it returns.
///
/// `span` covers the keyword through the semicolon; `expr_span` covers only the returned
/// expression and is empty for a bare `return`. A consumer that needs the statement introducing
/// an anonymous result literal can read the statement's own start instead of scanning preceding
/// lines for a word that happens to begin with `return`. `function` is the innermost function
/// holding the statement, or null at container scope.
pub const ReturnFact = struct {
    id: u32,
    function: ?u32,
    span: Span,
    expr_span: Span,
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

/// A field written directly in a returned anonymous container. Its owner lives in the
/// `anonymous_containers` id space, which stays separate from named containers so synthetic
/// returned types never enter the dotted-path namespace.
pub const AnonymousFieldFact = struct {
    id: u32,
    anonymous_container_id: u32,
    name: []const u8,
    type_text: ?[]const u8,
    documentation: ?[]const u8,
    span: Span,
};

/// A container introduced by `return struct { ... }`, which has no declaration to name it.
///
/// Facts about these containers live apart from `containers`: adding them there would make every
/// named child resolve through a synthetic path, changing the symbols that visibility and anchor
/// gates read. A span-based rule can still use this fact to attribute the methods written directly
/// in the returned literal. `function` names the enclosing function rather than using `parent`,
/// which belongs to the containers id space in the merged source set. Its field window indexes
/// `anonymous_fields`, whose ids live in that array's own namespace.
pub const AnonymousContainerFact = struct {
    id: u32,
    /// Deterministic and visibly synthetic: `<return struct in makeWalker#1>`. The angle brackets
    /// keep it out of the identifier namespace, and the function id disambiguates functions that
    /// share a name. The ordinal counts this shape within the function.
    name: []const u8,
    kind: []const u8,
    span: Span,
    function: u32,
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
    /// `const` or `var`, read from the declaration's mut token rather than from its text.
    kind: []const u8,
    /// The declaration's type: the annotated type's span, or the initializer's when it infers
    /// one. Both spell a type for the shape an anchor or a comparison reads -- `const Result =
    /// u32;` infers exactly `u32` -- while the declaration's whole span starts at `pub` and runs
    /// to the semicolon, which no type comparison can use.
    type_span: Span,
    span: Span,
};

/// One declaration written at file scope: an import, a constant, a function, a `test`, or a
/// `comptime` block. The index already publishes functions and containers, but a file-scope
/// `const`/`var` had no fact at all, because a member fact is limited to declarations written
/// directly in a container. A layout question needs every top-level declaration's span, including
/// imports: a formatter that guessed the import block's end from text would re-implement the
/// parser this bridge exists to avoid.
pub const RootDeclarationFact = struct {
    id: u32,
    name: ?[]const u8,
    /// `const`, `var`, `fn`, `zfn`, `test`, `comptime`, or the AST tag name for a shape this tool
    /// does not classify.
    kind: []const u8,
    span: Span,
    /// The declared type: the annotation's span, or the initializer's when the declaration infers
    /// one. `{0, 0}` for a declaration with no type (a function, a test, a `comptime` block, or a
    /// container declaration, which has its own fact). This is the same rule `MemberFact.type_span`
    /// follows, so a root `const` and a container-level `const` answer the type question alike.
    type_span: Span,
    /// The declaration's initializer is rooted at `@import(...)`: the call itself or a field
    /// access off one (`@import("x.zig").Name`). A `const` holding an `if` that selects between
    /// imports is not an import here: its root is the condition, and a layout rule that treated it
    /// as one would move a computed declaration into the import block.
    is_import: bool,
};

/// A field written directly in the file's root container: `field: T,` beside a `const Self =
/// @This();`. It is not a declaration a layout rule separates with blank lines, but it is the
/// declaration a following function must be separated from, so its span is published apart from
/// `root_declarations` rather than mixed into that list.
pub const RootFieldFact = struct {
    id: u32,
    span: Span,
};

/// One `test` declaration wherever it is written. The file's root type is what registers its
/// file-scope tests; a test nested in a container needs that container analyzed separately and is
/// invisible to a gate that only reads the root declaration list. Publishing the owner lets a gate
/// require file scope without guessing it from indentation or brace depth.
pub const TestDeclarationFact = struct {
    id: u32,
    /// Null only for a test written at file scope.
    container_id: ?u32,
    name: ?[]const u8,
    span: Span,
};

/// One declaration whose initializer is a struct or array literal, published as the spans a
/// rewrite needs.
///
/// The two shapes are one language decision with different code behind them: `Foo{ ... }` names
/// its type, evaluates every field expression on its own, and stores the finished value, while
/// `.{ ... }` takes its type from context and initializes the result location field by field. A
/// style rule that moves the type into the declaration's annotation therefore has to know which
/// shape it is looking at, where the type text sits, which brace opens the literal, and what the
/// annotation would attach to -- and every one of those is an AST position, not a text pattern.
///
/// Fields are published here too: `field: T = T{ ... }` needs the same brace rewrite, and its
/// annotation already exists, so the rule only has to drop the redundant type.
pub const InitializerFact = struct {
    id: u32,
    /// The whole declaration, from `pub`/`const`/`var` through the semicolon, or the field through
    /// its value expression.
    span: Span,
    /// `struct` or `array`: which literal the initializer is.
    literal_kind: []const u8,
    /// The type expression written in front of the literal's brace, empty when the literal is
    /// anonymous (`.{ ... }`).
    type_span: Span,
    /// The literal's opening brace: the token an anonymous rewrite introduces its `.` in front of.
    brace_span: Span,
    /// The declaration's own type annotation, empty when the declaration infers its type.
    annotation_span: Span,
    /// The declared name's token, empty when the declaration has none.
    name_span: Span,
    /// The literal's array length expression is `_`, which no declaration annotation can spell:
    /// `var x: [_]u8 = .{ ... }` is rejected as "unable to infer array size", while
    /// `var x = [_]u8{ ... }` is exactly the spelling this flag reports.
    inferred_length: bool,
    /// The literal's type expression declares a container in place (`struct { ... }`,
    /// `union(...) { ... }`, `enum { ... }`, `opaque {}`) or a function body type rather than
    /// naming one. Moving such a type into the annotation would write the declaration out there
    /// and leave the initializer's `.{ ... }` with no type to infer from context -- the second
    /// spelling declares a *different* anonymous type, which is what makes the pair unequal.
    anonymous_type: bool,
};

pub const Index = struct {
    functions: std.ArrayList(FunctionFact),
    switches: std.ArrayList(SwitchFact),
    cases: std.ArrayList(SwitchCaseFact),
    loops: std.ArrayList(LoopFact),
    conditionals: std.ArrayList(ConditionalFact),
    return_statements: std.ArrayList(ReturnFact),
    labels: std.ArrayList([]const u8),
    containers: std.ArrayList(ContainerFact),
    anonymous_containers: std.ArrayList(AnonymousContainerFact),
    fields: std.ArrayList(FieldFact),
    anonymous_fields: std.ArrayList(AnonymousFieldFact),
    members: std.ArrayList(MemberFact),
    root_declarations: std.ArrayList(RootDeclarationFact),
    test_declarations: std.ArrayList(TestDeclarationFact),
    root_fields: std.ArrayList(RootFieldFact),
    initializers: std.ArrayList(InitializerFact),

    pub fn init() Index {
        return .{
            .functions = .empty,
            .switches = .empty,
            .cases = .empty,
            .loops = .empty,
            .conditionals = .empty,
            .return_statements = .empty,
            .labels = .empty,
            .containers = .empty,
            .anonymous_containers = .empty,
            .fields = .empty,
            .anonymous_fields = .empty,
            .members = .empty,
            .root_declarations = .empty,
            .test_declarations = .empty,
            .root_fields = .empty,
            .initializers = .empty,
        };
    }

    pub fn deinit(self: *Index, allocator: Allocator) void {
        self.functions.deinit(allocator);
        self.switches.deinit(allocator);
        self.cases.deinit(allocator);
        self.loops.deinit(allocator);
        self.conditionals.deinit(allocator);
        self.return_statements.deinit(allocator);
        self.labels.deinit(allocator);
        for (self.anonymous_containers.items) |item| allocator.free(item.name);
        self.anonymous_containers.deinit(allocator);
        self.containers.deinit(allocator);
        self.fields.deinit(allocator);
        self.anonymous_fields.deinit(allocator);
        self.members.deinit(allocator);
        self.root_declarations.deinit(allocator);
        self.test_declarations.deinit(allocator);
        self.root_fields.deinit(allocator);
        self.initializers.deinit(allocator);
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
            .first_param_type_span = firstParamTypeSpan(tree, &function),
            .first_param_is_anytype = firstParamIsAnyType(tree, &function),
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
        var kind: []const u8 = "const";
        // A nested container has its own fact; listing it here would give one path two records.
        if (tree.fullVarDecl(node)) |declaration| {
            kind = if (tree.tokenTag(declaration.ast.mut_token) == .keyword_var) "var" else "const";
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
                .kind = kind,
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

    // Loops come after functions because the owner is read from the function body spans, the
    // same relation `containingFunction` gives a switch. The AST orders these nodes by parse position,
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
            .condition_span = source_ast.nodeSpan(tree, if_statement.ast.cond_expr),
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

    // A return is a statement the layout rules need by its own span, not by the text written in
    // front of it: an anonymous result literal's named children are indexed, but the literal that
    // introduces them is not, and the return expression is the span that holds them.
    for (node_tags, 0..) |tag, raw_index| {
        if (tag != .@"return") continue;
        const node: Ast.Node.Index = @enumFromInt(raw_index);
        const span = source_ast.nodeSpan(tree, node);
        const returned = tree.nodeData(node).opt_node.unwrap();
        try index.return_statements.append(allocator, .{
            .id = @intCast(index.return_statements.items.len),
            .function = containingFunction(
                index.functions.items,
                span,
                index.functions.items.len,
            ),
            .span = span,
            .expr_span = if (returned) |expression|
                source_ast.nodeSpan(tree, expression)
            else
                Span{ .start = 0, .end = 0 },
        });
    }
    std.mem.sort(
        ReturnFact,
        index.return_statements.items,
        {},
        struct {
            fn lessThan(_: void, left: ReturnFact, right: ReturnFact) bool {
                return left.span.start < right.span.start;
            }
        }.lessThan,
    );
    for (index.return_statements.items, 0..) |*statement, position| {
        statement.id = @intCast(position);
    }

    // A returned container literal is neither a variable initializer nor a container field, so
    // the named-container pass above never sees it. Publish it separately: layout needs an owner
    // for methods written directly in the literal, while every existing consumer of `containers`
    // keeps the paths it already reads. Fields are published in their own array and id namespace
    // for the same reason: their owner is an anonymous container id, not a named container id.
    for (node_tags, 0..) |tag, raw_index| {
        if (tag != .@"return") continue;
        const node: Ast.Node.Index = @enumFromInt(raw_index);
        const returned = tree.nodeData(node).opt_node.unwrap() orelse continue;
        var container_buffer: [2]Ast.Node.Index = undefined;
        const container = tree.fullContainerDecl(&container_buffer, returned) orelse continue;
        const span = source_ast.nodeSpan(tree, returned);
        const owner = containingFunction(
            index.functions.items,
            span,
            index.functions.items.len,
        ) orelse continue;

        var ordinal: usize = 1;
        for (index.anonymous_containers.items) |previous| {
            if (previous.function == owner) ordinal += 1;
        }
        const kind = if (container.ast.enum_token) |enum_token|
            tree.tokenSlice(enum_token)
        else
            tree.tokenSlice(container.ast.main_token);
        const name = try std.fmt.allocPrint(
            allocator,
            "<return {s} in {s}#{d}>",
            .{ kind, index.functions.items[owner].name, ordinal },
        );
        errdefer allocator.free(name);
        const anonymous_id: u32 = @intCast(index.anonymous_containers.items.len);
        const field_start: u32 = @intCast(index.anonymous_fields.items.len);
        for (container.ast.members) |member| {
            const field = tree.fullContainerField(member) orelse continue;
            const type_text: ?[]const u8 = if (field.ast.type_expr.unwrap()) |type_node|
                tree.getNodeSource(type_node)
            else
                null;
            try index.anonymous_fields.append(allocator, .{
                .id = @intCast(index.anonymous_fields.items.len),
                .anonymous_container_id = anonymous_id,
                .name = tree.tokenSlice(field.ast.main_token),
                .type_text = type_text,
                .documentation = documentationText(tree, field.ast.main_token),
                .span = source_ast.nodeSpan(tree, member),
            });
        }
        try index.anonymous_containers.append(allocator, .{
            .id = anonymous_id,
            .name = name,
            .kind = kind,
            .span = span,
            .function = owner,
            .field_start = field_start,
            .field_count = @intCast(index.anonymous_fields.items.len - field_start),
        });
    }

    // Every top-level declaration, not only the ones another fact happens to publish. A file-scope
    // `const` is invisible to the member list by design, and an import is exactly the declaration a
    // layout rule has to recognize first. `rootDecls` is the parser's own file-scope list, so this
    // loop adds no scope rule of its own.
    for (tree.rootDecls()) |node| {
        // The root container also lists its fields: a file whose type is `@This()` may write
        // `field: T,` at column 0. A field is a container member, not a declaration a layout rule
        // separates with blank lines, so it goes to its own list and stays out of this one.
        switch (tree.nodeTag(node)) {
            .container_field, .container_field_init, .container_field_align => {
                try index.root_fields.append(allocator, .{
                    .id = @intCast(index.root_fields.items.len),
                    .span = source_ast.nodeSpan(tree, node),
                });
                continue;
            },
            else => {},
        }
        var type_span = Span{ .start = 0, .end = 0 };
        if (tree.fullVarDecl(node)) |declaration| {
            if (declaration.ast.type_node.unwrap()) |type_node| {
                type_span = source_ast.nodeSpan(tree, type_node);
            } else if (declaration.ast.init_node.unwrap()) |init_node| {
                // An inferred declaration spells its type as the initializer (`const x = T{}`),
                // the same answer `MemberFact.type_span` gives for a container-level declaration.
                // A container declaration has its own fact and no type: its initializer *is* the
                // container, so publishing that span as a type would describe the wrong thing.
                var container_buffer: [2]Ast.Node.Index = undefined;
                if (tree.fullContainerDecl(&container_buffer, init_node) == null) {
                    type_span = source_ast.nodeSpan(tree, init_node);
                }
            }
        }
        try index.root_declarations.append(allocator, .{
            .id = @intCast(index.root_declarations.items.len),
            .name = rootDeclarationName(tree, node),
            .kind = rootDeclarationKind(tree, node),
            .span = source_ast.nodeSpan(tree, node),
            .type_span = type_span,
            .is_import = rootDeclarationIsImport(tree, node),
        });
    }

    // Tests are declarations too, but their owner is the registration question: a file-scope test
    // is registered when the facade creates the module's root type, while a nested one is not.
    // `root_declarations` already lists the file-scope ones; this list adds the owner so a gate can
    // name the nested case instead of inferring scope from text.
    for (node_tags, 0..) |tag, raw_index| {
        if (tag != .test_decl) continue;
        const node: Ast.Node.Index = @enumFromInt(raw_index);
        const span = source_ast.nodeSpan(tree, node);
        try index.test_declarations.append(allocator, .{
            .id = @intCast(index.test_declarations.items.len),
            .container_id = containingContainer(index.containers.items, span, index.containers.items.len),
            .name = rootDeclarationName(tree, node),
            .span = span,
        });
    }

    // Declarations whose initializer is a struct or array literal. Every scope is visited, because
    // a rewrite of the literal's spelling is a declaration-level edit wherever the declaration is
    // written; a function's local is the common case, and a container field is the case where the
    // annotation already exists.
    for (node_tags, 0..) |tag, raw_index| {
        const node: Ast.Node.Index = @enumFromInt(raw_index);
        switch (tag) {
            .global_var_decl, .local_var_decl, .simple_var_decl, .aligned_var_decl => {
                const declaration = tree.fullVarDecl(node) orelse continue;
                const init_node = declaration.ast.init_node.unwrap() orelse continue;
                try appendInitializer(allocator, &index, tree, .{
                    .span = source_ast.nodeSpan(tree, node),
                    .init_node = init_node,
                    .annotation = declaration.ast.type_node,
                    .name_span = declarationNameSpan(tree, declaration.ast.mut_token),
                });
            },
            .container_field, .container_field_init, .container_field_align => {
                const field = tree.fullContainerField(node) orelse continue;
                const init_node = field.ast.value_expr.unwrap() orelse continue;
                try appendInitializer(allocator, &index, tree, .{
                    .span = source_ast.nodeSpan(tree, node),
                    .init_node = init_node,
                    .annotation = field.ast.type_expr,
                    .name_span = spanOfToken(tree, field.ast.main_token),
                });
            },
            else => {},
        }
    }

    // Node order is not source order, and the rewrite plans edits by offset: publishing the facts
    // in the order the reader sees them is what lets a consumer report a file top to bottom.
    std.mem.sort(
        InitializerFact,
        index.initializers.items,
        {},
        struct {
            fn lessThan(_: void, left: InitializerFact, right: InitializerFact) bool {
                return left.span.start < right.span.start;
            }
        }.lessThan,
    );
    for (index.initializers.items, 0..) |*initializer, position| {
        initializer.id = @intCast(position);
    }

    return index;
}

const InitializerSource = struct {
    span: Span,
    init_node: Ast.Node.Index,
    annotation: Ast.Node.OptionalIndex,
    name_span: Span,
};

/// Publish one declaration's literal initializer when it has one.
///
/// A literal's kind is read from the parser's own classification: `fullStructInit` covers both
/// `Foo{ ... }` and `.{ ... }` (the latter has no `type_expr`), and `fullArrayInit` covers the
/// array spellings. Everything else -- a call, a name, a block -- is not a literal and yields no
/// fact, so a consumer sees "no initializer here" rather than a guess at what the expression is.
fn appendInitializer(
    allocator: Allocator,
    index: *Index,
    tree: *const Ast,
    source: InitializerSource,
) !void {
    var literal_buffer: [2]Ast.Node.Index = undefined;
    const found: struct {
        literal_kind: []const u8,
        type_expr: Ast.Node.OptionalIndex,
        lbrace: Ast.TokenIndex,
    } = found: {
        if (tree.fullStructInit(&literal_buffer, source.init_node)) |literal| {
            break :found .{
                .literal_kind = "struct",
                .type_expr = literal.ast.type_expr,
                .lbrace = literal.ast.lbrace,
            };
        }
        if (tree.fullArrayInit(&literal_buffer, source.init_node)) |literal| {
            break :found .{
                .literal_kind = "array",
                .type_expr = literal.ast.type_expr,
                .lbrace = literal.ast.lbrace,
            };
        }
        return;
    };

    // A literal's own type expression can hold an inferred length, and an annotation cannot spell
    // one: `var x: [_]u8 = .{ ... }` is rejected as "unable to infer array size". The scan is
    // token-level over the type's own span, so `[3][_]u8` is caught as well as `[_]u8`; `_` lexes
    // as an identifier and the only place it may stand in a type is an array length, which is
    // exactly the identifier a `[` precedes.
    const inferred_length = if (found.type_expr.unwrap()) |type_node|
        typeHasInferredLength(tree, type_node)
    else
        false;
    // A container declared inside the type expression cannot be lifted into an annotation: the
    // keywords are read from the token stream, so an identifier or a doc comment that happens to
    // contain `struct` is not a container declaration.
    const anonymous_type = if (found.type_expr.unwrap()) |type_node|
        typeDeclaresContainer(tree, type_node)
    else
        false;

    try index.initializers.append(allocator, .{
        .id = @intCast(index.initializers.items.len),
        .span = source.span,
        .literal_kind = found.literal_kind,
        .type_span = if (found.type_expr.unwrap()) |type_node| source_ast.nodeSpan(tree, type_node) else Span{ .start = 0, .end = 0 },
        .brace_span = spanOfToken(tree, found.lbrace),
        .annotation_span = if (source.annotation.unwrap()) |type_node| source_ast.nodeSpan(tree, type_node) else Span{ .start = 0, .end = 0 },
        .name_span = source.name_span,
        .inferred_length = inferred_length,
        .anonymous_type = anonymous_type,
    });
}

/// Whether a type expression declares a container or a function type in place.
///
/// `struct`, `union`, `enum` and `opaque` open a declaration; `fn` opens a signature. A type that
/// carries one of them is written out where it appears rather than named, so lifting its text into
/// a declaration's annotation would move the declaration without giving it a name.
fn typeDeclaresContainer(tree: *const Ast, type_node: Ast.Node.Index) bool {
    const first = tree.firstToken(type_node);
    const last = tree.lastToken(type_node);
    var token = first;
    while (token <= last) : (token += 1) {
        switch (tree.tokenTag(token)) {
            .keyword_struct, .keyword_union, .keyword_enum, .keyword_opaque, .keyword_fn => return true,
            else => {},
        }
    }
    return false;
}

/// Whether a type expression spells an inferred array length anywhere inside it.
fn typeHasInferredLength(tree: *const Ast, type_node: Ast.Node.Index) bool {
    const first = tree.firstToken(type_node);
    const last = tree.lastToken(type_node);
    var token = first;
    while (token <= last) : (token += 1) {
        if (tree.tokenTag(token) != .identifier) continue;
        if (!std.mem.eql(u8, tree.tokenSlice(token), "_")) continue;
        if (token > 0 and tree.tokenTag(token - 1) == .l_bracket) return true;
    }
    return false;
}

/// The span of the identifier a `const`/`var` writes after its mutability keyword.
fn declarationNameSpan(tree: *const Ast, mut_token: Ast.TokenIndex) Span {
    var token = mut_token + 1;
    while (token < tree.tokens.len) : (token += 1) {
        switch (tree.tokenTag(token)) {
            .identifier => return spanOfToken(tree, token),
            .equal, .semicolon => return Span{ .start = 0, .end = 0 },
            else => {},
        }
    }
    return Span{ .start = 0, .end = 0 };
}

fn spanOfToken(tree: *const Ast, token: Ast.TokenIndex) Span {
    return .{
        .start = tree.tokenStart(token),
        .end = tree.tokenStart(token) + @as(u32, @intCast(tree.tokenSlice(token).len)),
    };
}

/// The name a root declaration writes, or null for a `test` without one and for a `comptime` block.
/// A test's string literal is kept verbatim, quotes included: it is a label, not an identifier, and
/// stripping them would be a second spelling of the same name.
fn rootDeclarationName(tree: *const Ast, node: Ast.Node.Index) ?[]const u8 {
    return switch (tree.nodeTag(node)) {
        .fn_decl,
        .fn_proto,
        .fn_proto_multi,
        .fn_proto_one,
        .fn_proto_simple,
        => fn_name: {
            var parameter_buffer: [1]Ast.Node.Index = undefined;
            const function = tree.fullFnProto(&parameter_buffer, node) orelse break :fn_name null;
            break :fn_name if (function.name_token) |token| tree.tokenSlice(token) else null;
        },
        .global_var_decl, .local_var_decl, .simple_var_decl, .aligned_var_decl => declarationName(tree, node),
        .test_decl => test_name: {
            const data = tree.nodeData(node).opt_token_and_node;
            break :test_name if (data[0].unwrap()) |token| tree.tokenSlice(token) else null;
        },
        else => null,
    };
}

fn rootDeclarationKind(tree: *const Ast, node: Ast.Node.Index) []const u8 {
    return switch (tree.nodeTag(node)) {
        // A declaration and a prototype are both the same function to a consumer asking which
        // file-scope names exist: `extern fn f() void;` declares `f` exactly as `fn f() void {}`
        // does, and only the body differs. The prototype forms are separate AST tags, so they are
        // named here rather than falling through to the unclassified `@tagName` arm.
        .fn_decl,
        .fn_proto,
        .fn_proto_multi,
        .fn_proto_one,
        .fn_proto_simple,
        => fn_kind: {
            var parameter_buffer: [1]Ast.Node.Index = undefined;
            const function = tree.fullFnProto(&parameter_buffer, node) orelse break :fn_kind "fn";
            break :fn_kind if (tree.tokenTag(function.ast.fn_token) == .keyword_zfn) "zfn" else "fn";
        },
        .global_var_decl, .local_var_decl, .simple_var_decl, .aligned_var_decl => var_kind: {
            const declaration = tree.fullVarDecl(node) orelse break :var_kind "var";
            break :var_kind if (tree.tokenTag(declaration.ast.mut_token) == .keyword_var) "var" else "const";
        },
        .test_decl => "test",
        .@"comptime" => "comptime",
        else => @tagName(tree.nodeTag(node)),
    };
}

/// Whether the declaration's initializer is rooted at the `@import` builtin: the direct call or a
/// field access off one (`@import("x.zig").Name`). The second shape is how the pass re-exports a
/// symbol, and it belongs to the same import block as the call it reads. A conditional initializer
/// is deliberately not an import: its root is the condition, not a module.
fn rootDeclarationIsImport(tree: *const Ast, node: Ast.Node.Index) bool {
    switch (tree.nodeTag(node)) {
        .global_var_decl, .local_var_decl, .simple_var_decl, .aligned_var_decl => {},
        else => return false,
    }
    const declaration = tree.fullVarDecl(node) orelse return false;
    const init_node = declaration.ast.init_node.unwrap() orelse return false;
    return expressionRootsAtImport(tree, init_node);
}

fn expressionRootsAtImport(tree: *const Ast, node: Ast.Node.Index) bool {
    return switch (tree.nodeTag(node)) {
        .builtin_call_two, .builtin_call_two_comma, .builtin_call, .builtin_call_comma => std.mem.eql(u8, tree.tokenSlice(tree.firstToken(node)), "@import"),
        .field_access, .unwrap_optional => expressionRootsAtImport(
            tree,
            tree.nodeData(node).node_and_token[0],
        ),
        .array_access => expressionRootsAtImport(tree, tree.nodeData(node).node_and_node[0]),
        else => false,
    };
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
/// error set as a mismatch, which is the shape `tests/zfn-inferred-return.zig` pins. The bang is the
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

/// Method call syntax passes the receiver as the first argument, so an `anytype` parameter accepts
/// a receiver even though it does not name the namespace's concrete type.
fn firstParamIsAnyType(tree: *const Ast, function: *const Ast.full.FnProto) bool {
    var iterator = function.iterate(tree);
    const first = iterator.next() orelse return false;
    if (first.anytype_ellipsis3) |token| {
        return tree.tokenTag(token) == .keyword_anytype;
    }
    return false;
}

fn firstParamTypeSpan(tree: *const Ast, function: *const Ast.full.FnProto) Span {
    var iterator = function.iterate(tree);
    const first = iterator.next() orelse return Span{ .start = 0, .end = 0 };
    const type_expr = first.type_expr orelse return Span{ .start = 0, .end = 0 };
    return source_ast.nodeSpan(tree, type_expr);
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
    // The owner is the innermost function whose body contains the span, not whose whole
    // declaration does: a signature's return type can itself hold an `if`/`switch` expression,
    // and that construct is not executed by the function body. The client validates the same
    // body-span relation, so a fact in a parameter or return type publishes `function: null`.
    var best: ?usize = null;
    for (functions, 0..) |candidate, index| {
        if (index == current or !span_contains(candidate.body_span, span)) continue;
        if (best) |best_index| {
            if (span_len(candidate.body_span) < span_len(functions[best_index].body_span)) {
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

test "index a returned anonymous container without changing named paths" {
    const source =
        "fn Factory() type {\n" ++
        "    return struct {\n" ++
        "        ready: bool = false,\n" ++
        "        const Named = struct {\n" ++
        "            fn inner() void {}\n" ++
        "        };\n" ++
        "        fn first() void {}\n" ++
        "        fn second() void {}\n" ++
        "    };\n" ++
        "}\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 1), index.anonymous_containers.items.len);
    const anonymous = index.anonymous_containers.items[0];
    try std.testing.expectEqualStrings("<return struct in Factory#1>", anonymous.name);
    try std.testing.expectEqualStrings("struct", anonymous.kind);
    try std.testing.expectEqual(index.functions.items[0].id, anonymous.function);
    try std.testing.expect(span_contains(anonymous.span, index.functions.items[2].span));
    try std.testing.expectEqual(@as(u32, 1), anonymous.field_count);
    const anonymous_field = index.anonymous_fields.items[anonymous.field_start];
    try std.testing.expectEqual(anonymous.id, anonymous_field.anonymous_container_id);
    try std.testing.expectEqualStrings("ready", anonymous_field.name);
    try std.testing.expectEqualStrings("bool", anonymous_field.type_text.?);

    try std.testing.expectEqual(@as(usize, 1), index.containers.items.len);
    try std.testing.expectEqualStrings("Named", index.containers.items[0].name);
    try std.testing.expect(index.containers.items[0].parent == null);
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
        "    var mutable: u8 = 1;\n" ++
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
    for (index.members.items, 0..) |member, i| {
        names[i] = member.name;
        if (std.mem.eql(u8, member.name, "mutable")) {
            try std.testing.expectEqualStrings("var", member.kind);
        } else {
            try std.testing.expectEqualStrings("const", member.kind);
        }
    }
    const found = names[0..index.members.items.len];

    for (found) |name| {
        try std.testing.expect(std.mem.eql(u8, name, "kept") or
            std.mem.eql(u8, name, "mutable") or
            std.mem.eql(u8, name, "nested"));
    }
    try std.testing.expectEqual(@as(usize, 3), found.len);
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

test "the first parameter type is a span and anytype is a flag" {
    // `anytype` is not a type expression, so it has no node to span. Reading it from the parameter
    // text instead would make a method-call receiver indistinguishable from an unrelated first
    // argument.
    const source =
        "fn instance(self: *@This(), value: u8) void {}\n" ++
        "fn ordinary_fn(value: u8) void {}\n" ++
        "fn generic(value: anytype) void {}\n" ++
        "fn empty() void {}\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 4), index.functions.items.len);
    const instance_span = index.functions.items[0].first_param_type_span;
    try std.testing.expectEqualStrings("*@This()", document.source[instance_span.start..instance_span.end]);
    const ordinary_fn_span = index.functions.items[1].first_param_type_span;
    try std.testing.expectEqualStrings("u8", document.source[ordinary_fn_span.start..ordinary_fn_span.end]);
    try std.testing.expect(index.functions.items[2].first_param_is_anytype);
    try std.testing.expectEqual(@as(u32, 0), index.functions.items[2].first_param_type_span.start);
    try std.testing.expect(!index.functions.items[0].first_param_is_anytype);
    try std.testing.expectEqual(@as(u32, 0), index.functions.items[3].first_param_type_span.start);
}

test "a zfn fact is read off the source keyword" {
    // Upstream parses `zfn` and `fn` into the same `fn_proto` node and keeps the keyword on
    // `main_token`, so the fact has to read the tag. Inferring it from the name or from what the
    // body contains would call an ordinary function a zfn as soon as it yields.
    const source =
        "fn ordinary_fn() void {\n" ++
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

test "a signature conditional is not owned by the function body" {
    // `if` in a return type is written in the signature, outside the function's body span; the
    // owner relation and the client validation both use the body, so that conditional publishes
    // no function while an `if` in the body still names its function.
    const source =
        "const A = u8;\n" ++
        "const B = noreturn;\n" ++
        "fn f(cond: bool) if (cond) A else B {\n" ++
        "    if (cond) return;\n" ++
        "}\n" ++
        "fn g(x: u8) switch (x) {\n" ++
        "    0 => u8,\n" ++
        "    else => noreturn,\n" ++
        "} {\n" ++
        "    return;\n" ++
        "}\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 2), index.functions.items.len);
    try std.testing.expectEqual(@as(usize, 2), index.conditionals.items.len);
    try std.testing.expect(index.conditionals.items[0].span.start < index.functions.items[0].body_span.start);
    try std.testing.expectEqual(@as(?u32, null), index.conditionals.items[0].function);
    try std.testing.expectEqual(@as(?u32, 0), index.conditionals.items[1].function);
    try std.testing.expectEqual(@as(usize, 1), index.switches.items.len);
    try std.testing.expect(index.switches.items[0].span.start < index.functions.items[1].body_span.start);
    try std.testing.expectEqual(@as(?u32, null), index.switches.items[0].function);
}

test "root declarations cover imports, var kinds, tests and comptime blocks" {
    const source =
        "const std = @import(\"std\");\n" ++
        "const Alias = @import(\"std\").mem;\n" ++
        "const answer = 42;\n" ++
        "var counter: u8 = 0;\n" ++
        "/// Docs.\n" ++
        "pub fn run() void {}\n" ++
        "zfn drain() void {}\n" ++
        "extern fn prototype() void;\n" ++
        "test \"a case\" {}\n" ++
        "comptime {\n" ++
        "    _ = answer;\n" ++
        "}\n" ++
        "field: u8,\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 9), index.root_declarations.items.len);
    try std.testing.expectEqual(@as(usize, 1), index.root_fields.items.len);
    // `extern fn prototype() void;` is a prototype node, not a declaration node, and it still
    // declares the file-scope name `prototype`. A consumer asking which names exist cannot tell the
    // two apart, so both forms report the same kind and the same name.
    const expected_kinds = [_][]const u8{
        "const", "const", "const", "var", "fn", "zfn", "fn", "test", "comptime",
    };
    for (index.root_declarations.items, expected_kinds) |declaration, kind| {
        try std.testing.expectEqualStrings(kind, declaration.kind);
        try std.testing.expect(document.source[declaration.span.start..declaration.span.end].len > 0);
    }
    try std.testing.expect(index.root_declarations.items[0].is_import);
    try std.testing.expect(index.root_declarations.items[1].is_import);
    try std.testing.expect(!index.root_declarations.items[2].is_import);
    try std.testing.expectEqualStrings("std", index.root_declarations.items[0].name.?);
    try std.testing.expectEqualStrings("Alias", index.root_declarations.items[1].name.?);
    try std.testing.expectEqualStrings("answer", index.root_declarations.items[2].name.?);
    try std.testing.expectEqualStrings("prototype", index.root_declarations.items[6].name.?);
    try std.testing.expectEqualStrings("\"a case\"", index.root_declarations.items[7].name.?);
    try std.testing.expectEqual(@as(?[]const u8, null), index.root_declarations.items[8].name);
    // The type span follows the member rule: an annotation, or the initializer for an inferred
    // declaration. A function, test or `comptime` block has none.
    const import_decl = index.root_declarations.items[0];
    try std.testing.expectEqualStrings(
        "@import(\"std\")",
        document.source[import_decl.type_span.start..import_decl.type_span.end],
    );
    const counter_decl = index.root_declarations.items[3];
    try std.testing.expectEqualStrings(
        "u8",
        document.source[counter_decl.type_span.start..counter_decl.type_span.end],
    );
    const answer_decl = index.root_declarations.items[2];
    try std.testing.expectEqualStrings(
        "42",
        document.source[answer_decl.type_span.start..answer_decl.type_span.end],
    );
    try std.testing.expectEqual(@as(u32, 0), index.root_declarations.items[4].type_span.end);
}

test "test declarations publish the owner container" {
    const source =
        "test \"root\" {}\n" ++
        "const Owner = struct {\n" ++
        "    test \"nested\" {}\n" ++
        "};\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 1), index.containers.items.len);
    try std.testing.expectEqual(@as(usize, 2), index.test_declarations.items.len);
    try std.testing.expectEqual(@as(?u32, null), index.test_declarations.items[0].container_id);
    try std.testing.expectEqualStrings("\"root\"", index.test_declarations.items[0].name.?);
    try std.testing.expectEqual(index.containers.items[0].id, index.test_declarations.items[1].container_id.?);
    try std.testing.expectEqualStrings("\"nested\"", index.test_declarations.items[1].name.?);
}

test "return statements publish the returned expression" {
    const source =
        "fn make() type {\n" ++
        "    return struct { a: u32 };\n" ++
        "}\n" ++
        "fn bare() void {\n" ++
        "    return;\n" ++
        "}\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 2), index.return_statements.items.len);
    const returned = index.return_statements.items[0];
    const bare = index.return_statements.items[1];
    try std.testing.expect(returned.function != null);
    try std.testing.expect(bare.function != null);
    try std.testing.expect(returned.expr_span.end > returned.expr_span.start);
    try std.testing.expect(std.mem.indexOf(
        u8,
        document.source[returned.expr_span.start..returned.expr_span.end],
        "struct",
    ) != null);
    try std.testing.expectEqual(@as(u32, 0), bare.expr_span.end - bare.expr_span.start);
}

test "initializer facts separate a typed literal from an anonymous one" {
    // One declaration per shape the rewrite distinguishes: a typed struct literal, an anonymous
    // struct literal, a typed array literal whose length is spelled out, and one whose length is
    // inferred with `_`. The last two are the pair an annotation cannot interchange, which is why
    // `inferred_length` is published rather than left to a text comparison.
    const source =
        "const T = struct { a: u32 };\n" ++
        "fn f(x: u32) void {\n" ++
        "    const typed = T{ .a = x };\n" ++
        "    const anon: T = .{ .a = x };\n" ++
        "    const sized = [2]u32{ x, x };\n" ++
        "    const inferred = [_]u32{ x, x };\n" ++
        "    _ = .{ typed, anon, sized, inferred };\n" ++
        "}\n" ++
        "const Fielded = struct {\n" ++
        "    field: T = T{ .a = 0 },\n" ++
        "};\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 5), index.initializers.items.len);

    const typed = index.initializers.items[0];
    try std.testing.expectEqualStrings("struct", typed.literal_kind);
    try std.testing.expectEqualStrings("T", document.source[typed.type_span.start..typed.type_span.end]);
    try std.testing.expectEqualStrings("{", document.source[typed.brace_span.start..typed.brace_span.end]);
    try std.testing.expectEqual(@as(u32, 0), typed.annotation_span.end);
    try std.testing.expectEqualStrings("typed", document.source[typed.name_span.start..typed.name_span.end]);
    try std.testing.expect(!typed.inferred_length);

    // The anonymous literal already has an annotation and no type of its own: the pair of facts
    // that says "nothing to move, and a redundant spelling to drop".
    const anon = index.initializers.items[1];
    try std.testing.expectEqualStrings("struct", anon.literal_kind);
    try std.testing.expectEqual(@as(u32, 0), anon.type_span.end);
    try std.testing.expectEqualStrings("T", document.source[anon.annotation_span.start..anon.annotation_span.end]);
    try std.testing.expectEqualStrings("{", document.source[anon.brace_span.start..anon.brace_span.end]);

    const sized = index.initializers.items[2];
    try std.testing.expectEqualStrings("array", sized.literal_kind);
    try std.testing.expectEqualStrings("[2]u32", document.source[sized.type_span.start..sized.type_span.end]);
    try std.testing.expect(!sized.inferred_length);

    const inferred = index.initializers.items[3];
    try std.testing.expectEqualStrings("array", inferred.literal_kind);
    try std.testing.expectEqualStrings("[_]u32", document.source[inferred.type_span.start..inferred.type_span.end]);
    try std.testing.expect(inferred.inferred_length);

    // A container field is the shape whose annotation already exists: the rewrite only has to drop
    // the redundant type in front of the literal, and the fact publishes the field's name so a
    // report can say which declaration it edits.
    const field = index.initializers.items[4];
    try std.testing.expectEqualStrings("struct", field.literal_kind);
    try std.testing.expectEqualStrings("T", document.source[field.type_span.start..field.type_span.end]);
    try std.testing.expectEqualStrings("T", document.source[field.annotation_span.start..field.annotation_span.end]);
    try std.testing.expectEqualStrings("field", document.source[field.name_span.start..field.name_span.end]);
}

test "an inferred length is found inside a composed type expression" {
    // `[3][_]u8` is the shape a single-token check reads as an ordinary length: the `_` is not the
    // outermost count, and an annotation cannot spell it either. The scan therefore covers the
    // whole type expression rather than its first array level.
    const source =
        "const grid = [3][_]u8{ .{ 1, 2 }, .{ 3, 4 }, .{ 5, 6 } };\n";

    var document = try source_ast.Document.init(std.testing.allocator, source);
    defer document.deinit();

    var index = try build(std.testing.allocator, &document);
    defer index.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 1), index.initializers.items.len);
    try std.testing.expect(index.initializers.items[0].inferred_length);
}
