const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// V71 graduated: @as implicit intcast snapshot across a suspend (const v = @as(u32, small)),
// where small is rewritten before the suspend -- snapshot semantics: v must be the 5 from
// definition time (not crossed by 9).
// History: V69 silently produced 9009; V70 the dep guard rejected it (a safety net); V71 the recognizer arm
// was extended (as_node dest_type dual-path resolution plus an alloc_tys interned registration fix)
// and the spill took effect: the value enters a tail spill slot and boundary reloads take over.

// V70 closeout graduated: @as implicit intcast snapshot across a suspend (const v = @as(u32, small)),
// where small is rewritten before the suspend -- graceful compile-time reject (snapshot violation).
// V69 silently produced 9009; V70 the dep guard took the Full form (drilling to the root of the
// intcast value-transform chain)
// plus user-write reverse tagging, precisely rejecting the small=9 crossing window.
zfn job() u32 {
    var small: u8 = 5;
    const v = @as(u32, small);
    small = 9;
    _ = @yield();
    return @as(u32, v) * 1000 + @as(u32, small);
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const expected: u32 = 5009;
    if (task.state.done != expected) {
        std.debug.print("FAIL as-intcast-snapshot: got {d} want 5009\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok as-intcast-snapshot: {d}\n", .{task.state.done});
}
