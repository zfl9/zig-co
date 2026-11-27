const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const P = struct { a: u32, b: u32, c: u32 };
// Struct value across a suspend, with the source mutated after the snapshot is taken (the
// array-of-union case in tests covers the aggregate family, this one the struct shape).
zfn job() u32 {
    var x: u32 = 5;
    const p = P{ .a = x, .b = x + 1, .c = x + 2 };
    x = 77;
    _ = @yield();
    return p.a * 100 + p.c;
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const task = try @spawn(gpa_state.allocator(), job, .{});
    defer task.free(gpa_state.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 507) {
        std.debug.print("FAIL struct-value-cross: got {d} want 507\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok struct-value-cross: {d}\n", .{got});
}
