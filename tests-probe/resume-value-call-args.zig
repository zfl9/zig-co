// Argument evaluation order does not decide the gear; the record that reads the value does. Both
// arguments of this ordinary call are operands of the one `call` record, and that record runs after
// the second yield resumes -- so the first value's only reader stands behind a suspension (frame,
// one save, one `resume-value-load` at its continuation) while the second is still in its own segment
// (direct). A one-argument call reads its value in that value's continuation segment and stays
// direct; the shape with two yields is what separates the two.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

fn add(a: u32, b: u32) u32 {
    return a + b;
}

zfn worker() u32 {
    return add(@yield(), @yield());
}

pub fn main() !void {
    const t = try @spawn(std.heap.page_allocator, worker, .{});
    defer t.free(std.heap.page_allocator);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 40);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 2);
    if (t.state.done != 42) return error.ValueMismatch;
}
