const std = @import("std");
// Real I/O inside a z_fn with an inferred error set (`!void`, the natural spelling for fs
// errors): the set resolves demand-driven, and the spawn Result agrees by coercion
// (`anyerror` on top). Twin of tests/zfn-fs-write.zig (explicit `anyerror!void` spelling).

pub const ZTaskContext = struct {
    pub const Result = anyerror!void;
    pub const ResumeArg = struct {};
};

z_fn logger(path: []const u8, msg: []const u8) !void {
    _ = @yield();
    const f = try std.fs.cwd().createFile(path, .{});
    defer f.close();
    try f.writeAll(msg);
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, logger, .{ "work/tmp/r2-fs-test.txt", "hello from z_fn\n" });
    while (rt.state == .yielded) @resume(rt, .{});
    // verify the file content
    const content = try std.fs.cwd().readFileAlloc(gpa, "work/tmp/r2-fs-test.txt", 1024);
    defer gpa.free(content);
    if (!std.mem.eql(u8, content, "hello from z_fn\n")) {
        std.debug.panic("content mismatch: '{s}'", .{content});
    }
    std.debug.print("ok: fs write + read\n", .{});
}
