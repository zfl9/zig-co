const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Stress: 5 tasks driven interleaved with different suspend counts; the value assertions do not interfere.
// Expect: a=10 b=20 c=30 d=40 e=50, with interleaved signal sequences.
zfn ta() u32 {
    @yield();
    @yield();
    return 10;
}
zfn tb() u32 {
    @yield();
    @yield();
    @yield();
    return 20;
}
zfn tc() u32 {
    @yield();
    return 30;
}
zfn td() u32 {
    @yield();
    @yield();
    @yield();
    @yield();
    return 40;
}
zfn te() u32 {
    @yield();
    @yield();
    return 50;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t_a = try @spawn(alloc, ta, .{});
    defer t_a.free(alloc);
    const t_b = try @spawn(alloc, tb, .{});
    defer t_b.free(alloc);
    const t_c = try @spawn(alloc, tc, .{});
    defer t_c.free(alloc);
    const rd = try @spawn(alloc, td, .{});
    defer rd.free(alloc);
    const re = try @spawn(alloc, te, .{});
    defer re.free(alloc);
    // NOTE: interleaved driving via done-flags (resume signals are gone); the completion
    // order is recorded on done-transitions, reproducing the original per-drive trace.
    var done: [5]bool = .{false} ** 5;
    var out: [64]u8 = undefined;
    var n: usize = 0;
    while (!done[0] or !done[1] or !done[2] or !done[3] or !done[4]) {
        if (!done[0]) {
            if (t_a.state == .yielded) @resume(t_a, {});
            if (t_a.state == .done) {
                out[n] = 'b';
                done[0] = true;
            } else {
                out[n] = 'a';
            }
            n += 1;
        }
        if (!done[1]) {
            if (t_b.state == .yielded) @resume(t_b, {});
            if (t_b.state == .done) {
                out[n] = 'c';
                done[1] = true;
            } else {
                out[n] = 'b';
            }
            n += 1;
        }
        if (!done[2]) {
            if (t_c.state == .yielded) @resume(t_c, {});
            if (t_c.state == .done) {
                out[n] = 'd';
                done[2] = true;
            } else {
                out[n] = 'c';
            }
            n += 1;
        }
        if (!done[3]) {
            if (rd.state == .yielded) @resume(rd, {});
            if (rd.state == .done) {
                out[n] = 'e';
                done[3] = true;
            } else {
                out[n] = 'd';
            }
            n += 1;
        }
        if (!done[4]) {
            if (re.state == .yielded) @resume(re, {});
            if (re.state == .done) {
                out[n] = 'f';
                done[4] = true;
            } else {
                out[n] = 'e';
            }
            n += 1;
        }
    }
    if (t_a.state.done != 10) return error.RaMismatch;
    if (t_b.state.done != 20) return error.RbMismatch;
    if (t_c.state.done != 30) return error.RcMismatch;
    if (rd.state.done != 40) return error.RdMismatch;
    if (re.state.done != 50) return error.ReMismatch;
    std.debug.print("t:{s}\n", .{out[0..n]});
}
