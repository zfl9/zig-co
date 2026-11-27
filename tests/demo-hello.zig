// hello_z: an end-to-end example of the z family primitives
//   zfn    = suspending function (lowered form, zero dynamic allocation)
//   z_yield = suspend point (first stage: only at function-body top level, not inside loops or branches)
//   zcall = nested call (the child frame sits in the parent frame's children slots; cascading
//   suspend/resume)
//   @spawn = root creation (runs to the first suspend point, returns the frame value)
//   @zResume = resume a frame (returns a u8 signal: 0 = suspended again, 1 = done)
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker(id: u32, times: u32) u32 {
    _ = @yield(); // suspend point 1 (the expression returns Event)
    _ = @yield(); // suspend point 2
    if (times == 0) return 0; // parameters are used as usual (first stage: no suspends in loops)
    return id * times;
}

zfn driver() u32 {
    const total = zcall worker(3, 4); // nesting: the child frame lives in the parent's children slots
    return total + 1;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, driver, .{}); // runs to the first suspend point (worker's z_yield #1)
    defer task.free(alloc);
    var resumes: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        resumes += 1;
    }
    if (task.state.done != 13) return error.ValueMismatch;
}
