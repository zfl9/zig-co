// Error-union value parameter plus a catch unwrap binding across a suspend.
// Mechanism: the catch block result enters a snapshot slot through zBlockSnapTy (inferring the type
// back from the block's break)
// -- the value is frozen at catch execution time and the replay segment reads it from the slot
// (snapshot semantics).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// An E1!u32 error-union value as a parameter, unwrapped across a suspend.
// Expect: 6 (5+1).
const E1 = error{A};
zfn job(e: E1!u32) u32 {
    const v = e catch 0;
    @yield();
    return v + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{@as(E1!u32, 5)});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 6) {
        std.debug.print("FAIL error-union-param-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok error-union-param-cross: {d}\n", .{got});
}
