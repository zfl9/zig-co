// Half-built-NAV symtab crash recurrence: generic method calls across segments.
// `std.crypto.random.int(u32)` (a generic method with a comptime type parameter) --
// a const binding inside a zfn across a suspend -> the collection and type inference lack the
// generic field_call shape
// -> the guard rejects -> body analysis fails -> a half-built NAV -> symtab assert crash.
// Same family: arena-alloc (allocator().alloc, generic), split-iterator
// (splitScalar, a generic iterator, plus it.next()).
// Types now always come from the probe table.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// std.crypto.random.int, a generic method,
// across a suspend (a random value -- range assertion). Expect: 0..999.

zfn job() u32 {
    var r: u32 = std.crypto.random.int(u32);
    _ = &r;
    _ = @yield();
    return r % 1000;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got >= 1000) {
        std.debug.print("FAIL crypto-random-cross: got {d} want <1000\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok crypto-random-cross: {d}\n", .{got});
}
