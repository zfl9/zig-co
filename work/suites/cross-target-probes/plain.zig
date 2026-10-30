const std = @import("std");

fn add(a: u32, b: u32) u32 {
    return a +% b;
}

fn fib(n: u32) u32 {
    var a: u32 = 0;
    var b: u32 = 1;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const next = a +% b;
        a = b;
        b = next;
    }
    return a;
}

export fn probe_add(a: u32, b: u32) u32 {
    return add(a, b);
}

export fn probe_fib(n: u32) u32 {
    return fib(n);
}

pub fn main() u8 {
    const x = add(20, 22);
    const y = fib(10);
    return if (x == 42 and y == 55) 0 else 1;
}
