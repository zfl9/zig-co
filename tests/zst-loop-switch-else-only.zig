// A labeled switch whose operand has no bits and whose case list is empty: only `else`, re-entered
// through `continue`. Expect: 3 with two suspensions. The operand takes no slot and the dispatch has
// no case to compare, so the head is a bare label that a re-dispatch jumps back to; a lowering that
// dropped that back edge would run the body once and return 1.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker() u32 {
    var n: u32 = 0;
    sw: switch (@as(void, {})) {
        else => {
            n += 1;
            if (n < 3) {
                _ = @yield();
                continue :sw {};
            }
        },
    }
    return n;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    var resumes: u32 = 0;
    while (t.state == .yielded) {
        resumes += 1;
        @resume(t, .{});
    }
    switch (t.state) {
        .done => |v| if (v != 3) return error.BadResult,
        else => return error.NotDone,
    }
    // The first two entries suspend before re-dispatching; the third runs the body out.
    if (resumes != 2) return error.BadResumeCount;
}
