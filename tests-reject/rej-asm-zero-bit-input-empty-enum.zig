// error: inline assembly input 'e' has type
const Empty = enum {};

fn plain(e: Empty) void {
    asm volatile (""
        :
        : [e] "r" (e),
    );
}

pub fn main() void {
    plain(undefined);
}
