// Boundary survey bnd-errdefer-fired: an errdefer actually fired by the error path, coexisting with
// zcall (no suspend in the body).
// Conclusion (2026-09-05): clean REJECT (if-cond lands in the deny-list, whole-function TODO);
// turned green (2026-09-09): fail=false -> 1 (g==1), fail=true -> error.Boom plus g==5002.
// Expectation corrected 5001 -> 5002: t2 is a new task, so its leaf(1) re-runs g:1->2 and the
// errdefer adds another +5000;
// 5001 would require t2's leaf not to run, contradicting the task model (the "pending run
// verification" was never checked; the run shows t2done g=5002).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
zfn comp(fail: bool) anyerror!u32 {
    errdefer g += 5000;
    zcall leaf(1);
    if (fail) return error.Boom;
    return g;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t1 = try @spawn(alloc, comp, .{false});
    defer settle_and_free(t1, alloc);
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t1, .{});
    switch (t1.state) {
        .done => |v| {
            const x = v catch 999;
            if (x != 1) return error.BadRes;
            if (g != 1) return error.ValueMismatch;
        },
        else => return error.NotDone1,
    }
    const t2 = try @spawn(alloc, comp, .{true});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t2, .{});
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
