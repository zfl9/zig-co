const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// The shared child slot is sized for the largest child frame and carries the strictest child frame
// alignment. This case makes the two demands disagree: the small child asks for more alignment than
// the large one, so the slot's storage type is the large child's frame and only the slot's declared
// alignment can put the small child on its own boundary.
// Expect: 0.

// Frame alignment 64 (its local), frame size small: pc plus one 8-byte local at offset 64, rounded
// up to the frame alignment.
zfn child_align64() u32 {
    var a: [8]u8 align(64) = [_]u8{0} ** 8;
    const b0 = @intFromPtr(&a[0]) % 64;
    _ = @yield();
    const b1 = @intFromPtr(&a[0]) % 64;
    return @intCast((b0 << 8) | b1);
}

// Frame alignment 8 (its local), frame size large: this frame becomes the slot's storage type, and
// its own alignment is not enough for the child frame above.
zfn child_align8() u32 {
    var big: [192]u8 align(8) = [_]u8{0} ** 192;
    const b0 = @intFromPtr(&big[0]) % 8;
    _ = @yield();
    const b1 = @intFromPtr(&big[0]) % 8;
    return @intCast((b0 << 8) | b1);
}

zfn job() u32 {
    var p: [8]u8 align(16) = [_]u8{0} ** 8;
    const p0 = @intFromPtr(&p[0]) % 16;
    const r64 = zcall child_align64();
    const p1 = @intFromPtr(&p[0]) % 16;
    const r8 = zcall child_align8();
    const p2 = @intFromPtr(&p[0]) % 16;
    if (p0 != 0 or p1 != 0 or p2 != 0) {
        std.debug.print("FAIL frame-align-child-mixed: parent local p0={d} p1={d} p2={d}\n", .{ p0, p1, p2 });
        return 1;
    }
    if (r64 != 0) {
        std.debug.print("FAIL frame-align-child-mixed: child align(64) saw {d}\n", .{r64});
        return 2;
    }
    if (r8 != 0) {
        std.debug.print("FAIL frame-align-child-mixed: child align(8) saw {d}\n", .{r8});
        return 3;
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
        std.debug.print("FAIL frame-align-child-mixed: got {d} want 0\n", .{got});
        return error.AlignmentViolation;
    }
    std.debug.print("ok frame-align-child-mixed: the strictest child alignment reached the slot\n", .{});
}
