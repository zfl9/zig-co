// R1-1f: the precise semantics of the @resume return value (the correctly understood version) --
// @spawn starts the task and runs it to the first suspend point; @resume continues it:
//   returns 0 = the task yielded at a suspend point (not finished yet)
//   returns 1 = the task is done and result is ready
// A linear task with two yields: spawn consumes yield#1 -> resume#0 suspends at yield#2 (0)
// -> resume#1 finishes (1).
const std = @import("std");

z_fn linear(v: u32) u32 {
    var acc: u32 = v;
    @yield();
    acc += 1;
    @yield();
    acc += 10;
    return acc;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, linear, .{7});
    // @spawn has already run to the first @yield. The first @resume continues:
    // runs acc+=1 -> suspends at the second @yield -> returns 0.
    const r0 = @resume(rt);
    if (r0 != 0) std.debug.panic("r0 want 0 (suspend at 2nd yield), got {d}", .{r0});
    // The second @resume continues: acc+=10 -> return 18 -> returns 1 and result is ready.
    const r1 = @resume(rt);
    if (r1 != 1) std.debug.panic("r1 want 1 (done), got {d}", .{r1});
    if (rt.result != 18) std.debug.panic("result want 18, got {d}", .{rt.result});
}
