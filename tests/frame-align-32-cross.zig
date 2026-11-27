const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A local that declares an alignment override and crosses a suspend: promotion into the frame has
// to keep what the declaration promised. Zig honors `align(N)` on a stack local, so a promoted one
// that came back with a weaker address would silently hand `@alignCast`, `@ptrCast` and LLVM's
// aligned accesses a pointer that lies about its alignment.
// Expect: 0 (the address of `arr` is a multiple of 32 before and after the suspend).

zfn job() u32 {
    var arr: [8]u8 align(32) = [_]u8{0} ** 8;
    const before = @intFromPtr(&arr[0]) % 32;
    _ = @yield();
    const after = @intFromPtr(&arr[0]) % 32;
    if (before != 0 or after != 0) {
        std.debug.print("FAIL frame-align-32-cross: misaligned before={d} after={d}\n", .{ before, after });
        return 1;
    }
    return 0;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 0) {
        std.debug.print("FAIL frame-align-32-cross: got {d} want 0\n", .{got});
        return error.AlignmentViolation;
    }
    std.debug.print("ok frame-align-32-cross: align(32) local kept its boundary across the suspend\n", .{});
}
