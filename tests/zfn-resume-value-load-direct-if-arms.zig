// The two readers of one directly placed resume value sit in the two arms of an `if`: the arms are
// separate bodies, so each keeps its own load and `resume-value-load` reports readers=2 loads=2. A shared
// anchor would have to stand at or before the branch, the trade `closed-issues.md` records as not
// taken.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker(flag: u32) u32 {
    const v: u32 = @yield();
    var acc: u32 = 0;
    if (flag == 0) {
        acc = v + 1;
    } else {
        acc = v * 2;
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var flag: u32 = 0;
    while (flag <= 1) : (flag += 1) {
        const t = try @spawn(alloc, worker, .{flag});
        defer t.free(alloc);
        if (t.state != .yielded) return error.NotYielded;
        @resume(t, 20);
        // flag = 0 -> 21, flag = 1 -> 40.
        const want: u32 = if (flag == 0) 21 else 40;
        if (t.state.done != want) return error.ValueMismatch;
    }
}
