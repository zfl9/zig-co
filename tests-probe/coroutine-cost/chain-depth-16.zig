// [coroutine cost: chain depth] One suspension per level through a zcall chain of depth 16;
// the slope over depths is the per-level cost. Run: ./work/tools/suites/run-coroutine-cost-probes.sh chain-depth
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §5.3.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u64;
    pub const ResumeArg = struct { ev: u32 };
};
var sink: u64 = 0;
zfn leaf(rounds: u64) u64 {
    var i: u64 = 0;
    var acc: u64 = 0;
    while (i < rounds) : (i += 1) {
        const ev = @yield();
        acc +%= ev.ev;
    }
    return acc;
}
zfn level1(rounds: u64) u64 {
    const r = zcall leaf(rounds);
    return r + 1;
}
zfn level2(rounds: u64) u64 {
    const r = zcall level1(rounds);
    return r + 2;
}
zfn level3(rounds: u64) u64 {
    const r = zcall level2(rounds);
    return r + 3;
}
zfn level4(rounds: u64) u64 {
    const r = zcall level3(rounds);
    return r + 4;
}
zfn level5(rounds: u64) u64 {
    const r = zcall level4(rounds);
    return r + 5;
}
zfn level6(rounds: u64) u64 {
    const r = zcall level5(rounds);
    return r + 6;
}
zfn level7(rounds: u64) u64 {
    const r = zcall level6(rounds);
    return r + 7;
}
zfn level8(rounds: u64) u64 {
    const r = zcall level7(rounds);
    return r + 8;
}
zfn level9(rounds: u64) u64 {
    const r = zcall level8(rounds);
    return r + 9;
}
zfn level10(rounds: u64) u64 {
    const r = zcall level9(rounds);
    return r + 10;
}
zfn level11(rounds: u64) u64 {
    const r = zcall level10(rounds);
    return r + 11;
}
zfn level12(rounds: u64) u64 {
    const r = zcall level11(rounds);
    return r + 12;
}
zfn level13(rounds: u64) u64 {
    const r = zcall level12(rounds);
    return r + 13;
}
zfn level14(rounds: u64) u64 {
    const r = zcall level13(rounds);
    return r + 14;
}
zfn level15(rounds: u64) u64 {
    const r = zcall level14(rounds);
    return r + 15;
}
zfn level16(rounds: u64) u64 {
    const r = zcall level15(rounds);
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
