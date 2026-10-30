// [coroutine cost: head proposal] Layout simulation of the 8-byte-smaller head. The
// minimal change is `alloc_align: u16` alone: the compiler's automatic layout packs the
// 1-byte `canceling` and `state` into the space the wider alignment used to reserve, so
// moving `canceling` before `state` changes no size. A plain struct, not @Task().
// Run: ./work/tools/suites/run-coroutine-cost-probes.sh head-layout-proposal
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §10.2.
const std = @import("std");
const DriveStatus = enum { yielded, done };
const Entry = *const fn (*anyopaque, *anyopaque, ?*anyopaque) DriveStatus;

fn Heads(comptime R: type, comptime RA: type) type {
    return struct {
        const State = union(enum) { spawning, yielded, resuming: RA, done: R, canceled };
        const U16Only = struct {
            ctx: struct {} = .{},
            entry: Entry,
            alloc_align: u16,
            alloc_size: u32,
            state: State,
            canceling: bool,
        };
        const U16Move = struct {
            ctx: struct {} = .{},
            entry: Entry,
            alloc_align: u16,
            alloc_size: u32,
            canceling: bool,
            state: State,
        };
        const Proposal = struct {
            ctx: struct {} = .{},
            entry: Entry,
            alloc_size: u32,
            alloc_align: u16,
            canceling: bool,
            state: State,
        };
    };
}

fn dump(comptime label: []const u8, comptime T: type) void {
    std.debug.print("{s}: size={d} ", .{ label, @sizeOf(T) });
    inline for (std.meta.fields(T)) |field| {
        std.debug.print("{s}={d} ", .{ field.name, @offsetOf(T, field.name) });
    }
    std.debug.print("\n", .{});
}

pub fn main() void {
    inline for (.{ .{ "u32", u32, struct {} }, .{ "u64", u64, struct {} }, .{ "void", void, struct {} }, .{ "u32+ra8", u32, struct { a: u32, b: u32 } } }) |row| {
        const S = Heads(row[1], row[2]);
        std.debug.print("-- {s}\n", .{row[0]});
        dump("u16-only", S.U16Only);
        dump("u16-move", S.U16Move);
        dump("proposal ", S.Proposal);
    }
}
