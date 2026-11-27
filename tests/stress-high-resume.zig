const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Stress: high-frequency suspends -- 300 @yields inside a loop, with each resume walking the label chain.
// Expect result = sum(0..299) = 44850.
zfn counter(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        _ = @yield();
        acc += i;
    }
    return acc;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, counter, .{300});
    defer r.free(alloc);
    var n: usize = 0;
    while (r.state == .yielded) {
        @resume(r, .{});
        n += 1;
        if (n > 1000) return error.TooManyResumes;
    }
    if (r.state.done != 44850) return error.ValueMismatch;
    std.debug.print("t:ok\n", .{});
}
