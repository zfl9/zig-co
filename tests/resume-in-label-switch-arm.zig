const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn counter(limit: u32) u32 {
    var i: u32 = 0;
    while (i < limit) : (i += 1) _ = @yield();
    return limit;
}

// A labeled switch resumes in both of its arms and re-enters itself through `continue`, so the
// write-back has to rebuild a payload that carries an operand (the loop-switch form keeps it in
// `pl_op`, next to the bodies) and the back edge has to keep handing the next operand back. Both
// arms are entered, which is what says the arms the rewrite did not touch stayed intact.
fn drive() !u32 {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa_state.allocator();
    const rt = try @spawn(alloc, counter, .{@as(u32, 3)});
    var rounds: u32 = 0;
    sw: switch (@as(u32, 0)) {
        0 => {
            @resume(rt, .{});
            rounds += 1;
            if (rounds < 3) continue :sw @as(u32, 1);
            break :sw;
        },
        1 => {
            @resume(rt, .{});
            rounds += 1;
            if (rounds < 3) continue :sw @as(u32, 0);
            break :sw;
        },
        else => break :sw,
    }
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .done) return error.WantDone;
    return rounds;
}

pub fn main() !void {
    const rounds = try drive();
    if (rounds != 3) return error.WantThreeRounds;
    std.debug.print("ok: resume in labeled switch arm\n", .{});
}
