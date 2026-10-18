// Probe: a z_fn whose only @yield sits in a branch the compiler prunes.
//
// AstGen's z_fn classification gate scans the source lexically and accepts the declaration
// ("z_fn must contain z_call or @yield" is satisfied by the spelling), while the pass decides
// its route by counting AIR tags: with the branch pruned, the AIR holds no z_yield, no z_call
// and no driver pseudo-instruction, so no route claims the body.
const std = @import("std");

const enabled = false;

z_fn leaf() void {
    if (enabled) {
        @yield();
    }
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    if (t.state != .done) return error.WrongState;
}
