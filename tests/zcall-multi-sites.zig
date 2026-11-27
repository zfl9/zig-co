const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Multiple zcall points: two different callees (child slots c0/c1)
zfn leaf_a(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
zfn leaf_b(v: u32) u32 {
    _ = @yield();
    _ = @yield();
    return v * 2;
}
zfn caller() u32 {
    var a: u32 = zcall leaf_a(10); // crossing later suspends: the result binding must be a frame slot (var)
    _ = &a; // keep var (persist across the suspend); this does not trigger the never-mutated check
    const b = zcall leaf_b(20);
    return a + b;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, caller, .{});
    defer task.free(alloc);
    var n: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        n += 1;
    }
    if (task.state.done != 51) return error.ValueMismatch;
}
