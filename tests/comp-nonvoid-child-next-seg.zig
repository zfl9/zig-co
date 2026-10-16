// A non-void R z_call child actor (result used in the immediately following segment): comp calls
// leafR() u32; the zres slot
// stores the result and loads it after done for the tail segment's v+100. Verifies the zres slot
// plus the pseudo-instruction->load remap.
// Expect: link succeeds, RUN=0; done payload == 111.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leafR() u32 {
    g = g + 1;
    _ = @yield();
    g = g + 10;
    return g; // a non-void R leaf is already supported (l2b-r-done)
}

z_fn comp() u32 {
    // non-void child actor: the result is used in the immediately following segment (the tail)
    const v = z_call leafR();
    return v + 100;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 0;
    const t = try @spawn(gpa.allocator(), comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 1) return error.WrongSeg1;
    @resume(t, .{});
    switch (t.state) {
        .done => |x| {
            if (x != 111) return error.BadRes; // (1+10)+100
        },
        else => return error.NotDone,
    }
}
