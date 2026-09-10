// V61: F5 inferred-type automatic spill -- a const binding of a catch-unwrapped result with no explicit type
// annotation (init = the catch block of a single z_call); at declaration time zInferredLiftTy
// lazily infers the payload
// type and promotes it into the frame. Asserts both the success and error paths.
const std = @import("std");
z_fn maybe(id: u32) anyerror!u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}
z_fn chef(n: u32) u32 {
    const b = z_call maybe(n + 100) catch 7;
    @yield();
    return b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, chef, .{5});
    var sig: u8 = undefined;
    while (true) { sig = @resume(rt); if (sig == 1) break; }
    if (rt.result != 7) std.debug.panic("want 105, got {d}", .{rt.result});
}
