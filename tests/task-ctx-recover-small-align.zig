// Recovering the task head from a `*ctx` when the context is under-aligned relative to the head.
//
// A context of only `u32` fields has alignment 4, while the head is alignment 8 (it carries
// pointers), so `@fieldParentPtr` needs `@alignCast` before the result is a usable `*Task`. The
// other spelling that compiles -- `@alignCast(@ptrCast(p))` -- is wrong: `ctx` sits at a nonzero
// offset once the head fields before it are non-empty, so the cast would produce a pointer into the
// wrong bytes. The assertion is therefore on the recovered pointer, never on a literal offset, so
// growing `Result` or `ResumeArg` cannot make this test lie.
//
// The safety build's alignment check is the witness: an unaligned result would trap here rather
// than pass quietly. `tests/task-ctx-refcount.zig` covers the aligned case (its context holds an
// `Allocator`, so no `@alignCast` is needed); this is the neighbouring boundary.
const std = @import("std");

pub const ZTaskContext = struct {
    count: u32,
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn init(self: *@This()) void {
        self.* = .{ .count = 7 };
    }
};

var actor_ok: bool = false;

z_fn job() u32 {
    const t = @task();
    const Task = @TypeOf(t.*);
    // Two routes to the same pointer. The helper takes a `*const` view; the hand-written cast
    // cannot -- Zig rejects `@fieldParentPtr` that would discard const, so the manual route needs
    // the mutable pointer. Both are checked so the helper cannot drift from the documented spelling.
    const ctx_view: *const @TypeOf(t.ctx) = &t.ctx;
    const via_helper = Task.fromCtx(ctx_view);
    const manual: *Task = @alignCast(@fieldParentPtr("ctx", &t.ctx));
    // The context payload lives inside the head, so recovery stays exact across a suspension.
    actor_ok = via_helper == t and manual == t and t.ctx.count == 7;
    _ = @yield();
    return t.ctx.count;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();

    const t = try @spawn(gpa, job, .{}, .{});
    // The driver side performs the same recovery from a read-only view of `&t.ctx`: if the cast
    // were only valid inside the actor, this would disagree.
    // The driver side performs the same recovery from a read-only view of `&t.ctx`: only the helper
    // accepts one, since Zig rejects a `@fieldParentPtr` that would discard const.
    const ctx_view: *const @TypeOf(t.ctx) = &t.ctx;
    const via_helper: *@Task() = .fromCtx(ctx_view);
    const manual: *@Task() = @alignCast(@fieldParentPtr("ctx", &t.ctx));
    if (via_helper != t or manual != t) return error.FieldParentPtrMismatch;

    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |rv| if (rv != 7) return error.WrongResult,
        else => return error.NotDone,
    }
    if (!actor_ok) return error.ActorRecoveryMismatch;

    t.free(gpa);
    if (gpa_state.deinit() == .leak) return error.Leaked;
}
