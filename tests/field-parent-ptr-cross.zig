const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// @fieldParentPtr recovers the outer struct pointer from a member pointer, then derefs across a suspend.
// Expect: 43 (1*40+3).
const Outer = struct { tag: u32, inner: Inner };
const Inner = struct { x: u32, y: u32 };
z_fn job() u32 {
    var o: Outer = .{ .tag = 1, .inner = .{ .x = 5, .y = 3 } };
    const p: *Inner = &o.inner;
    const back: *Outer = @fieldParentPtr("inner", p);
    _ = @yield();
    return back.tag * 40 + back.inner.y;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 43) {
        std.debug.print("FAIL field-parent-ptr-cross: got {d} want 43\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok field-parent-ptr-cross: {d}\n", .{got});
}

