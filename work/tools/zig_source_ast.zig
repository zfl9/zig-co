const std = @import("std");

pub const Ast = std.zig.Ast;
pub const Allocator = std.mem.Allocator;

pub const Span = struct {
    start: u32,
    end: u32,
};

pub const Document = struct {
    arena: std.heap.ArenaAllocator,
    source: [:0]const u8,
    tree: Ast,

    pub fn init(allocator: Allocator, source: []const u8) !Document {
        var document = try initUnchecked(allocator, source);
        if (document.tree.errors.len != 0) {
            document.deinit();
            return error.SourceParseFailed;
        }
        return document;
    }

    pub fn initUnchecked(allocator: Allocator, source: []const u8) !Document {
        var arena = std.heap.ArenaAllocator.init(allocator);
        errdefer arena.deinit();

        const source_z = try arena.allocator().dupeZ(u8, source);
        const tree = try Ast.parse(arena.allocator(), source_z, .zig);

        return .{
            .arena = arena,
            .source = source_z,
            .tree = tree,
        };
    }

    pub fn deinit(self: *Document) void {
        self.tree.deinit(self.arena.allocator());
        self.arena.deinit();
        self.* = undefined;
    }
};

pub fn open(allocator: Allocator, path: []const u8) !Document {
    const source = try std.fs.cwd().readFileAlloc(
        allocator,
        path,
        std.math.maxInt(usize),
    );
    defer allocator.free(source);

    return Document.init(allocator, source);
}

pub fn nodeSpan(tree: *const Ast, node: Ast.Node.Index) Span {
    const first = tree.firstToken(node);
    const last = tree.lastToken(node);
    const start = tree.tokenStart(first);
    const end = tree.tokenStart(last) + @as(u32, @intCast(tree.tokenSlice(last).len));

    return .{
        .start = start,
        .end = end,
    };
}

test "node span covers the complete source" {
    var document = try Document.init(
        std.testing.allocator,
        "const answer = 42;\n",
    );
    defer document.deinit();

    const span = nodeSpan(&document.tree, .root);
    try std.testing.expectEqual(
        @as(u32, @intCast(document.source.len)),
        span.end,
    );
    try std.testing.expectEqualStrings(
        document.source,
        document.source[span.start..span.end],
    );
}

test "parse valid Zig source" {
    var document = try Document.init(std.testing.allocator, "const answer = 42;\n");
    defer document.deinit();

    try std.testing.expectEqual(@as(usize, 0), document.tree.errors.len);
}

test "reject malformed Zig source" {
    try std.testing.expectError(
        error.SourceParseFailed,
        Document.init(std.testing.allocator, "pub fn broken(\n"),
    );
}
