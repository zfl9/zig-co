// error: @spawn target must return Result 'error{A}!u32', found 'error{A,B}!u32'
// The inferred set {A, B} is not a subset of the declared Result set {A}: coercion
// agreement fails, consistent with upstream. Narrowing the body to `return error.A`
// resolves the set to {A} and is accepted (see tests/spawn-result-errset-subset.zig).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = error{A}!u32;
    pub const ResumeArg = struct {};
};

z_fn worker(id: u32) !u32 {
    _ = @yield();
    if (id > 10) return error.A;
    if (id == 0) return error.B;
    return id * 2;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, worker, .{4});
    while (rt.state == .yielded) @resume(rt, .{});
}
