// error: zfn cannot be used as a type
// A zfn's type carries the hidden task/frame/result tail and returns DriveStatus, so a written
// `zfn (u32) u32` would name neither what its text says nor what a zfn value has. `@TypeOf(f)`
// is the only spelling.
const Alias = zfn (u32) u32;

pub fn main() void {
    _ = Alias;
}
