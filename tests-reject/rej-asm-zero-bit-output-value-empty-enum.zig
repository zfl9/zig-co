// error: inline assembly output 'e' has type
const Empty = enum {};

fn plain() void {
    var e: Empty = undefined;
    asm volatile (""
        : [e] "=r" (e),
    );
}

pub fn main() void {
    plain();
}
