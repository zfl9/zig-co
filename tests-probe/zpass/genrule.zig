// 上游行为锚点：comptime 参数须 positional 实传（与隐藏参数无关）。
// `gen(1)` 上游亦拒；z 的 pre-check 与此一致。
fn gen(comptime T: type, v: T) void {
    _ = v;
}
pub fn main() void {
    gen(u32, 2);
}
