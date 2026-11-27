// Real scenario: request retry -- the first zcall request fails (the callee returns an error),
// catch falls back
// to 0 and it retries a second time (a new callee instance succeeds). Simulates a network request
// retry; the global g_req counter increments
// across call instances (each zcall is a new callee instance).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_req: u32 = 0;
var g_retry: u32 = 0;

zfn req(id: u32) anyerror!u32 {
    g_req += 1;
    _ = @yield();
    if (g_req == 1) return error.NetFail; // the first call must fail
    return id;
}

zfn client(id: u32) u32 {
    var r: u32 = zcall req(id) catch 0;
    if (r == 0) {
        g_retry += 1;
        r = zcall req(id) catch 0;
    }
    return r;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, client, .{42});
    defer task.free(alloc);
    var n: u32 = 0;
    while (task.state == .yielded) {
        n += 1;
        if (n > 8) return error.TooManyResumes;
        @resume(task, .{});
    }
    if (task.state.done != 42) return error.Want42;
    if (g_req != 2) return error.ReqsWant2;
    if (g_retry != 1) return error.RetriesWant1;
}
