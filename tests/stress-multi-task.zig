const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Stress: 5 tasks driven interleaved with different suspend counts; the value assertions do not interfere.
// Expect: a=10 b=20 c=30 d=40 e=50, with interleaved signal sequences.
z_fn ta() u32 {
    _ = @yield();
    _ = @yield();
    return 10;
}
z_fn tb() u32 {
    _ = @yield();
    _ = @yield();
    _ = @yield();
    return 20;
}
z_fn tc() u32 {
    _ = @yield();
    return 30;
}
z_fn td() u32 {
    _ = @yield();
    _ = @yield();
    _ = @yield();
    _ = @yield();
    return 40;
}
z_fn te() u32 {
    _ = @yield();
    _ = @yield();
    return 50;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const ra = try @spawn(alloc, ta, .{});
    const rb = try @spawn(alloc, tb, .{});
    const rc = try @spawn(alloc, tc, .{});
    const rd = try @spawn(alloc, td, .{});
    const re = try @spawn(alloc, te, .{});
    // NOTE: interleaved driving via done-flags (resume signals are gone); the completion
    // order is recorded on done-transitions, reproducing the original per-drive trace.
    var done: [5]bool = .{false} ** 5;
    var out: [64]u8 = undefined;
    var n: usize = 0;
    while (!done[0] or !done[1] or !done[2] or !done[3] or !done[4]) {
        if (!done[0]) {
            if (ra.state == .yielded) @resume(ra, .{});
            if (ra.state == .done) {
                out[n] = 'b';
                done[0] = true;
            } else {
                out[n] = 'a';
            }
            n += 1;
        }
        if (!done[1]) {
            if (rb.state == .yielded) @resume(rb, .{});
            if (rb.state == .done) {
                out[n] = 'c';
                done[1] = true;
            } else {
                out[n] = 'b';
            }
            n += 1;
        }
        if (!done[2]) {
            if (rc.state == .yielded) @resume(rc, .{});
            if (rc.state == .done) {
                out[n] = 'd';
                done[2] = true;
            } else {
                out[n] = 'c';
            }
            n += 1;
        }
        if (!done[3]) {
            if (rd.state == .yielded) @resume(rd, .{});
            if (rd.state == .done) {
                out[n] = 'e';
                done[3] = true;
            } else {
                out[n] = 'd';
            }
            n += 1;
        }
        if (!done[4]) {
            if (re.state == .yielded) @resume(re, .{});
            if (re.state == .done) {
                out[n] = 'f';
                done[4] = true;
            } else {
                out[n] = 'e';
            }
            n += 1;
        }
    }
    if (ra.state.done != 10) return error.RaMismatch;
    if (rb.state.done != 20) return error.RbMismatch;
    if (rc.state.done != 30) return error.RcMismatch;
    if (rd.state.done != 40) return error.RdMismatch;
    if (re.state.done != 50) return error.ReMismatch;
    std.debug.print("t:{s}\n", .{out[0..n]});
}
