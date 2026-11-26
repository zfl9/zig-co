// error: inline assembly input 'v' has type
fn ordinary_fn(v: void) void {
    asm volatile (""
        :
        : [v] "r" (v),
    );
}

pub fn main() void {
    ordinary_fn({});
}
