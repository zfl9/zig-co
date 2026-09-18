// error: z_fn with inferred error set is not supported yet
// Real I/O inside a z_fn, written with an inferred error set (`!void`, the natural spelling for
// fs errors). Only that spelling is rejected: tests/zfn-fs-write.zig runs the same program with
// `anyerror!void` and is green, so the capability itself works and this pin isolates the
// declaration-time limitation documented in docs/zpass-open-issues.md item 21.
// Tentative NYI pin (promote on implementation), not a by-design guard.

const std = @import("std");

pub const ztask_traits = struct {
    // The spawn agrees with the inferred return type's payload; the explicit form of this same
    // unit (anyerror!void) is green in tests/zfn-fs-write.zig.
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
