// A framed call result read in the two arms of an `if`: the reads are in different bodies, so the
// slot half's grouping opens one group per arm and pays two loads -- the shape a segment entry could
// serve with one, and the reason the `if` arms of a framed value stay a gap.
const std = @import("std");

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
    const s = zcall child();
    var acc: u32 = 0;
    if (flag == 0) {
        acc = r + s;
    } else {
        acc = r * s;
    }
    return acc;
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    var flag: u32 = 0;
    while (flag <= 1) : (flag += 1) {
        const t = try @spawn(alloc, worker, .{flag});
        defer t.free(alloc);
        if (t.state != .yielded) return error.NotYielded;
        @resume(t, {});
        if (t.state != .yielded) return error.NotYielded;
        @resume(t, {});
        // r = 7, s = 7: flag 0 -> 14, flag 1 -> 49.
        const want: u32 = if (flag == 0) 14 else 49;
        if (t.state.done != want) return error.ValueMismatch;
    }
}
