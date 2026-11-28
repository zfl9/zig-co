// An `if` operand reads the value in its own continuation segment, and the arm still reaches it
// behind a second suspension: the gear is per yield, so one far reader is enough for the frame, and
// both the operand and the arm read the slot. The two readers then cannot share a load either -- the
// operand's load stands in the first drive, the arm's in the second -- so the counts are 2 and 2.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker() u32 {
    const v: u32 = @yield();
    var acc: u32 = 0;
    if (v > 0) {
        _ = @yield();
        acc = v;
    }
    return acc;
}

pub fn main() !void {
    const t = try @spawn(std.heap.page_allocator, worker, .{});
    defer t.free(std.heap.page_allocator);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 7);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 0);
    if (t.state.done != 7) return error.ValueMismatch;
}
