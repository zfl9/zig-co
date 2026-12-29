// catch unwrap binding of an error-union local across a suspend (the source is written again
// after the catch).
// Mechanism: block-form const snapshot spill -- the value enters its spill slot at catch execution
// time, so the user write of e=7
// does not pollute the snapshot (the root cause of the error-set-merge wrong value 58 vs 42).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Different error sets merged (an E1 value coerced to E2 for the return after crossing segments) plus catch.
// Expect: 42.
const E1 = error{A};
const E2 = error{B};
zfn job() u32 {
    var e: E1!u32 = 5;
    const v = e catch 0;
    e = 7;
    @yield();
    return v * 8 + 2;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL error-set-merge-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok error-set-merge-cross: {d}\n", .{got});
}
