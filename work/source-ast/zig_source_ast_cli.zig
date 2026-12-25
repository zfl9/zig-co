const std = @import("std");
const builtin = @import("builtin");
const source_ast = @import("zig_source_ast.zig");
const ast_index = @import("zig_source_ast_index.zig");
const ast_facts = @import("zig_source_ast_facts.zig");

/// The schema this tool emits. A change to the shape emitted below is a schema change: bump
/// this number and refresh the baseline fixture in the same commit, so the fixture diff is the
/// review of what moved.
const SchemaVersion: u32 = 17;

/// The Zig release whose parser produced these spans. The field is the *parse* version, not the
/// exact build string: a fork build reports `0.15.2+co.<hash>` and carries upstream's parser
/// unchanged, so the spans it emits are the ones the checked-in baseline recorded. Reporting the
/// full build string would make every baseline comparison fail on a fork whose parser is identical.
fn zigParseVersion() []const u8 {
    const full = builtin.zig_version_string;
    const end = std.mem.indexOfScalar(u8, full, '+') orelse full.len;
    return full[0..end];
}

/// One file to index, with the path to report for it. The path is what lands in the JSON, so
/// a caller may hand in a source it never read from that path -- which is how the tests below
/// pin the output without depending on where the tree happens to live.
pub const Input = struct {
    path: []const u8,
    source: []const u8,
};

pub fn main() void {
    run() catch |err| {
        std.debug.print("zig-source-ast: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
}

fn run() !void {
    const allocator = std.heap.page_allocator;
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    if (args.len < 2) {
        std.debug.print("usage: zig-source-ast FILE...\n", .{});
        std.process.exit(2);
    }

    var sources = std.ArrayList([]u8).empty;
    defer {
        for (sources.items) |source| allocator.free(source);
        sources.deinit(allocator);
    }

    var inputs = std.ArrayList(Input).empty;
    defer inputs.deinit(allocator);

    for (args[1..]) |path| {
        const source = std.fs.cwd().readFileAlloc(
            allocator,
            path,
            std.math.maxInt(usize),
        ) catch |err| {
            std.debug.print("{s}: {s}\n", .{ path, @errorName(err) });
            return err;
        };
        try sources.append(allocator, source);
        try inputs.append(allocator, .{ .path = path, .source = source });
    }

    var stdout_buffer: [4096]u8 = undefined;
    var stdout = std.fs.File.stdout().writerStreaming(&stdout_buffer);
    defer stdout.interface.flush() catch {};

    var stderr_buffer: [1024]u8 = undefined;
    var stderr = std.fs.File.stderr().writerStreaming(&stderr_buffer);
    defer stderr.interface.flush() catch {};

    try emitBatch(allocator, &stdout.interface, &stderr.interface, inputs.items);
}

/// Index a batch of sources and emit one JSON document describing all of them.
///
/// Every file is parsed before the first byte is written, so a caller that reads the output as
/// one document never receives half a batch. A file that does not parse is reported on the
/// diagnostic writer, and the batch fails without touching the output writer.
pub fn emitBatch(
    allocator: std.mem.Allocator,
    out: *std.Io.Writer,
    diagnostics: *std.Io.Writer,
    inputs: []const Input,
) !void {
    var documents = std.ArrayList(source_ast.Document).empty;
    defer {
        for (documents.items) |*document| document.deinit();
        documents.deinit(allocator);
    }

    for (inputs) |input| {
        var document = try source_ast.Document.initUnchecked(allocator, input.source);
        if (document.tree.errors.len != 0) {
            try reportParseErrors(diagnostics, input.path, &document);
            document.deinit();
            return error.SourceParseFailed;
        }

        documents.append(allocator, document) catch |err| {
            document.deinit();
            return err;
        };
    }

    var indexes = std.ArrayList(ast_index.Index).empty;
    defer {
        for (indexes.items) |*index| index.deinit(allocator);
        indexes.deinit(allocator);
    }

    var fact_lists: std.ArrayList(std.ArrayList(ast_facts.Fact)) = .empty;
    defer {
        for (fact_lists.items) |*facts| ast_facts.deinit(facts, allocator);
        fact_lists.deinit(allocator);
    }

    for (documents.items) |*document| {
        var index = ast_index.build(allocator, document) catch |err| return err;
        indexes.append(allocator, index) catch |err| {
            index.deinit(allocator);
            return err;
        };
        const facts = ast_facts.build(allocator, document) catch |err| return err;
        fact_lists.append(allocator, facts) catch |err| {
            var owned = facts;
            ast_facts.deinit(&owned, allocator);
            return err;
        };
    }

    var output = std.json.Stringify{
        .writer = out,
        .options = .{ .whitespace = .minified },
    };

    try output.beginObject();

    try output.objectField("schema");
    try output.write(SchemaVersion);

    try output.objectField("tool");
    try output.beginObject();
    try output.objectField("name");
    try output.write("zig-source-ast");
    try output.objectField("zig_version");
    try output.write(zigParseVersion());
    try output.endObject();

    // Every `start`/`end` below is a byte offset into the file, because that is what
    // `std.zig.Ast` reports. A consumer that slices a decoded string by one is off by a character
    // per non-ASCII byte before the span and has no way to notice, so the unit is stated once here
    // and the client refuses a document that describes any other.
    try output.objectField("span_unit");
    try output.write("byte");

    try output.objectField("files");
    try output.beginArray();
    for (documents.items, indexes.items, fact_lists.items, inputs) |document, index, facts, input| {
        try output.beginObject();

        try output.objectField("path");
        try output.write(input.path);

        try output.objectField("source_length");
        try output.write(@as(u64, @intCast(document.source.len)));

        try output.objectField("root_declarations");
        try output.beginArray();
        for (index.root_declarations.items) |declaration| {
            try output.beginObject();

            try output.objectField("id");
            try output.write(declaration.id);

            try output.objectField("name");
            try writeOptionalText(&output, declaration.name);

            try output.objectField("kind");
            try output.write(declaration.kind);

            try output.objectField("span");
            try writeSpan(&output, declaration.span);

            try output.objectField("type_span");
            try writeSpan(&output, declaration.type_span);

            try output.objectField("is_import");
            try output.write(declaration.is_import);

            try output.endObject();
        }
        try output.endArray();

        try output.objectField("test_declarations");
        try output.beginArray();
        for (index.test_declarations.items) |test_declaration| {
            try output.beginObject();

            try output.objectField("id");
            try output.write(test_declaration.id);

            try output.objectField("container_id");
            try writeOptionalId(&output, test_declaration.container_id);

            try output.objectField("name");
            try writeOptionalText(&output, test_declaration.name);

            try output.objectField("span");
            try writeSpan(&output, test_declaration.span);

            try output.endObject();
        }
        try output.endArray();

        try output.objectField("root_fields");
        try output.beginArray();
        for (index.root_fields.items) |field| {
            try output.beginObject();

            try output.objectField("id");
            try output.write(field.id);

            try output.objectField("span");
            try writeSpan(&output, field.span);

            try output.endObject();
        }
        try output.endArray();

        try output.objectField("initializers");
        try output.beginArray();
        for (index.initializers.items) |initializer| {
            try output.beginObject();

            try output.objectField("id");
            try output.write(initializer.id);

            try output.objectField("span");
            try writeSpan(&output, initializer.span);

            try output.objectField("literal_kind");
            try output.write(initializer.literal_kind);

            try output.objectField("type_span");
            try writeSpan(&output, initializer.type_span);

            try output.objectField("brace_span");
            try writeSpan(&output, initializer.brace_span);

            try output.objectField("annotation_span");
            try writeSpan(&output, initializer.annotation_span);

            try output.objectField("name_span");
            try writeSpan(&output, initializer.name_span);

            try output.objectField("inferred_length");
            try output.write(initializer.inferred_length);

            try output.objectField("anonymous_type");
            try output.write(initializer.anonymous_type);

            try output.endObject();
        }
        try output.endArray();

        try output.objectField("parse_errors");
        try output.write(@as(u64, @intCast(document.tree.errors.len)));

        try output.objectField("functions");
        try output.beginArray();
        for (index.functions.items) |function| {
            try output.beginObject();

            try output.objectField("id");
            try output.write(function.id);

            try output.objectField("name");
            try output.write(function.name);

            try output.objectField("span");
            try writeSpan(&output, function.span);

            try output.objectField("body_span");
            try writeSpan(&output, function.body_span);

            try output.objectField("return_type_span");
            try writeSpan(&output, function.return_type_span);

            try output.objectField("first_param_type_span");
            try writeSpan(&output, function.first_param_type_span);

            try output.objectField("first_param_is_anytype");
            try output.write(function.first_param_is_anytype);

            try output.objectField("is_zfn");
            try output.write(function.is_zfn);

            try output.objectField("parent");
            try writeOptionalId(&output, function.parent);

            try output.endObject();
        }
        try output.endArray();

        try output.objectField("switches");
        try output.beginArray();
        for (index.switches.items) |switch_fact| {
            try output.beginObject();

            try output.objectField("id");
            try output.write(switch_fact.id);

            try output.objectField("function");
            try writeOptionalId(&output, switch_fact.function);

            try output.objectField("parent");
            try writeOptionalId(&output, switch_fact.parent);

            try output.objectField("span");
            try writeSpan(&output, switch_fact.span);

            try output.objectField("condition_span");
            try writeSpan(&output, switch_fact.condition_span);

            try output.objectField("cases");
            try output.beginArray();

            const case_start: usize = @intCast(switch_fact.case_start);
            const case_count: usize = @intCast(switch_fact.case_count);
            for (index.cases.items[case_start .. case_start + case_count]) |case_fact| {
                try output.beginObject();

                try output.objectField("id");
                try output.write(case_fact.id);

                try output.objectField("labels");
                try output.beginArray();
                const label_start: usize = @intCast(case_fact.label_start);
                const label_count: usize = @intCast(case_fact.label_count);
                for (index.labels.items[label_start .. label_start + label_count]) |label| {
                    try output.write(label);
                }
                try output.endArray();

                try output.objectField("is_inline");
                try output.write(case_fact.is_inline);

                try output.objectField("span");
                try writeSpan(&output, case_fact.span);

                try output.objectField("target_span");
                try writeSpan(&output, case_fact.target_span);

                try output.endObject();
            }
            try output.endArray();
            try output.endObject();
        }
        try output.endArray();

        try output.objectField("loops");
        try output.beginArray();
        for (index.loops.items) |loop| {
            try output.beginObject();

            try output.objectField("id");
            try output.write(loop.id);

            try output.objectField("function");
            try writeOptionalId(&output, loop.function);

            try output.objectField("kind");
            try output.write(loop.kind);

            try output.objectField("span");
            try writeSpan(&output, loop.span);

            try output.objectField("body_span");
            try writeSpan(&output, loop.body_span);

            try output.objectField("else_span");
            try writeSpan(&output, loop.else_span);

            try output.endObject();
        }
        try output.endArray();

        try output.objectField("conditionals");
        try output.beginArray();
        for (index.conditionals.items) |conditional| {
            try output.beginObject();

            try output.objectField("id");
            try output.write(conditional.id);

            try output.objectField("function");
            try writeOptionalId(&output, conditional.function);

            try output.objectField("span");
            try writeSpan(&output, conditional.span);

            try output.objectField("condition_span");
            try writeSpan(&output, conditional.condition_span);

            try output.objectField("body_span");
            try writeSpan(&output, conditional.body_span);

            try output.objectField("else_span");
            try writeSpan(&output, conditional.else_span);

            try output.endObject();
        }
        try output.endArray();

        try output.objectField("return_statements");
        try output.beginArray();
        for (index.return_statements.items) |statement| {
            try output.beginObject();

            try output.objectField("id");
            try output.write(statement.id);

            try output.objectField("function");
            try writeOptionalId(&output, statement.function);

            try output.objectField("span");
            try writeSpan(&output, statement.span);

            try output.objectField("expr_span");
            try writeSpan(&output, statement.expr_span);

            try output.endObject();
        }
        try output.endArray();

        try output.objectField("containers");
        try output.beginArray();
        for (index.containers.items) |container| {
            try output.beginObject();

            try output.objectField("id");
            try output.write(container.id);

            try output.objectField("name");
            try output.write(container.name);

            try output.objectField("kind");
            try output.write(container.kind);

            try output.objectField("span");
            try writeSpan(&output, container.span);

            try output.objectField("parent");
            try writeOptionalId(&output, container.parent);

            try output.objectField("field_start");
            try output.write(container.field_start);

            try output.objectField("field_count");
            try output.write(container.field_count);

            try output.endObject();
        }
        try output.endArray();

        // Separate from `containers` so a returned literal does not become a named path's parent.
        // `function` is a function id, not a container parent, so the merge rebases it correctly.
        try output.objectField("anonymous_containers");
        try output.beginArray();
        for (index.anonymous_containers.items) |container| {
            try output.beginObject();

            try output.objectField("id");
            try output.write(container.id);

            try output.objectField("name");
            try output.write(container.name);

            try output.objectField("kind");
            try output.write(container.kind);

            try output.objectField("span");
            try writeSpan(&output, container.span);

            try output.objectField("function");
            try output.write(container.function);

            try output.objectField("field_start");
            try output.write(container.field_start);

            try output.objectField("field_count");
            try output.write(container.field_count);

            try output.endObject();
        }
        try output.endArray();

        try output.objectField("members");
        try output.beginArray();
        for (index.members.items) |member| {
            try output.beginObject();

            try output.objectField("id");
            try output.write(member.id);

            try output.objectField("container_id");
            try output.write(member.container_id);

            try output.objectField("name");
            try output.write(member.name);

            try output.objectField("kind");
            try output.write(member.kind);

            try output.objectField("type_span");
            try writeSpan(&output, member.type_span);

            try output.objectField("span");
            try writeSpan(&output, member.span);

            try output.endObject();
        }
        try output.endArray();

        try output.objectField("fields");
        try output.beginArray();
        for (index.fields.items) |field| {
            try output.beginObject();

            try output.objectField("id");
            try output.write(field.id);

            try output.objectField("container_id");
            try output.write(field.container_id);

            try output.objectField("name");
            try output.write(field.name);

            try output.objectField("type_text");
            try writeOptionalText(&output, field.type_text);

            try output.objectField("documentation");
            try writeOptionalText(&output, field.documentation);

            try output.objectField("span");
            try writeSpan(&output, field.span);

            try output.endObject();
        }
        try output.endArray();

        try output.objectField("anonymous_fields");
        try output.beginArray();
        for (index.anonymous_fields.items) |field| {
            try output.beginObject();

            try output.objectField("id");
            try output.write(field.id);

            try output.objectField("anonymous_container_id");
            try output.write(field.anonymous_container_id);

            try output.objectField("name");
            try output.write(field.name);

            try output.objectField("type_text");
            try writeOptionalText(&output, field.type_text);

            try output.objectField("documentation");
            try writeOptionalText(&output, field.documentation);

            try output.objectField("span");
            try writeSpan(&output, field.span);

            try output.endObject();
        }
        try output.endArray();

        try output.objectField("token_facts");
        try output.beginArray();
        for (facts.items) |fact| {
            try output.beginObject();

            try output.objectField("kind");
            try output.write(@tagName(fact.kind));

            try output.objectField("span");
            try writeSpan(&output, fact.span);

            try output.objectField("base");
            try writeSpan(&output, fact.base);

            try output.objectField("name");
            try writeSpan(&output, fact.name);

            try output.objectField("left");
            try writeSpan(&output, fact.left);

            try output.objectField("parts");
            try output.beginArray();
            for (fact.parts) |part| try writeSpan(&output, part);
            try output.endArray();

            try output.objectField("values");
            try output.beginArray();
            for (fact.values) |value| try writeSpan(&output, value);
            try output.endArray();

            try output.objectField("is_slice");
            try output.write(fact.is_slice);

            try output.objectField("arg_literals");
            try output.beginArray();
            for (fact.arg_literals) |literal| {
                try output.beginObject();

                try output.objectField("span");
                try writeSpan(&output, literal.span);

                try output.objectField("complete");
                try output.write(literal.complete);

                try output.endObject();
            }
            try output.endArray();

            try output.endObject();
        }
        try output.endArray();

        try output.endObject();
    }
    try output.endArray();

    try output.endObject();
    try out.writeByte('\n');
}

fn writeSpan(output: *std.json.Stringify, span: source_ast.Span) !void {
    try output.beginObject();

    try output.objectField("start");
    try output.write(span.start);

    try output.objectField("end");
    try output.write(span.end);

    try output.endObject();
}

fn writeOptionalId(output: *std.json.Stringify, id: ?u32) !void {
    if (id) |value| {
        try output.write(value);
    } else {
        try output.write(@as(?u32, null));
    }
}

fn writeOptionalText(output: *std.json.Stringify, text: ?[]const u8) !void {
    if (text) |value| {
        try output.write(value);
    } else {
        try output.write(@as(?[]const u8, null));
    }
}

fn reportParseErrors(
    diagnostics: *std.Io.Writer,
    path: []const u8,
    document: *const source_ast.Document,
) !void {
    for (document.tree.errors) |parse_error| {
        const location = document.tree.tokenLocation(
            document.tree.tokenStart(parse_error.token),
            parse_error.token,
        );
        const kind = if (parse_error.is_note) "note" else "error";

        try diagnostics.print("{s}:{d}:{d}: {s} {s} near '{s}'\n", .{
            path,
            location.line + 1,
            location.column + 1,
            kind,
            @tagName(parse_error.tag),
            document.tree.tokenSlice(parse_error.token),
        });
    }
}

const baseline_input_source = @embedFile("testdata/zig-source-ast-baseline-input.zig");
const baseline_second_source = @embedFile("testdata/zig-source-ast-baseline-second.zig");
const baseline_json = @embedFile("testdata/zig-source-ast-baseline.json");

/// The fixture pins byte spans and names the Zig release that produced them, so it describes
/// one release. The two lockstep gates are pinned to the same release by the wrapper script.
///
/// The comparison is on the *parse* version, not the exact build string: the fork reports
/// `0.15.2+co.<hash>` and carries upstream's parser unchanged, so its spans are the ones the
/// fixture recorded. A different release is not a weaker check but a meaningless one.
const BaselineZigVersion = "0.15.2";

/// Where the fixture lives, relative to the repository root the tools are invoked from. The
/// directory is opened rather than created, so a run from the wrong place fails instead of
/// leaving a stray fixture tree behind. The bridge builds with its own cache generation, and its
/// working directory is the repository root (`source-ast/run.sh` may be reached from anywhere, so
/// the path cannot be relative to the script), which is why this names the bridge's own directory.
const BaselineDirectory = "work/source-ast/testdata";
const BaselineFile = "zig-source-ast-baseline.json";

test "the emitted JSON matches the checked-in baseline" {
    if (!std.mem.eql(u8, zigParseVersion(), BaselineZigVersion)) {
        std.debug.print("the baseline fixture describes Zig {s}; running {s}\n", .{
            BaselineZigVersion,
            builtin.zig_version_string,
        });
        return error.BaselineDescribesAnotherZig;
    }

    var rendered: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer rendered.deinit();
    var diagnostics: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer diagnostics.deinit();

    try emitBatch(std.testing.allocator, &rendered.writer, &diagnostics.writer, &.{
        .{ .path = "baseline-input.zig", .source = baseline_input_source },
        .{ .path = "baseline-second.zig", .source = baseline_second_source },
    });

    if (diagnostics.written().len != 0) {
        std.debug.print("unexpected diagnostic: {s}\n", .{diagnostics.written()});
        return error.UnexpectedDiagnostic;
    }

    if (std.posix.getenv("ZIG_SOURCE_AST_ACCEPT_BASELINE") == null) {
        try std.testing.expectEqualStrings(baseline_json, rendered.written());
        return;
    }

    var directory = try std.fs.cwd().openDir(BaselineDirectory, .{});
    defer directory.close();
    try directory.writeFile(.{ .sub_path = BaselineFile, .data = rendered.written() });
    std.debug.print("baseline refreshed: {s}/{s}\n", .{ BaselineDirectory, BaselineFile });
}

test "a batch with one unparsable file writes no JSON at all" {
    var rendered: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer rendered.deinit();
    var diagnostics: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer diagnostics.deinit();

    try std.testing.expectError(error.SourceParseFailed, emitBatch(
        std.testing.allocator,
        &rendered.writer,
        &diagnostics.writer,
        &.{
            .{ .path = "good.zig", .source = "pub const answer = 42;\n" },
            .{ .path = "bad.zig", .source = "pub fn broken(\n" },
        },
    ));
    try std.testing.expectEqual(@as(usize, 0), rendered.written().len);
    try std.testing.expect(std.mem.startsWith(u8, diagnostics.written(), "bad.zig:1:"));
    try std.testing.expect(std.mem.indexOf(u8, diagnostics.written(), " error ") != null);
}
