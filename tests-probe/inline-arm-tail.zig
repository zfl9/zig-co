// Probe: a `zcall` site whose `return` stands inside an `if` arm, in two variants that differ only
// in the instruction the inline-candidate interval reads. `arm_direct` returns the site's result
// with nothing after it, so the arm's tail is bookkeeping only and the site is a pure tail.
// `arm_stored` stores that result first, which is a caller-authored instruction between the site
// and the return.
//
// The pre-optimization IR tells the two apart: `arm_direct` must not call `leaf` (the site was
// inlined), `arm_stored` must (the interval denied it). Reading it that way separates "the interval
// is what denies the stored shape" from "nested returns are refused as a class" -- without the
// first half, a denial on the second would prove nothing about the interval.
//
// `./work/run-probe.sh inline-arm-tail` runs the values; the IR question is answered from the same
// run with `ZIG_CO_IR=pre` (see `docs/discussions/2026-12-08-zcall-site-inline.md`).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var observed: u32 = 0;

zfn leaf(v: u32) u32 {
    @yield();
    return v + 1;
}

zfn arm_direct(v: u32) u32 {
    if (v > 0) return zcall leaf(v);
    unreachable;
}

zfn arm_stored(v: u32) u32 {
    if (v > 0) {
        const r = zcall leaf(v);
        observed = r;
        return r;
    }
    unreachable;
}

fn driveDirect(v: u32) !u32 {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, arm_direct, .{v});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    return switch (task.state) {
        .done => |value| value,
        else => error.UnexpectedState,
    };
}

fn driveStored(v: u32) !u32 {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, arm_stored, .{v});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    return switch (task.state) {
        .done => |value| value,
        else => error.UnexpectedState,
    };
}

pub fn main() !void {
    if (try driveDirect(10) != 11) return error.DirectWant11;
    if (try driveStored(10) != 11) return error.StoredWant11;
    if (observed != 11) return error.ObservedWant11;
}
