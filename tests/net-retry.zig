// Real scenario: request retry -- the first z_call request fails (the child returns an error),
// catch falls back
// to 0 and it retries a second time (a new child instance succeeds). Simulates a network request
// retry; the global g_req counter increments
// across call instances (each z_call is a new child).
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

var g_req: u32 = 0;
var g_retry: u32 = 0;

z_fn req(id: u32) anyerror!u32 {
    g_req += 1;
    _ = @yield();
    if (g_req == 1) return error.NetFail; // the first call must fail
    return id;
}

z_fn client(id: u32) u32 {
    var r: u32 = z_call req(id) catch 0;
    if (r == 0) {
        g_retry += 1;
        r = z_call req(id) catch 0;
    }
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, client, .{42});
    var n: u32 = 0;
    while (rt.state == .yielded) {
        n += 1;
        if (n > 8) return error.TooManyResumes;
        @resume(rt, .{});
    }
    if (rt.state.done != 42) return error.Want42;
    if (g_req != 2) return error.ReqsWant2;
    if (g_retry != 1) return error.RetriesWant1;
}