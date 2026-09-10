// [R2 graduated] std.fs file write and read-back inside a z_fn (a real async program: logging and
// persistence).
// createFile/writeAll after the yield; main reads the content back to verify.

const std = @import("std");

pub const ztask_meta = struct {
    // Scaffolding only: logger keeps its inferred !void (broad fs errors are not
    // explicitizable); the spawn pins the gate until multi-shape units exist.
    pub const ResultType = anyerror!void;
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
