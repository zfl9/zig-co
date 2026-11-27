// Combined: multiple tasks plus error unions (parallel tasks, one failing and one succeeding)
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = void;
};

zfn good(n: u32) anyerror!u32 {
    @yield();
    return n * 10;
}

zfn bad(n: u32) anyerror!u32 {
    @yield();
    if (n == 0) return error.Boom;
    return n;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t1 = try @spawn(alloc, good, .{3});
    defer t1.free(alloc);
    const t2 = try @spawn(alloc, bad, .{0});
    defer t2.free(alloc);
    var done: u32 = 0;
    var done1 = false;
    var done2 = false;
    var guard: u32 = 0;
    while (done < 2) {
        guard += 1;
        if (guard > 20) return error.LoopGuard;
        if (!done1) {
            if (t1.state == .yielded) @resume(t1, {});
            if (t1.state == .done) {
                done1 = true;
                done += 1;
            }
        }
        if (!done2) {
            if (t2.state == .yielded) @resume(t2, {});
            if (t2.state == .done) {
                done2 = true;
                done += 1;
            }
        }
    }
    if (t1.state.done) |v| {
        if (v != 30) return error.GoodWant30;
    } else |_| {
        return error.GoodUnexpectedError;
    }
    if (t2.state.done) |_| {
        return error.BadExpectedError;
    } else |e| {
        if (e != error.Boom) return error.BadWrongError;
    }
}
