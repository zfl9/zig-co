// [coroutine cost: head proposal] Layout simulation of the 8-byte-smaller head (u16
// alloc_align, canceling before state); a plain struct, not @Task().
// Run: ./work/tools/run-coroutine-cost-probes.sh head-layout-proposal
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §6.2.
const std = @import("std");
const ActorRet = enum { yielded, done };
fn Head(comptime R: type, comptime RA: type) type {
    return struct {
        ctx: struct {} = .{},
        entry: *const fn (*anyopaque, *anyopaque, ?*anyopaque) ActorRet,
        alloc_size: u32,
        alloc_align: u16,
        canceling: bool,
        state: union(enum) { spawning, yielded, resuming: RA, done: R, canceled },
    };
}
pub fn main() void {
    const A = Head(u32, struct {});
    const B = Head(u64, struct {});
    const C = Head(void, struct {});
    const D = Head(u32, struct { a: u32, b: u32 });
    std.debug.print("u32: size={d} offsets entry={d} size={d} align={d} cancel={d} state={d}\n", .{ @sizeOf(A), @offsetOf(A, "entry"), @offsetOf(A, "alloc_size"), @offsetOf(A, "alloc_align"), @offsetOf(A, "canceling"), @offsetOf(A, "state") });
    std.debug.print("u64: size={d}\n", .{@sizeOf(B)});
    std.debug.print("void: size={d}\n", .{@sizeOf(C)});
    std.debug.print("u32+ra8: size={d} state={d}\n", .{ @sizeOf(D), @sizeOf(@TypeOf(@as(D, undefined).state)) });
}
