const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// for + break/continue with a suspend -- loop control flow across segments
zfn worker(n: u32) u32 {
    var sum: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        _ = @yield();
        if (i == 2) continue;
        if (i == 5) break;
        sum += i;
    }
    return sum;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const r = try @spawn(a, worker, .{@as(u32, 10)});
    defer r.free(a);
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 8) return error.Want8;
}
