// error: inline assembly input 'e' has type
const Empty = enum {};

fn ordinary_fn(e: Empty) void {
    asm volatile (""
        :
        : [e] "r" (e),
    );
}

pub fn main() void {
    ordinary_fn(undefined);
}
