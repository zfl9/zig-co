// error: z lowering pass could not lower this @spawn: the allocation needs 65536-byte alignment; the task head's alloc_align field is a u16, whose largest power-of-two alignment is 32768 bytes
// A cancel cleanup holds two z instructions: a `@resume` that expands -- the cleanup's member list is
// re-pointed at a fresh `air_extra` slice -- and an over-aligned `@spawn` that is refused later, when
// the zfn publishes its frame. The zfn body rolls back as a whole, so the re-pointed range has to be
// restored along with the `air_extra` it named; a leftover range would make the tripwire that runs
// right after the rollback read past the shortened table.
//
// The refusal is the alignment analogue of FrameTooLarge (same shape as
// `rej-spawn-align-too-large.zig`), and the @resume is what makes the range move before the failure.
// The drive expansion runs before the spawn expansion, so the cleanup is rewritten first and refused
// second.
//
// The defer body is also analyzed again at each normal exit (upstream has no shared cleanup block:
// `genDefers` emits one `.@"defer"` per exit, so every exit carries its own copy of the body). The
// refused spawn therefore exists once at `return` and once in the cleanup clone: the debug log names
// two refusals, and the sticky first cause still reports one error.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Wide = struct { x: u32 align(65536) };

zfn leaf(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
zfn helper(v: u32) u32 {
    _ = @yield();
    return v * 2;
}
zfn big(seed: u32) u32 {
    var buf: Wide = .{ .x = seed };
    _ = @yield();
    buf.x +%= 1;
    return buf.x;
}
zfn worker(v: u32) u32 {
    const h = @spawn(std.heap.page_allocator, helper, .{v}) catch return 0;
    defer {
        @resume(h, .{});
        _ = @spawn(std.heap.page_allocator, big, .{v}) catch {};
    }
    const r = zcall leaf(v);
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{4});
    @cancel(rt, .{});
    while (rt.state == .yielded) @resume(rt, .{});
}
