const std = @import("std");

// Real I/O inside a z_fn: the task yields once, then creates a file, writes to it and closes it
// through a defer. The error set is spelled out (`anyerror`) so the spawn signatures agree on one
// root result type per file; the inferred spelling works too (twin:
// tests/zfn-inferred-errset-fs-write.zig).
pub const ZTaskContext = struct {
    pub const Result = anyerror!void;
    pub const ResumeArg = struct {};
};

z_fn logger(path: []const u8, msg: []const u8) anyerror!void {
    _ = @yield();
    const f = try std.fs.cwd().createFile(path, .{});
    defer f.close();
    try f.writeAll(msg);
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, logger, .{ "work/tmp/fs-write-zfn.txt", "hello from z_fn\n" });
    while (rt.state == .yielded) @resume(rt, .{});
    try rt.state.done;
    const content = try std.fs.cwd().readFileAlloc(gpa, "work/tmp/fs-write-zfn.txt", 1024);
    defer gpa.free(content);
    if (!std.mem.eql(u8, content, "hello from z_fn\n")) return error.BadContent;
    std.debug.print("ok zfn-fs-write: {d} bytes\n", .{content.len});
}
