// error: inline assembly input 'v' has type
fn ordinary_fn(v: [0]u8) void {
    asm volatile (""
        :
        : [v] "r" (v),
    );
}

pub fn main() void {
    ordinary_fn(.{});
}
