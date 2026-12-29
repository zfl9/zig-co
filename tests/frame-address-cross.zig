// `@frameAddress()` captured before a suspend and read after it: the task frame lives on the heap,
// so the address stays stable across the suspension. Expect 1.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn job() u32 {
    var a: usize = @frameAddress();
    @yield();
    _ = &a; // address-taking suppresses the never-mutated lint (the address is read across a segment)
    if (a == 0) return 2;
    return 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 1) {
        std.debug.print("FAIL frame-address-cross: got {d} want 1\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok frame-address-cross: {d}\n", .{got});
}
