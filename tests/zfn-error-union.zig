// A zfn error-union return value across a suspend (a common async IO scenario)
//   - returns anyerror!u32 (an explicit error set; frame synthesis at declaration time needs a
//   layoutable type)
//   - the success path returns id*2; the error path returns error.TooBig
//   - after @resume completes, main unwraps rt.result (the error union) with if/else
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};

zfn half(id: u32) anyerror!u32 {
    _ = @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, half, .{4});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done) |v| {
        if (v != 8) return error.ValueMismatch;
    } else |_| {
        return error.UnexpectedError;
    }
}
