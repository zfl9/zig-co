// Task pool inside an actor: the actor parks once, then spawns a leaf per loop iteration,
// drives each one with @resume and aggregates the results. Assertion: (1+2+3+4)*10 = 100.
//
// Shape note (2026-09-17 correction, spec docs/zpass-final.md): @spawn/@resume/@cancel are ordinary
// primitives that may appear in any function (a plain fn may spawn and drive; the file's own main
// does), while a z_fn is *defined* by containing @yield or z_call -- the table at the primitives
// section lists them as "anywhere" but @yield as leaf-only and @task as z_fn-only. A spawn target
// must be a z_fn, so an actor cannot exist without a suspension primitive of its own: this one
// carries a single @yield, which is what makes it a leaf actor. The pool-and-drive loop after that
// park is the interesting half -- an actor that both suspends itself and drives children -- and it
// is the shape whose routing was missing before the actor road landed.

const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};

// Both spawn targets must equal the unit's root type, so the leaf carries the same error union.
z_fn leaf(v: u32) error{OutOfMemory}!u32 {
    _ = @yield();
    return v * 10;
}

// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a z_fn too (tests/zfn-inferred-errset-fs-write.zig).
z_fn mid(gpa: std.mem.Allocator, n: u32) error{OutOfMemory}!u32 {
    _ = @yield();
    var sum: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const rt = try @spawn(gpa, leaf, .{i + 1});
        while (rt.state == .yielded) @resume(rt, .{});
        sum += try rt.state.done;
    }
    return sum;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, mid, .{ gpa, 4 });
    while (rt.state == .yielded) @resume(rt, .{});
    // sum = (1+2+3+4)*10 = 100
    const got: u32 = try rt.state.done;
    if (got != 100) std.debug.panic("sum want 100, got {d}", .{got});
    std.debug.print("ok: {d}\n", .{got});
}
