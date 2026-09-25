// The head's user data field is built from the traits type's default field values when the type
// declares no `init`: the spawn site takes three arguments and the field carries what a literal
// with no field named would produce. A field with no default makes that a compile error, so every
// field here has one and the read is a plain comparison.
const std = @import("std");
pub const ztask_traits = struct {
    first: u32 = 11,
    second: []const u8 = "defaults",
    pub const Result = void;
    pub const ResumeArg = struct {};
};

var seen_first: u32 = 0;
var seen_second: usize = 0;

z_fn reader() void {
    const userdata = &@task().userdata;
    seen_first = userdata.first;
    seen_second = userdata.second.len;
    _ = @yield();
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const root = try @spawn(gpa, reader, .{});
    if (seen_first != 11) return error.FirstDefaultMissing;
    if (seen_second != "defaults".len) return error.SecondDefaultMissing;
    if (!std.mem.eql(u8, root.userdata.second, "defaults")) return error.HeadCarriesDefault;
    while (root.state == .yielded) @resume(root, .{});
}
