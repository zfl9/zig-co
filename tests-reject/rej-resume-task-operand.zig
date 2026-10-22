// error: expected '*@Task()', found 'u32'
// `@resume`'s first operand is the task handle and is taken strictly as `*@Task()`: no coercion and
// no pointer level of latitude, because the pass reads the frame out of that pointer. A driver that
// passes anything else is refused here instead of at a later stage that could only guess. `@cancel`
// shares the handler and therefore the message (rej-cancel-task-operand.zig).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

fn drive() void {
    @resume(@as(u32, 42), .{});
}

pub fn main() void {
    drive();
}
