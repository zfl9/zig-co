// error: inline assembly input 'v' has type
const EmptyStruct = struct {};

fn plain(v: EmptyStruct) void {
    asm volatile (""
        :
        : [v] "r" (v),
    );
}

pub fn main() void {
    plain(.{});
}
