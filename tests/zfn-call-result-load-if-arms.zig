// Two readers of one call result sit in the two arms of an `if`: the arms are separate bodies, so
// each keeps its own load. A shared anchor would have to stand at or before the branch, which buys
// one static instruction and pays a longer live range -- the trade `closed-issues.md` records as
// not taken.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn child() u32 {
    _ = @yield();
    return 7;
}

zfn worker(flag: u32) u32 {
    const r = zcall child();
    var acc: u32 = 0;
    if (flag == 0) {
        acc = r + 1;
    } else {
        acc = r * 2;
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
        @resume(t, {});
        // r = 7: flag = 0 -> 8, flag = 1 -> 14.
        const want: u32 = if (flag == 0) 8 else 14;
        if (t.state.done != want) return error.ValueMismatch;
    }
}
