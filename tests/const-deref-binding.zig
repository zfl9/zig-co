// A pointer deref bound to a const inside a zfn across a suspend (`const v = p.*` with p from
// @ptrCast). The chain descent must tell a first-order load (slot read) apart from a second-order
// load (deref of a value): the const-binding path descends one childType level
// instead of taking the root slot type as the value's type (the old symptom was "expected '*u8',
// found 'u8'", ordinary-fn semantics were already correct). The direct-deref spelling is covered by
// tests/ptrcast-cross.zig. The z-instruction-free spelling fell under the must-contain rule, which
// masked the deref-binding capability this case pins.
// The result is asserted: the pilot original only printed it.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn job() u32 {
    var x: u32 = 0x1234;
    const p: *u8 = @as(*u8, @ptrCast(&x));
    // A zfn body needs a z element; the z instruction also makes this a cross-suspend const binding,
    // which is the shape the case is about.
    _ = @yield();
    const v = p.*;
    return v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    // No yield: already done if it compiles (re-driving done is UB).
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    // p is a *u8 over a u32: the deref yields the low byte of 0x1234 (0x34 = 52) on this target,
    // and what this case pins is the deref's type (a first-order slot read, not a value deref).
    if (got != 0x34) {
        std.debug.print("FAIL const-deref-binding: got {d} want {d}\n", .{ got, 0x34 });
        return error.SnapshotViolation;
    }
    std.debug.print("ok: {d}\n", .{got});
}
