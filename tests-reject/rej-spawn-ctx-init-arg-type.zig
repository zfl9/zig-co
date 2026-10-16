// error: expected type 'u32', found '*const [4:0]u8'
// The fourth argument is unpacked into `init`'s declared parameters, and the pseudo-instruction that types
// it is built from the hook's signature, so a value of the wrong type is refused by the
// argument's own coercion -- here at the element, naming the parameter type it wanted.
const std = @import("std");
pub const ZTaskContext = struct {
    seed: u32,
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn init(self: *@This(), seed_value: u32) void {
        self.seed = seed_value;
    }
};

z_fn leaf() u32 {
    _ = @yield();
    return @task().ctx.seed;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    _ = try @spawn(gpa, leaf, .{}, .{"text"});
}
