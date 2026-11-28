// One reader of a call result inside an `if` arm: the load goes at that reader, not at the segment's
// entry. The entry anchor would run the load on every way into the segment -- including the path that
// does not read the value -- and would carry it across the branch; with one reader there is nothing
// to share, so the reader itself is the latest legal anchor.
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
    var acc: u32 = 3;
    if (flag != 0) {
        acc += r;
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
        // r = 7: flag = 0 -> 3, flag = 1 -> 10.
        const want: u32 = if (flag == 0) 3 else 10;
        if (t.state.done != want) return error.ValueMismatch;
    }
}
