const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// enum value parameter plus a switch constant mapping across a suspend.
// Expect: 42 (fast -> 2*21).
const Mode = enum { fast, slow };
zfn job(m: Mode) u32 {
    const k: u32 = switch (m) {
        .fast => 2,
        .slow => 21,
    };
    @yield();
    return k * 21;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{Mode.fast});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL enum-param-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok enum-param-cross: {d}\n", .{got});
}
