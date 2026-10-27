extern fn read_foo() c_int;

export var foo: c_int = 7;

pub fn main() u8 {
    return @intCast(read_foo());
}
