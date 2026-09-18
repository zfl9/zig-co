// Compulsory rewind for comp (spec 5.2/R2): a z_call after cancel does not run; each level returns
// .done in turn.
// comp: z_call leafA() -> z_call leafB(100); first drive yields (g=1), then @cancel.
// cancel drive: leafA wakes at its resume point and returns naturally -> the done join sees canceling=true ->
// straight ret .done (leafB never runs, g stops at 11); end state .canceled.
// Expect: link succeeds, RUN=0 (g==11 and state==.canceled).
const std = @import("std");
pub const ztask_traits = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leafA() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}
z_fn leafB(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 1000;
}
z_fn comp() u32 {
    z_call leafA(); // g: 1 -> 11 (done then rewind after the cancel drive)
    z_call leafB(100); // never runs (rewind truncation)
    return 999; // never runs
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
    @cancel(t, .{});
    if (g != 11) return error.NotRewound; // the leafA tail ran, but leafB did not
    switch (t.state) {
        .canceled => {},
        else => return error.NotCanceled,
    }
}
