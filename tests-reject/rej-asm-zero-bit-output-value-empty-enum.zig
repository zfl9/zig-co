// error: inline assembly output 'e' has type
const Empty = enum {};

fn ordinary_fn() void {
    var e: Empty = undefined;
    asm volatile (""
        : [e] "=r" (e),
    );
}

pub fn main() void {
    ordinary_fn();
}
