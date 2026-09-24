const std = @import("std");
const builtin = @import("builtin");
const source_ast = @import("zig_source_ast.zig");
const ast_index = @import("zig_source_ast_index.zig");
const ast_facts = @import("zig_source_ast_facts.zig");

const SchemaVersion: u32 = 2;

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

    var documents = std.ArrayList(source_ast.Document).empty;
    defer {
        for (documents.items) |*document| document.deinit();
        documents.deinit(allocator);
    }

    var indexes = std.ArrayList(ast_index.Index).empty;
    defer {
        for (indexes.items) |*index| index.deinit(allocator);
        indexes.deinit(allocator);
    }

    for (args[1..]) |path| {
        const source = std.fs.cwd().readFileAlloc(
            allocator,
            path,
            std.math.maxInt(usize),
        ) catch |err| {
            std.debug.print("{s}: {s}\n", .{ path, @errorName(err) });
            return err;
        };
        defer allocator.free(source);

        var document = try source_ast.Document.initUnchecked(allocator, source);
        if (document.tree.errors.len != 0) {
            reportParseErrors(path, &document);
            document.deinit();
            return error.SourceParseFailed;
        }

        documents.append(allocator, document) catch |err| {
            document.deinit();
            return err;
        };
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

    var stdout_buffer: [4096]u8 = undefined;
    var stdout = std.fs.File.stdout().writerStreaming(&stdout_buffer);
    defer stdout.interface.flush() catch {};

    var output = std.json.Stringify{
        .writer = &stdout.interface,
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
    try output.write(builtin.zig_version_string);
    try output.endObject();

    try output.objectField("files");
    try output.beginArray();
    for (documents.items, indexes.items, fact_lists.items, args[1..]) |document, index, facts, path| {
        try output.beginObject();

        try output.objectField("path");
        try output.write(path);

        try output.objectField("source_length");
        try output.write(@as(u64, @intCast(document.source.len)));

        try output.objectField("root_declarations");
        try output.write(@as(u64, @intCast(document.tree.rootDecls().len)));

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

            try output.endObject();
        }
        try output.endArray();

        try output.endObject();
    }
    try output.endArray();

    try output.endObject();
    try stdout.interface.writeByte('\n');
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

fn reportParseErrors(path: []const u8, document: *const source_ast.Document) void {
    for (document.tree.errors) |parse_error| {
        const location = document.tree.tokenLocation(
            document.tree.tokenStart(parse_error.token),
            parse_error.token,
        );
        const kind = if (parse_error.is_note) "note" else "error";

        std.debug.print("{s}:{d}:{d}: {s} {s} near '{s}'\n", .{
            path,
            location.line + 1,
            location.column + 1,
            kind,
            @tagName(parse_error.tag),
            document.tree.tokenSlice(parse_error.token),
        });
    }
}
