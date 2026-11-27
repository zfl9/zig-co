const std = @import("std");
const Heap = @import("lib/Heap.zig");
// V71 graduated: optional struct unwrap field read (opt.?.x) snapshot across a suspend plus a
// user write opt.?.x=9 before the suspend -- snapshot semantics: v = 5 from definition time.
// History: V69 silently produced
// the wrong value 9009; V70 rejected it; V71 passed optional_payload_safe through and the spill took effect.

// V70 closeout graduated: optional struct unwrap field read (opt.?.x) snapshot across a suspend plus
// a user write opt.?.x=9 before the suspend -- graceful compile-time reject (snapshot violation).
// V69 silently produced 9009; V70 the dep guard took the Full form (drilling the optional_payload chain root
// down to the frame-slot opt) plus user-write reverse tagging, precisely rejecting the write-crossing window.
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const Pair = struct { x: u32, y: u32 };

zfn job() u32 {
    var opt: ?Pair = Pair{ .x = 5, .y = 3 };
    const v = opt.?.x;
    opt.?.x = 9;
    _ = @yield();
    return v * 1000 + opt.?.x;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const expected: u32 = 5009;
    if (task.state.done != expected) {
        std.debug.print("FAIL opt-unwrap-field-snapshot: got {d} want 5009\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok opt-unwrap-field-snapshot: {d}\n", .{task.state.done});
}
