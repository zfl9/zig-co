// Staged probe: a labeled switch whose operand is a void value. The flattening gives the operand a
// frame slot and the emitter stores the operand there, so the pass commits a body that carries a
// `store` of a void value; the LLVM backend then panics in `airStore` (`lowerValue` on void). The
// zero-width handling the station results and yields get has no counterpart on this road. The shape
// terminates (the `break :sw` leaves the switch after one re-dispatch), so a fix that skips the slot
// and its stores lets this probe pass with its assertion.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn machine() u32 {
    var n: u32 = 0;
    sw: switch (@as(void, {})) {
        else => {
            if (n >= 1) break :sw;
            n += 1;
            continue :sw {};
        },
    }
    _ = @yield();
    return n;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, machine, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 1) return error.Want1;
}
