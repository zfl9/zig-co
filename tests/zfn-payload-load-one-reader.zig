// One reader of a directly placed resume value inside an `if` arm: the payload load goes at that
// reader, so it runs only when the value is read. An entry anchor would pay the load on the path
// that never reads it, which is the same trade the call-result half refuses for one reader.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker(flag: u32) u32 {
    const v: u32 = @yield();
    var acc: u32 = 3;
    if (flag != 0) {
        acc += v;
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var flag: u32 = 0;
    while (flag <= 1) : (flag += 1) {
        const t = try @spawn(alloc, worker, .{flag});
        defer t.free(alloc);
        if (t.state != .yielded) return error.NotYielded;
        @resume(t, 7);
        // v = 7: flag = 0 -> 3, flag = 1 -> 10.
        const want: u32 = if (flag == 0) 3 else 10;
        if (t.state.done != want) return error.ValueMismatch;
    }
}
