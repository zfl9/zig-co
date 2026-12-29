// An errdefer fired by an error return coexisting with zcall: fail = false returns 1 with g == 1;
// fail = true returns error.Boom with g == 5002 (t1's leaf sets g to 1, t2's leaf sets it to 2, then
// the errdefer adds 5000).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn leaf(v: u32) void {
    g += v;
    @yield();
}
zfn compositor(fail: bool) anyerror!u32 {
    errdefer g += 5000;
    zcall leaf(1);
    if (fail) return error.Boom;
    return g;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t1 = try @spawn(alloc, compositor, .{false});
    defer settle_and_free(t1, alloc);
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t1, {});
    switch (t1.state) {
        .done => |v| {
            const x = v catch 999;
            if (x != 1) return error.BadRes;
            if (g != 1) return error.ValueMismatch;
        },
        else => return error.NotDone1,
    }
    const t2 = try @spawn(alloc, compositor, .{true});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t2, {});
    switch (t2.state) {
        .done => |v| {
            if (v) |_| return error.ShouldBeErr else |e| {
                if (e != error.Boom) return error.BadErr;
            }
            if (g != 5002) return error.ValueMismatch;
        },
        else => return error.NotDone2,
    }
}
