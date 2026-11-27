// A mutual spawn pair: `even_level` spawns `odd_level` and the other way round. Neither frame is
// inlined into the other (each spawn gives the new task its own head-and-frame allocation), so the
// frame dependency is not a cycle even though the call graph is: each body publishes its layout before it
// expands a site, which is what lets the pair lower. The two functions return different bases so a
// swapped or duplicated level shows up in the result.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = void;
};

zfn even_level(alloc: std.mem.Allocator, depth: u32) error{OutOfMemory}!u32 {
    if (depth == 0) return 1;
    const task = try @spawn(alloc, odd_level, .{ alloc, depth - 1 });
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    @yield();
    return switch (task.state) {
        .done => |value| try value,
        else => 0,
    };
}

zfn odd_level(alloc: std.mem.Allocator, depth: u32) error{OutOfMemory}!u32 {
    if (depth == 0) return 2;
    const task = try @spawn(alloc, even_level, .{ alloc, depth - 1 });
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    @yield();
    return switch (task.state) {
        .done => |value| try value,
        else => 0,
    };
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    // even(4) -> odd(3) -> even(2) -> odd(1) -> even(0) = 1, so a wrong parity or a level that
    // failed to spawn returns the odd base instead.
    const task = try @spawn(alloc, even_level, .{ alloc, @as(u32, 4) });
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = try task.state.done;
    if (got != 1) {
        std.debug.print("FAIL spawn-mutual-recursive: got {d} want 1\n", .{got});
        return error.SnapshotViolation;
    }
    const other = try @spawn(alloc, odd_level, .{ alloc, @as(u32, 3) });
    defer other.free(alloc);
    while (other.state == .yielded) @resume(other, {});
    const odd_got: u32 = try other.state.done;
    // odd(3) -> even(2) -> odd(1) -> even(0) = 1 as well, so the odd base at 2 proves the walk ran.
    if (odd_got != 1) {
        std.debug.print("FAIL spawn-mutual-recursive: odd got {d} want 1\n", .{odd_got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok spawn-mutual-recursive: {d} {d}\n", .{ got, odd_got });
}
