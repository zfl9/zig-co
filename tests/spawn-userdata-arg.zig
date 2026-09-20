// `@spawn`'s optional fourth argument is the value the task head's user data field starts with.
// The argument is analyzed against the traits type, so a literal forms as that type directly: the
// field it names carries the value it was given and the fields it omits keep their declared
// defaults -- which makes an empty literal mean exactly what omitting the argument means. Every
// actor here reads the value back only after suspending, so a head written late (or not at all)
// cannot pass, and the driver reads the same head from the outside.

const std = @import("std");
pub const ztask_traits = struct {
    marker: u32 = 0x5A5A5A5A,
    tag: u8 = 1,
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn total() u32 {
    _ = @yield();
    return @as(u32, @task().userdata.tag) + @task().userdata.marker;
}

fn drive(task: *@Task()) !u32 {
    while (task.state == .yielded) @resume(task, .{});
    return switch (task.state) {
        .done => |rv| rv,
        else => error.NotDone,
    };
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();

    // A literal naming one field: the named field takes the value, the omitted one its default.
    const partial = try @spawn(gpa, total, .{}, .{ .tag = 9 });
    if (partial.userdata.marker != 0x5A5A5A5A) return error.OmittedFieldLostDefault;
    if (try drive(partial) != 9 + 0x5A5A5A5A) return error.BadPartialValue;

    // An empty literal: every field takes its default.
    const defaulted = try @spawn(gpa, total, .{}, .{});
    if (defaulted.userdata.tag != 1) return error.EmptyLiteralNotDefault;
    if (try drive(defaulted) != 1 + 0x5A5A5A5A) return error.BadDefaultValue;

    // A named value of the traits type: no literal and no shape coercion to rely on.
    const supplied = ztask_traits{ .tag = 4 };
    const named = try @spawn(gpa, total, .{}, supplied);
    if (try drive(named) != 4 + 0x5A5A5A5A) return error.BadNamedValue;
}
