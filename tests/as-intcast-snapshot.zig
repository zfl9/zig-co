const std = @import("std");
// V71 graduated: @as implicit intcast snapshot across a suspend (const v = @as(u32, small)),
// where small is rewritten before the suspend -- snapshot semantics: v must be the 5 from
// definition time (not crossed by 9).
// History: V69 silently produced 9009; V70 the dep guard rejected it (a safety net); V71 the recognizer arm
// was extended (as_node dest_type dual-path resolution plus an alloc_tys interned registration fix)
// and promotion took effect: the value enters a tail promotion slot and boundary reloads take over.

// V70 closeout graduated: @as implicit intcast snapshot across a suspend (const v = @as(u32, small)),
// where small is rewritten before the suspend -- graceful compile-time reject (snapshot violation).
// V69 silently produced 9009; V70 the dep guard took the Full form (drilling to the root of the
// intcast value-transform chain)
// plus user-write reverse tagging, precisely rejecting the small=9 crossing window.
z_fn job() u32 {
    var small: u8 = 5;
    const v = @as(u32, small);
    small = 9;
    @yield();
    return @as(u32, v) * 1000 + @as(u32, small);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const expected: u32 = 5009;
    if (rt.result != expected) {
        std.debug.print("FAIL as-intcast-snapshot: got {d} want 5009\n", .{rt.result});
        return error.SnapshotViolation;
    }
    std.debug.print("ok as-intcast-snapshot: {d}\n", .{rt.result});
}
