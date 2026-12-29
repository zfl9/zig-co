const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

// Panic parity: a zfn whose tail is `@panic` must behave exactly like an ordinary fn with the
// same tail -- compile, then invoke the panic handler at run time (an ordinary fn compiles and
// panics; the conditional form is tests/panic-zfn-safe.zig). The synthesized lowered zfn ends in a
// divergent tail (noreturn call + .unreach) instead of reaching the DONE tail, so this pins
// both the shape gate that admits it and the codegen rule that a same-body terminator must
// not drop its followers (the unified exit tail behind it).
//
// Why a custom handler: the suite judges a case by exit status, and an aborting process is
// indistinguishable from any other run failure. The handler translates "the panic arrived
// from the resumed task, with the expected message, and the task never fell through" into
// exit status 0, and every other shape into a distinct nonzero status.
pub const panic = std.debug.FullPanic(panicHandler);

var resume_issued = false;

fn panicHandler(msg: []const u8, ret_addr: ?usize) noreturn {
    _ = ret_addr;
    if (!resume_issued) std.process.exit(1); // panicked before the resume: wrong entry point
    if (!std.mem.eql(u8, msg, "boom")) std.process.exit(2);
    std.process.exit(0);
}

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn compositor() u32 {
    @yield();
    @panic("boom");
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, compositor, .{});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    resume_issued = true;
    @resume(t, {});
    // The divergent tail never returns; reaching this line means it fell through.
    std.process.exit(3);
}
