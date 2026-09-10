// error: expected expression, found '.'
// The z_call modifier of @call is unsupported -- z_call is a keyword, not a CallModifier enum member.
// It is rejected at the syntax level (.z_call cannot parse as an expression), so the Sema graceful
// "use z_call / @spawn" rejection path is unreachable (a dead path). This pins the syntax rejection.
const std = @import("std");

z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}

z_fn mid() u32 {
    return @call(.z_call, leaf, .{3});
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, mid, .{});
    _ = @resume(rt);
}
