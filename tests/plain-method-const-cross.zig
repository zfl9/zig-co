// [V80 graduated] A non-generic method call (field_call) result bound to a const across a suspend:
// fieldCallRetTy gained the obj shape make_ptr_const (const local) plus param --
// type inference connects to zSnapDestTy; the M2.5 ordinary const-call promotion slot mechanism takes over.
// A generic instance obj (Wrap(u32).get()) lacks the closure context during scanning (proven by a
// closure_get panic on empty captures) and is still rejected gracefully; see the same-named file
// under tests-reject.
const std = @import("std");
// A non-generic struct method call result across a suspend.
// Expect: 6.
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
const S = struct { v: u32, fn get(self: S) u32 { return self.v; } };
z_fn job() u32 {
    const s: S = .{ .v = 5 };
    const x = s.get();
    _ = @yield();
    return x + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 6) {
        std.debug.print("FAIL plain-method-const-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok plain-method-const-cross: {d}\n", .{got});
}
