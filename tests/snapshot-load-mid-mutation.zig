const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// History BUG (found by the V66.5 snapshot guard, graduated by the V67 spill implementation): a
// cross-suspend const
// snapshot was polluted by boundary replay and produced a silent wrong value.
//
// Original defect: `const v = arr[0]` is used after a user store (arr[0]=9) and before @yield;
// semantically v should be the snapshot 5 from definition time, but it measured 9 (the fresh replay
// value), turning 5009 into 9009.
//
// The V66.5 guard: at compile time it rejects a snapshot read whose definition->boundary window is
// crossed by a non-downstream user write.
// The V67 spill implementation: at declaration time it recognizes a const snapshot read (a
// validate_const target with a container
// pointing straight at an in-frame local) and allocates a tail spill slot; the value at
// definition time enters the slot, boundary reloads take over the inst_map,
// the slot, so it compiles and runs to 5009.
// The guard degrades to a safety net for complex (non-straight-chain) shapes.
// This case graduated from tests-reject back into tests/.

zfn worker() u32 {
    var arr: [2]u32 = .{ 5, 6 };
    _ = &arr;
    const v = arr[0]; // snapshot at definition time: 5
    arr[0] = 9; // user write (between the definition and the suspend point)
    _ = @yield();
    return v * 1000 + arr[0]; // expect 5009
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), worker, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got = task.state.done;
    if (got != 5009) {
        std.debug.print("FAIL: want 5009, got {d}\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok: {d}\n", .{got});
}
