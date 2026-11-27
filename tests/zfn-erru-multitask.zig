// Combined: multiple tasks plus error unions (parallel tasks, one failing and one succeeding)
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};

zfn good(n: u32) anyerror!u32 {
    _ = @yield();
    return n * 10;
}

zfn bad(n: u32) anyerror!u32 {
    _ = @yield();
    if (n == 0) return error.Boom;
    return n;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const rt1 = try @spawn(alloc, good, .{3});
    defer rt1.free(alloc);
    const rt2 = try @spawn(alloc, bad, .{0});
    defer rt2.free(alloc);
    var done: u32 = 0;
    var done1 = false;
    var done2 = false;
    var guard: u32 = 0;
    while (done < 2) {
        guard += 1;
        if (guard > 20) return error.LoopGuard;
        if (!done1) {
            if (rt1.state == .yielded) @resume(rt1, .{});
            if (rt1.state == .done) {
                done1 = true;
                done += 1;
            }
        }
        if (!done2) {
            if (rt2.state == .yielded) @resume(rt2, .{});
            if (rt2.state == .done) {
                done2 = true;
                done += 1;
            }
        }
    }
    if (rt1.state.done) |v| {
        if (v != 30) return error.GoodWant30;
    } else |_| {
        return error.GoodUnexpectedError;
    }
    if (rt2.state.done) |_| {
        return error.BadExpectedError;
    } else |e| {
        if (e != error.Boom) return error.BadWrongError;
    }
}
