// A z_fn error-union return value across a suspend (a common async IO scenario)
//   - returns anyerror!u32 (an explicit error set; frame synthesis at declaration time needs a
//   layoutable type)
//   - the success path returns id*2; the error path returns error.TooBig
//   - after @resume completes, main unwraps rt.result (the error union) with if/else
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = anyerror!u32;
    pub const ResumeArg = struct {};
};

z_fn half(id: u32) anyerror!u32 {
    _ = @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, half, .{4});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done) |v| {
        if (v != 8) return error.ValueMismatch;
    } else |_| {
        return error.UnexpectedError;
    }
}