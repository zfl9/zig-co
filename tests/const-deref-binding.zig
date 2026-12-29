// A pointer deref bound to a const inside a zfn across a suspend (`const v = p.*` with p from
// `@ptrCast`): the chain descent tells a first-order load (slot read) apart from a second-order
// load (deref of a value) and descends one childType level. `tests/ptrcast-cross.zig` covers the
// direct-deref spelling.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn job() u32 {
    var x: u32 = 0x1234;
    const p: *u8 = @as(*u8, @ptrCast(&x));
    // A zfn body needs a z element; the z instruction also makes this a cross-suspend const binding,
    // which is the shape the case is about.
    @yield();
    const v = p.*;
    return v;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    // No yield: already done if it compiles (re-driving done is UB).
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    // p is a *u8 over a u32: the deref yields the low byte of 0x1234 (0x34 = 52) on this target,
    // and what this case pins is the deref's type (a first-order slot read, not a value deref).
    if (got != 0x34) {
        std.debug.print("FAIL const-deref-binding: got {d} want {d}\n", .{ got, 0x34 });
        return error.SnapshotViolation;
    }
    std.debug.print("ok: {d}\n", .{got});
}
