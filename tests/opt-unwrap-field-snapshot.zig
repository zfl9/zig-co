const std = @import("std");
// V71 graduated: optional struct unwrap field read (opt.?.x) snapshot across a suspend plus a
// user write opt.?.x=9 before the suspend -- snapshot semantics: v = 5 from definition time.
// History: V69 silently produced
// the wrong value 9009; V70 rejected it; V71 passed optional_payload_safe through and promotion took effect.

// V70 closeout graduated: optional struct unwrap field read (opt.?.x) snapshot across a suspend plus
// a user write opt.?.x=9 before the suspend -- graceful compile-time reject (snapshot violation).
// V69 silently produced 9009; V70 the dep guard took the Full form (drilling the optional_payload chain root
// down to the frame-slot opt) plus user-write reverse tagging, precisely rejecting the write-crossing window.
const Pair = struct { x: u32, y: u32 };

z_fn job() u32 {
    var opt: ?Pair = Pair{ .x = 5, .y = 3 };
    const v = opt.?.x;
    opt.?.x = 9;
    @yield();
    return v * 1000 + opt.?.x;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const expected: u32 = 5009;
    if (rt.result != expected) {
        std.debug.print("FAIL opt-unwrap-field-snapshot: got {d} want 5009\n", .{rt.result});
        return error.SnapshotViolation;
    }
    std.debug.print("ok opt-unwrap-field-snapshot: {d}\n", .{rt.result});
}
