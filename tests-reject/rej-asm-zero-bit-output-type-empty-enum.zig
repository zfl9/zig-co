// error: inline assembly output type
const Empty = enum {};

fn plain() Empty {
    return asm volatile (""
        : [e] "=r" (-> Empty),
    );
}

pub fn main() void {
    _ = plain();
}
