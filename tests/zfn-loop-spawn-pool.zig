// Task pool inside a zfn: the zfn parks once, then spawns a leaf per loop iteration,
// drives each one with @resume and aggregates the results. Assertion: (1+2+3+4)*10 = 100.
//
// Shape note (2026-09-17 correction, spec docs/z-spec.md): @spawn/@resume/@cancel are ordinary
// primitives that may appear in any function (an ordinary fn may spawn and drive; the file's own main
// does), while a zfn is *defined* by containing @yield or zcall -- the table at the primitives
// section lists them as "anywhere" but @yield as leaf-only and @task as zfn-only. A spawn target
// must be a zfn, so a zfn cannot exist without a suspension primitive of its own: this one
// carries a single @yield, which is what makes it a leaf zfn. The pool-and-drive loop after that
// park is the interesting half -- a zfn that both suspends itself and drives children -- and it
// is the shape whose routing was missing before the lowered zfn route landed.

const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};

// Both spawn targets must equal the unit's root type, so the leaf carries the same error union.
zfn leaf(v: u32) error{OutOfMemory}!u32 {
    _ = @yield();
    return v * 10;
}

// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a zfn too (tests/zfn-inferred-errset-fs-write.zig).
zfn mid(gpa: std.mem.Allocator, n: u32) error{OutOfMemory}!u32 {
    _ = @yield();
    var sum: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const task = try @spawn(gpa, leaf, .{i + 1});
        defer task.free(gpa);
        while (task.state == .yielded) @resume(task, .{});
        sum += try task.state.done;
    }
    return sum;
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, mid, .{ gpa, 4 });
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    // sum = (1+2+3+4)*10 = 100
    const got: u32 = try task.state.done;
    if (got != 100) std.debug.panic("sum want 100, got {d}", .{got});
    std.debug.print("ok: {d}\n", .{got});
}
