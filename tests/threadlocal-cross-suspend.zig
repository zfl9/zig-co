const std = @import("std");
const Heap = @import("lib/Heap.zig");
// a threadlocal var across a suspend -- write the TLS variable, suspend, rewrite, read back.
// The live access after the suspension derives its own address in the resuming drive; saved pointers
// from before a suspension are ordinary frozen spill values (z-spec.md §6.9).
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
threadlocal var tls_counter: u32 = 0;
zfn job() u32 {
    tls_counter = 7;
    @yield();
    tls_counter += 1;
    return tls_counter;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, job, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 8) {
        std.debug.print("FAIL threadlocal-cross: {d}\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok threadlocal-cross: {d}\n", .{task.state.done});
}
