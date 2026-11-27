const std = @import("std");
const Heap = @import("lib/Heap.zig");
// Named struct field snapshot read across a suspend:
//   const v = s.x; s.x = 9; @yield(); return v*1000+s.x
// v must be the snapshot value from definition time (5), even if s.x is user-written to 9 before the yield.
// Expect 5009 (snapshot semantics).
//
// History: only elem_val_node/load were covered at first -> field_val slipped through (a silent wrong value 9009).
// The inst_map start offset misalignment in zReloadZCallResults was fixed and the spill took effect.
zfn job() u32 {
    var s = Pair{ .x = 5, .y = 3 };
    const v = s.x;
    s.x = 9;
    _ = @yield();
    const result = v * 1000 + s.x;
    if (result != 5009) @panic("snapshot violation");
    return result;
}

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const Pair = struct { x: u32, y: u32 };

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    std.debug.print("ok: {d}\n", .{task.state.done});
}
