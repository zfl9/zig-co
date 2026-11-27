// A worker that spawns its own type. The front end only rejects a `zcall` cycle, because a
// call site's child frame is embedded in the caller's frame and a cycle would be infinitely sized; a
// spawned task lives in its own task allocation and the spawner only stores a pointer, so a spawn
// cycle is a program, not a shape error. Each level counts itself and waits for its task, so the
// test fails if any level is skipped or if the recursion collapses into a direct call.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

var live_levels = std.atomic.Value(u32).init(0);

pub const ZTaskContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};

zfn climb(gpa: std.mem.Allocator, depth: u32) error{OutOfMemory}!u32 {
    _ = live_levels.fetchAdd(1, .monotonic);
    if (depth == 0) return 0;
    const task = try @spawn(gpa, climb, .{ gpa, depth - 1 });
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    _ = @yield();
    const below = switch (task.state) {
        .done => |value| try value,
        else => return 0,
    };
    return depth + below;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, climb, .{ gpa, @as(u32, 3) });
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = try task.state.done;
    // 3 + 2 + 1 + 0
    if (got != 6) {
        std.debug.print("FAIL spawn-self-recursive: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    // One body per level, not one body reused: a collapsed recursion would count once.
    const levels = live_levels.load(.monotonic);
    if (levels != 4) {
        std.debug.print("FAIL spawn-self-recursive: {d} bodies ran, want 4\n", .{levels});
        return error.SnapshotViolation;
    }
    std.debug.print("ok spawn-self-recursive: {d} over {d} levels\n", .{ got, levels });
}
