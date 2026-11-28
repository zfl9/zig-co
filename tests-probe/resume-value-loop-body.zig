// A yield inside a loop, read once per iteration straight after its continuation: the resume value is
// direct (a payload load per read, once per iteration). The loop's own `var`s are a different gear --
// they are `alloc`s whose first access stands on the far side of the yield, so they are promoted to
// the frame (`alloc-placement`, reason `crosses_suspend`), and none of them is a `register_value` spill.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker() u32 {
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        const v: u32 = @yield();
        total += v;
    }
    return total;
}

pub fn main() !void {
    const t = try @spawn(std.heap.page_allocator, worker, .{});
    defer t.free(std.heap.page_allocator);
    var want: u32 = 0;
    var i: u32 = 1;
    while (i <= 3) : (i += 1) {
        if (t.state != .yielded) return error.NotYielded;
        @resume(t, i);
        want += i;
    }
    if (t.state.done != want) return error.ValueMismatch;
}
