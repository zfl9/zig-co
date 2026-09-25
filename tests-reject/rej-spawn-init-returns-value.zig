// error: ztask_traits.init must return void
// The head field is the object being built in place; a return value would have nowhere to go,
// since nothing stores a result back over the field the hook is writing.
const std = @import("std");
pub const ztask_traits = struct {
    value: u32,
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn init(self: *@This()) u32 {
        self.value = 1;
        return self.value;
    }
};

z_fn leaf() u32 {
    _ = @yield();
    return @task().userdata.value;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    _ = try @spawn(gpa, leaf, .{}, .{});
}
