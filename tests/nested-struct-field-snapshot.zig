const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// V71 graduated: a multi-level field_val chain (s.inner.x) snapshot read across a suspend plus a
// user write s.inner.x=9 between definition and suspend -- snapshot semantics: v = 5 from
// definition time. V69 rejected it conservatively
// ("promoting a nested struct is not supported yet"); the V71 recognizer arm recursively resolves
// the field type level by level
// (Outer.inner -> Inner.x) and the snapshot entered its slot.

// V69 probe graduated: a multi-level field_val chain (s.inner.x) snapshot read across a suspend
// with a user write between
// definition and suspend -- expects a graceful compile-time reject (snapshot violation).
// The spill path does not support an unpromoted named nested struct yet (the field chain is not
// fully resolved at declaration time),
// so a conservative reject is the correct end state (never a silent wrong value such as 9009/5009).
const Inner = struct { x: u32, y: u32 };
const Outer = struct { inner: Inner, tag: u32 };

zfn job() u32 {
    var s = Outer{ .inner = .{ .x = 5, .y = 3 }, .tag = 1 };
    const v = s.inner.x;
    s.inner.x = 9;
    _ = @yield();
    return v * 1000 + s.inner.x;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const expected: u32 = 5009;
    if (task.state.done != expected) {
        std.debug.print("FAIL nested-struct-field-snapshot: got {d} want 5009\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-struct-field-snapshot: {d}\n", .{task.state.done});
}
