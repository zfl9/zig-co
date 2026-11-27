const std = @import("std");
const Heap = @import("lib/Heap.zig");
// Real I/O inside a zfn with an inferred error set (`!void`, the natural spelling for fs
// errors): the set resolves demand-driven, and the spawn Result agrees by coercion
// (`anyerror` on top). Twin of tests/zfn-fs-write.zig (explicit `anyerror!void` spelling). The file
// name is relative because the engine runs a case's binary inside that run's own log directory.

pub const ZTaskContext = struct {
    pub const Result = anyerror!void;
    pub const ResumeArg = struct {};
};

zfn logger(path: []const u8, msg: []const u8) !void {
    _ = @yield();
    const f = try std.fs.cwd().createFile(path, .{});
    defer f.close();
    try f.writeAll(msg);
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, logger, .{ "r2-fs-test.txt", "hello from zfn\n" });
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    // verify the file content
    const content = try std.fs.cwd().readFileAlloc(gpa, "r2-fs-test.txt", 1024);
    defer gpa.free(content);
    if (!std.mem.eql(u8, content, "hello from zfn\n")) {
        std.debug.panic("content mismatch: '{s}'", .{content});
    }
    std.debug.print("ok: fs write + read\n", .{});
}
