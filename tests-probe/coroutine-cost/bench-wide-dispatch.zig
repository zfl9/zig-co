// [coroutine cost: dispatch] 64 sequential suspend points (a jump table in the lowered zfn) against a
// hand-written 64-case state machine. Run: ./work/tools/suites/run-coroutine-cost-probes.sh bench-wide-dispatch
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §5.4.
// the lowered zfn) against a hand-written 64-case state machine with the same control flow.
// Not part of the repository's sources.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var sink: u32 = 0;

const sites = 64;

zfn wide(seed: u32) u32 {
    var acc: u32 = seed;
    inline for (0..sites) |i| {
        _ = @yield();
        acc +%= @as(u32, i);
    }
    return acc;
}

const Machine = struct {
    pc: u32 = 0,
    acc: u32 = 0,

    noinline fn drive(m: *Machine) bool {
        switch (m.pc) {
            inline 0...(sites - 1) => |i| {
                m.acc +%= @as(u32, i);
                m.pc = if (i + 1 == sites) 0 else i + 1;
                return i + 1 == sites;
            },
            else => unreachable,
        }
    }
};

pub fn main() !void {
    var args = std.process.args();
    _ = args.next();
    const tasks_n = try std.fmt.parseInt(usize, args.next() orelse "20000", 10);
    const mode = args.next() orelse "z";

    if (std.mem.eql(u8, mode, "z")) {
        var gpa = std.heap.GeneralPurposeAllocator(.{}){};
        defer _ = gpa.deinit();
        const alloc = gpa.allocator();
        const tasks = try alloc.alloc(*@Task(), tasks_n);
        defer alloc.free(tasks);
        for (tasks, 0..) |*slot, i| slot.* = try @spawn(alloc, wide, .{@as(u32, @intCast(i))});
        var timer = try std.time.Timer.start();
        var resumes: usize = 0;
        for (tasks) |t| {
            while (t.state == .yielded) {
                @resume(t, .{});
                resumes += 1;
            }
            sink +%= t.state.done;
        }
        const ns = timer.read();
        for (tasks) |t| t.free(alloc);
        std.debug.print("mode=z tasks={d} resumes={d} ps_per_resume={d}\n", .{
            tasks_n, resumes, ns * 1000 / resumes,
        });
    } else {
        const machines = try std.heap.page_allocator.alloc(Machine, tasks_n);
        defer std.heap.page_allocator.free(machines);
        for (machines) |*m| m.* = .{};
        var timer = try std.time.Timer.start();
        var resumes: usize = 0;
        for (machines) |*m| {
            while (!Machine.drive(m)) resumes += 1;
            resumes += 1;
            sink +%= m.acc;
        }
        const ns = timer.read();
        std.debug.print("mode=native tasks={d} resumes={d} ps_per_resume={d}\n", .{
            tasks_n, resumes, ns * 1000 / resumes,
        });
    }
    std.mem.doNotOptimizeAway(sink);
}
