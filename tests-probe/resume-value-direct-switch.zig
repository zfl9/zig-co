// The resume value is read by the `switch` operand in the segment that resumes past the yield, so it
// takes the direct gear: no frame slot, no save, and each read becomes a load from the driver's
// `.resuming` payload. Its reads are grouped like a slot's and reported through `resume-value-load`;
// `register-value-load` is absent because no frame slot is involved.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker() u32 {
    switch (@yield()) {
        1 => return 11,
        2 => return 22,
        else => return 33,
    }
}

pub fn main() !void {
    const t = try @spawn(std.heap.page_allocator, worker, .{});
    defer t.free(std.heap.page_allocator);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 2);
    if (t.state.done != 22) return error.ValueMismatch;
}
