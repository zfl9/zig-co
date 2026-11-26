// error: inline assembly input 'v' has type
const EmptyStruct = struct {};

fn ordinary_fn(v: EmptyStruct) void {
    asm volatile (""
        :
        : [v] "r" (v),
    );
}

pub fn main() void {
    ordinary_fn(.{});
}
