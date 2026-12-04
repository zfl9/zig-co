// One reader of a stack-gear call result, inside an `if` arm: a single reader is its own anchor, so
// the load stays inside the arm and runs only where the value is read (`def_reader readers=1
// loads=1`), not at the segment entry before the branch.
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
    var acc: u32 = 3;
    if (flag != 0) {
        acc += r;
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
        // r = 7: flag 0 -> 3, flag 1 -> 10.
        const want: u32 = if (flag == 0) 3 else 10;
        if (t.state.done != want) return error.ValueMismatch;
    }
}
