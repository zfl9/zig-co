// A `try` used as an argument of an ordinary call inside a zfn: the try instruction's result is
// replaced by the payload stand-in, and the rewrite has to reach both argument words of the call.
// The raw-payload audit in `LoweredTry.lower` refuses a call argument that still names the try, so
// a passing run pins the rewrite as well as the values. First and second argument positions are
// covered; the error arm must skip the call entirely.
// Expect: RUN=0, success task done == 112, error task done == error.Zero.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = error{Zero}!u32;
    pub const ResumeArg = void;
};

fn fallible(v: u32) error{Zero}!u32 {
    if (v == 0) return error.Zero;
    return v * 2;
}

fn combine(first: u32, second: u32) u32 {
    return first * 10 + second;
}

zfn worker(v: u32) error{Zero}!u32 {
    @yield();
    return combine(try fallible(v), try fallible(v + 1));
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const success_task = try @spawn(alloc, worker, .{@as(u32, 5)});
    defer success_task.free(alloc);
    while (success_task.state == .yielded) @resume(success_task, {});
    if ((try success_task.state.done) != 112) return error.Want112;

    const error_task = try @spawn(alloc, worker, .{@as(u32, 0)});
    defer error_task.free(alloc);
    while (error_task.state == .yielded) @resume(error_task, {});
    if (error_task.state.done) |_| return error.WantZeroError else |err| {
        if (err != error.Zero) return error.WantZeroError;
    }
}
