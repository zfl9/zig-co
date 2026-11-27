// A one-variant enum loop switch whose case body suspends before re-dispatching. Expect: 3. The
// operand still takes no slot, so the re-dispatch after the resume branches to the folded case
// without reading a value that has no bits, while the counter it crosses the suspension with keeps
// its own slot.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const One = enum { only };

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker() u32 {
    var n: u32 = 0;
    sw: switch (@as(One, .only)) {
        .only => {
            n += 1;
            if (n < 3) {
                _ = @yield();
                continue :sw .only;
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
    // The first two entries suspend before re-dispatching; the third runs the case out.
    if (resumes != 2) return error.BadResumeCount;
}
