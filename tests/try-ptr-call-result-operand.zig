// A pointer try whose operand is derived from a call result: `e` is a local holding the zcall's error
// union, so `&(try e)` makes TryPtr.ptr the address of a frame slot the pass wrote, and the
// payload pointer then crosses a later call site. The sibling try-ptr-cross-yield.zig pins the
// parameter-operand shape; this one pins the rewritten-slot shape, where the walk has to
// follow the call result into the slot the try reads.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};

const E = error{Oops};

zfn maybe(n: u32) E!u32 {
    _ = @yield();
    if (n == 0) return error.Oops;
    return n + 1;
}

zfn sink() void {
    _ = @yield();
}

zfn worker(n: u32) anyerror!u32 {
    const e = zcall maybe(n); // call result: an error union in a frame slot
    const p: *const u32 = &(try e); // try_ptr: TryPtr.ptr = &e
    _ = zcall sink(); // the payload pointer crosses a call site
    return p.*;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{41});
    defer task.free(alloc);
    var resumes: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        resumes += 1;
        if (resumes > 8) return error.TooManyResumes;
    }
    std.debug.print("value={d}\n", .{try task.state.done});
    if ((try task.state.done) != 42) return error.ValueMismatch;
}
