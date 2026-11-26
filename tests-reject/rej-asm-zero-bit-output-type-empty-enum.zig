// error: inline assembly output type
const Empty = enum {};

fn ordinary_fn() Empty {
    return asm volatile (""
        : [e] "=r" (-> Empty),
    );
}

pub fn main() void {
    _ = ordinary_fn();
}
