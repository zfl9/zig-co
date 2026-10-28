// [coroutine cost: chain depth] One suspension per level through a z_call chain of depth 16;
// the slope over depths is the per-level cost. Run: ./work/tools/run-coroutine-cost-probes.sh chain-depth
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §5.3.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u64;
    pub const ResumeArg = struct { ev: u32 };
};
var sink: u64 = 0;
z_fn leaf(rounds: u64) u64 {
    var i: u64 = 0;
    var acc: u64 = 0;
    while (i < rounds) : (i += 1) {
        const ev = @yield();
        acc +%= ev.ev;
    }
    return acc;
}
z_fn level1(rounds: u64) u64 {
    const r = z_call leaf(rounds);
    return r + 1;
}
z_fn level2(rounds: u64) u64 {
    const r = z_call level1(rounds);
    return r + 2;
}
z_fn level3(rounds: u64) u64 {
    const r = z_call level2(rounds);
    return r + 3;
}
z_fn level4(rounds: u64) u64 {
    const r = z_call level3(rounds);
    return r + 4;
}
z_fn level5(rounds: u64) u64 {
    const r = z_call level4(rounds);
    return r + 5;
}
z_fn level6(rounds: u64) u64 {
    const r = z_call level5(rounds);
    return r + 6;
}
z_fn level7(rounds: u64) u64 {
    const r = z_call level6(rounds);
    return r + 7;
}
z_fn level8(rounds: u64) u64 {
    const r = z_call level7(rounds);
    return r + 8;
}
z_fn level9(rounds: u64) u64 {
    const r = z_call level8(rounds);
    return r + 9;
}
z_fn level10(rounds: u64) u64 {
    const r = z_call level9(rounds);
    return r + 10;
}
z_fn level11(rounds: u64) u64 {
    const r = z_call level10(rounds);
    return r + 11;
}
z_fn level12(rounds: u64) u64 {
    const r = z_call level11(rounds);
    return r + 12;
}
z_fn level13(rounds: u64) u64 {
    const r = z_call level12(rounds);
    return r + 13;
}
z_fn level14(rounds: u64) u64 {
    const r = z_call level13(rounds);
    return r + 14;
}
z_fn level15(rounds: u64) u64 {
    const r = z_call level14(rounds);
    return r + 15;
}
z_fn level16(rounds: u64) u64 {
    const r = z_call level15(rounds);
    return r + 16;
}
pub fn main() !void {
    var args = std.process.args();
    _ = args.next();
    const rounds = try std.fmt.parseInt(u64, args.next() orelse "1000000", 10);
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, level16, .{rounds});
    var timer = try std.time.Timer.start();
    while (t.state == .yielded) @resume(t, .{ .ev = 1 });
    const ns = timer.read();
    sink +%= t.state.done;
    const d = @as(u64, 16);
    std.debug.print("depth={d} rounds={d} ns_total={d} ps_per_resume={d}\n", .{ d, rounds, ns, (ns * 1000) / rounds });
    std.debug.print("result={d}\n", .{sink});
    t.free(alloc);
}
