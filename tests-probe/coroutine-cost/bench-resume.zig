// [coroutine cost: per-resume] Single-task resume cost against a hand-written state machine.
// Modes: `z` (the runtime), `native` (a noinline switch drive), `pair` (both in one process,
// best of five each). Run: ./work/tools/suites/run-coroutine-cost-probes.sh bench-resume
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §5.1.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u64;
    pub const ResumeArg = struct { ev: u32 };
};

var sink: u64 = 0;

zfn worker(rounds: u64) u64 {
    var i: u64 = 0;
    var acc: u64 = 0;
    while (i < rounds) : (i += 1) {
        const ev = @yield();
        acc +%= ev.ev;
    }
    return acc;
}

const Machine = struct {
    pc: u32 = 0,
    i: u64 = 0,
    acc: u64 = 0,
    rounds: u64,

    // Mirrors the lowered zfn: dispatch on pc, do one loop iteration, park.
    noinline fn drive(m: *Machine, ev: u32) bool {
        switch (m.pc) {
            0 => {
                m.i = 0;
                m.acc = 0;
            },
            1 => {
                m.acc +%= ev;
                m.i += 1;
            },
            else => unreachable,
        }
        if (m.i == m.rounds) {
            m.pc = 2;
            return true;
        }
        m.pc = 1;
        return false;
    }
};

fn now() u64 {
    return @intCast(std.time.nanoTimestamp());
}

pub fn main() !void {
    var args = std.process.args();
    _ = args.next();
    const rounds = try std.fmt.parseInt(u64, args.next() orelse "1000000", 10);
    const mode = args.next() orelse "z";

    if (std.mem.eql(u8, mode, "pair")) {
        var gpa = std.heap.GeneralPurposeAllocator(.{}){};
        defer _ = gpa.deinit();
        const alloc = gpa.allocator();
        var best_z: u64 = std.math.maxInt(u64);
        var best_n: u64 = std.math.maxInt(u64);
        var round: usize = 0;
        while (round < 5) : (round += 1) {
            {
                const t = try @spawn(alloc, worker, .{rounds});
                const t0 = now();
                while (t.state == .yielded) @resume(t, .{ .ev = 1 });
                const t1 = now();
                sink +%= t.state.done;
                t.free(alloc);
                best_z = @min(best_z, t1 - t0);
            }
            {
                var m: Machine = .{ .rounds = rounds };
                const t0 = now();
                while (!Machine.drive(&m, 1)) {}
                const t1 = now();
                sink +%= m.acc;
                best_n = @min(best_n, t1 - t0);
            }
        }
        std.debug.print("mode=pair rounds={d} z_ps={d} native_ps={d} z_over_native_pct={d}\n", .{
            rounds,                best_z * 1000 / rounds, best_n * 1000 / rounds,
            best_z * 100 / best_n,
        });
    } else if (std.mem.eql(u8, mode, "z")) {
        var gpa = std.heap.GeneralPurposeAllocator(.{}){};
        defer _ = gpa.deinit();
        const alloc = gpa.allocator();
        const t = try @spawn(alloc, worker, .{rounds});
        const t0 = now();
        while (t.state == .yielded) @resume(t, .{ .ev = 1 });
        const t1 = now();
        sink +%= t.state.done;
        t.free(alloc);
        const ns = t1 - t0;
        std.debug.print("mode=z rounds={d} ns_total={d} ps_per_resume={d} result={d}\n", .{
            rounds, ns, ns * 1000 / rounds, sink,
        });
    } else {
        var m: Machine = .{ .rounds = rounds };
        const t0 = now();
        while (!Machine.drive(&m, 1)) {}
        const t1 = now();
        sink +%= m.acc;
        const ns = t1 - t0;
        std.debug.print("mode=native rounds={d} ns_total={d} ps_per_resume={d} result={d}\n", .{
            rounds, ns, ns * 1000 / rounds, sink,
        });
    }
}
