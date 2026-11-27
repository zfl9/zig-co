// error: expected '*@Task()', found 'u32'
// Same handler as `@resume` (zirZResumeOrCancel), pinned separately because the two builtins are
// distinct AIR tags: a later split of the operand check must keep failing for both spellings, and a
// pin on one entry point would not notice the other losing its check. The second argument is the
// `ResumeArg` void value so the operand under test stays the first one.
const std = @import("std");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

fn drive() void {
    @cancel(@as(u32, 42), {});
}

pub fn main() void {
    drive();
}
