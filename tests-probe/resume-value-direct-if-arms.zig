// The unordered case: two readers in the two arms of one `if`, which no shared reader anchor can
// serve. The segment entry can -- it is the `if` container's own instruction, and both arms are
// laid down after it with no suspension between -- so one payload load serves both readers
// (`payload-load ... uses=2 loads=1 anchor_kind=segment_entry`).
const std = @import("std");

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
    const alloc = std.heap.page_allocator;
    var want: u32 = 0;
    var flag: u32 = 0;
    while (flag <= 1) : (flag += 1) {
        const t = try @spawn(alloc, worker, .{flag});
        defer t.free(alloc);
        if (t.state != .yielded) return error.NotYielded;
        @resume(t, 20);
        want = if (flag == 0) 21 else 40;
        if (t.state.done != want) return error.ValueMismatch;
    }
}
