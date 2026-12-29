// `@errorReturnTrace()` read before and after a suspend without error context (both null): the
// trace state is snapshotted consistently across segments. Expect 5.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn job() u32 {
    var t: ?*std.builtin.StackTrace = @errorReturnTrace();
    _ = &t; // address-taking suppresses the never-mutated lint
    const first = t == null;
    @yield();
    var t2: ?*std.builtin.StackTrace = @errorReturnTrace();
    _ = &t2;
    const second = t2 == null;
    // Cross-segment consistency: the trace state is the same before and after the suspend (each its
    // own snapshot) -> 5; drift -> 6.
    return if (first == second) 5 else 6;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 5) {
        std.debug.print("FAIL error-return-trace-cross: got {d} want 5\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok error-return-trace-cross: {d}\n", .{got});
}
