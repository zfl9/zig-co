// [V81 graduated] @intFromPtr/@ptrFromInt pointer round trip across a suspend: the address-take
// special case --
// int_from_ptr's AIR bitcast (usize <- pointer) takes the slot *address*, not its *contents*:
// a derived in-frame slot (a derived/slot root) has a constant address across a suspend, and a user
// write crossing it
// changes only the contents, not the address -> the write-crossing predicate does not apply and the
// case is admitted.
// The false-kill mechanism: zMemRootId judges a derived chain unknown -> the zUserStoreBetween full
// scan mistakes p's
// initialization write for a crossing write to x's slot. A bare stack-local root still dangles
// across segments and is rejected.
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Pointer -> integer -> pointer round trip (@intFromPtr/@ptrFromInt) with a deref across a suspend.
// Expect: 42.

z_fn job() u32 {
    var x: u32 = 42;
    const addr = @intFromPtr(&x);
    const p: *u32 = @ptrFromInt(addr);
    _ = @yield();
    return p.*;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL int-ptr-roundtrip-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok int-ptr-roundtrip-cross: {d}\n", .{got});
}

