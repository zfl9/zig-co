// A parameter read in a loop that leaves on its first iteration: there is no back edge, so the
// reader executes once per drive and carries its own load.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker(k: u32) u32 {
    var acc: u32 = 0;
    while (true) {
        acc +%= k;
        break;
    }
    _ = @yield();
    return acc;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, worker, .{7});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 7) return error.ValueMismatch;
}
