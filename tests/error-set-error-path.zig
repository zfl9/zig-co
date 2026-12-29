// An explicit error-set return path: `job` declares `E2!u32` and returns `error.B` after a yield.
// `task.state.done` must present as `error{B}!u32`, so the error is observed with its declared type.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = E2!u32;
    pub const ResumeArg = void;
};
const E2 = error{B};
zfn job() E2!u32 {
    @yield();
    return error.B;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const raw = task.state.done;
    if (raw) |v| {
        std.debug.print(
            "error-set-error-path: BUG payload={d} type={s} (should take the error path)\n",
            .{ v, @typeName(E2!u32) },
        );
        return error.SnapshotViolation;
    } else |e| {
        std.debug.print("ok error-set-error-path: err={s} type={s}\n", .{ @errorName(e), @typeName(E2!u32) });
    }
}
