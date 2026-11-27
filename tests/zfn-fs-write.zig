const std = @import("std");
const Heap = @import("lib/Heap.zig");

// Real I/O inside a zfn: the task yields once, then creates a file, writes to it and closes it
// through a defer. The error set is spelled out (`anyerror`) so the spawn signatures agree on one
// root result type per file; the inferred spelling works too (twin:
// tests/zfn-inferred-errset-fs-write.zig). The file name is relative on purpose: the engine starts
// a case's binary inside that run's own log directory, so the write lands there and no two runs
// share a path.
pub const ZTaskContext = struct {
    pub const Result = anyerror!void;
    pub const ResumeArg = struct {};
};

zfn logger(path: []const u8, msg: []const u8) anyerror!void {
    _ = @yield();
    const f = try std.fs.cwd().createFile(path, .{});
    defer f.close();
    try f.writeAll(msg);
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, logger, .{ "fs-write-zfn.txt", "hello from zfn\n" });
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    try task.state.done;
    const content = try std.fs.cwd().readFileAlloc(gpa, "fs-write-zfn.txt", 1024);
    defer gpa.free(content);
    if (!std.mem.eql(u8, content, "hello from zfn\n")) return error.BadContent;
    std.debug.print("ok zfn-fs-write: {d} bytes\n", .{content.len});
}
